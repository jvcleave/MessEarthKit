import Foundation
import simd

/// Selection evidence for one geometric error target. Bounds are approximate
/// geographic envelopes in degrees. West greater than east crosses the dateline.
public struct EarthDetailRegion: Sendable
{
    public let west: Double
    public let south: Double
    public let east: Double
    public let north: Double
    public let geometricErrorMeters: Double
    public let blocksDetail: Bool
    public let placementCount: Int
}

public enum EarthDetailStatus: Sendable, Equatable
{
    case available, detailUnavailable, noCoverage, incomplete
}

/// A transient selection snapshot without resource URLs, session tokens or model data.
public struct EarthDetailAvailability: Sendable
{
    public let request: EarthDownloadRequest
    public let metadataRequests: Int
    public let regions: [EarthDetailRegion]
    public let status: EarthDetailStatus
    fileprivate let nodes: [EarthAvailabilityNode]

    /// The report always describes the requested target, including when a
    /// host explicitly permits exceptions during acquisition.
    public func supports(_ policy: EarthDetailPolicy) -> Bool
    {
        switch status
        {
            case .available: true
            case .noCoverage, .incomplete: false
            case .detailUnavailable:
                switch policy
                {
                    case .strict: false
                    case .allowGaps: regions.contains { !$0.blocksDetail && $0.geometricErrorMeters <= request.maximumGeometricErrorMeters }
                    case .bestAvailable: regions.contains { $0.placementCount > 0 }
                }
        }
    }

    /// Recheck a proposed edit against the original traversal without network I/O.
    /// Entering a skipped branch or changing the detail target requires another scan.
    public func status(for candidate: EarthDownloadRequest) throws -> EarthDetailStatus
    {
        guard candidate.maximumGeometricErrorMeters == request.maximumGeometricErrorMeters else { return .incomplete }
        return try Self.evaluate(nodes, request: candidate, collect: false).status
    }

    /// Rebuild the display regions for an edit without requesting metadata.
    /// A different target requires its own traversal.
    public func rechecking(_ candidate: EarthDownloadRequest) throws -> EarthDetailAvailability
    {
        guard candidate.maximumGeometricErrorMeters == request.maximumGeometricErrorMeters
        else
        { throw EarthImportError.invalidContent("Check the new detail level before editing its area.") }
        let result = try Self.evaluate(nodes, request: candidate)
        return EarthDetailAvailability(request: candidate, metadataRequests: 0, regions: result.regions, status: result.status, nodes: nodes)
    }

    /// Find a verified fixed-angle crop. A bounded search may miss a viable crop.
    /// Run on a worker. A nil result never changes the requested detail.
    public func suggestedCrop() throws -> EarthDownloadRequest?
    {
        guard status == .detailUnavailable else { return nil }
        return try EarthDetailCropSearch(snapshot: self).search()
    }

    func evaluateCrop(_ proposal: EarthDownloadRequest) throws -> (status: EarthDetailStatus, blocker: EarthDetailRegion?)
    {
        let result = try Self.evaluate(nodes, request: proposal)
        return (result.status, result.regions.first(where: \.blocksDetail))
    }

    fileprivate static func evaluate(_ nodes: [EarthAvailabilityNode], request: EarthDownloadRequest, collect: Bool = true) throws -> (status: EarthDetailStatus, regions: [EarthDetailRegion])
    {
        let selection = EarthRegionSelection(request: request)
        var regions: [EarthDetailRegion] = []
        var index = 0
        var incomplete = false
        var hasContent = false
        var blocked = false
        while index < nodes.count
        {
            try Task.checkCancellation()
            let node = nodes[index]
            guard try selection.intersects(bounds: node.bounds, transform: node.transform)
            else
            {
                index = node.end
                continue
            }
            if !node.checked { incomplete = true }
            if let region = node.region
            {
                hasContent = true
                blocked = blocked || region.blocksDetail
                if collect { regions.append(region) }
            }
            index += 1
        }
        if incomplete { return (.incomplete, regions) }
        if !hasContent { return (.noCoverage, regions) }
        return (blocked ? .detailUnavailable : .available, regions)
    }
}

// Preorder traversal. End points past the subtree so local edits respect
// ancestor culling, even for nested tilesets and overlapping ADD content.
private struct EarthAvailabilityNode: Sendable
{
    let bounds: EarthTileset.BoundingVolume
    let transform: simd_double4x4
    var end: Int
    var checked = false
    var region: EarthDetailRegion?
}

actor EarthAvailabilityScan
{
    private let access: EarthSourceAccess
    private let transport: EarthRequestTransport
    private let request: EarthDownloadRequest
    private let selection: EarthRegionSelection
    private let limit: Int
    private let progress: @Sendable (EarthCaptureProgress) -> Void
    private let updates: (@Sendable (Int, [EarthDetailRegion]) async throws -> Void)?
    private var pending: [EarthDetailRegion] = []
    private var lastUpdate = ContinuousClock.now
    private var lastCount = 0
    private var sentRegions = false
    // Retain raw JSON only in this scan. Revisit every placement using its
    // actual parent transform and refinement, including on cache hits.
    private var documents: [String: Data] = [:]
    private var insertionOrder: ArraySlice<String> = []
    private var cachedBytes = 0
    private var active: Set<String> = []
    private var requests = 0
    private var nodes: [EarthAvailabilityNode] = []

    init(access: EarthSourceAccess, transport: EarthRequestTransport, request: EarthDownloadRequest, limit: Int, progress: @escaping @Sendable (EarthCaptureProgress) -> Void, updates: (@Sendable (Int, [EarthDetailRegion]) async throws -> Void)?)
    {
        self.access = access
        self.transport = transport
        self.request = request
        selection = EarthRegionSelection(request: request)
        self.limit = limit
        self.progress = progress
        self.updates = updates
    }

    func run() async throws -> (EarthDetailAvailability, EarthTileset)
    {
        let root = try access.resourceURL(uri: "/v1/3dtiles/root.json", parent: URL(string: "https://tile.googleapis.com")!)
        let tileset = try await load(root, transform: matrix_identity_double4x4, refine: "REPLACE", depth: 0)
        try Task.checkCancellation()
        try await publish(force: true)
        let result = try EarthDetailAvailability.evaluate(nodes, request: request)
        return (EarthDetailAvailability(request: request, metadataRequests: requests, regions: result.regions, status: result.status, nodes: nodes), tileset)
    }

    private func publish(force: Bool = false) async throws
    {
        guard let updates, requests != lastCount || !pending.isEmpty else { return }
        guard force || (!sentRegions && !pending.isEmpty) || lastCount == 0 || pending.count >= 512 || lastUpdate.duration(to: .now) >= .milliseconds(120) else { return }
        try Task.checkCancellation()
        try await updates(requests, pending)
        try Task.checkCancellation()
        if !pending.isEmpty { sentRegions = true }
        pending.removeAll(keepingCapacity: true)
        lastCount = requests
        lastUpdate = .now
    }

    private func load(_ url: URL, transform: simd_double4x4, refine: String, depth: Int) async throws -> EarthTileset
    {
        let id = access.identity(url)
        guard depth < 64, active.insert(id).inserted else { throw EarthImportError.invalidContent("Source tilesets contain a cycle or excessive nesting.") }
        defer { active.remove(id) }
        let data: Data
        if let cached = documents[id] { data = cached }
        else
        {
            try await publish()
            requests += 1
            do { data = try await transport.load(url: url, maximumBytes: EarthSourceMetadata.maximumBytes) }
            catch EarthImportError.limitExceeded { throw EarthAcquisitionError.metadataTooLarge }
            try Task.checkCancellation()
            progress(.init(sourceRequests: requests, visitedTiles: nodes.count, downloadedTiles: 0, downloadedBytes: 0))
            while cachedBytes + data.count > 64 * 1024 * 1024, let oldest = insertionOrder.popFirst()
            {
                cachedBytes -= documents.removeValue(forKey: oldest)?.count ?? 0
            }
            documents[id] = data
            insertionOrder.append(id)
            cachedBytes += data.count
            try await publish()
        }
        try Task.checkCancellation()
        let tileset = try EarthSourceMetadata.decode(data)
        try await visit(tileset.root, parent: url, transform: transform, refine: refine, depth: depth)
        return tileset
    }

    private func visit(_ tile: EarthTileset.Tile, parent: URL, transform: simd_double4x4, refine: String, depth: Int) async throws
    {
        try Task.checkCancellation()
        guard depth < 64 else { throw EarthImportError.invalidContent("Source hierarchy exceeds supported structural nesting.") }
        guard nodes.count < 100000 else { throw EarthImportError.limitExceeded("Availability analysis tile count.") }
        let index = nodes.count
        let selected = try EarthSourceTileSelection(tile: tile, parentTransform: transform, inheritedRefine: refine, selection: selection)
        let world = try selected?.transform ?? transform * tile.localTransform()
        nodes.append(.init(bounds: tile.boundingVolume, transform: world, end: index + 1))
        guard let selected else { return }
        defer { nodes[index].end = nodes.count }
        nodes[index].checked = true
        var placements = 0
        if !selected.descend || selected.refine == "ADD"
        {
            for content in selected.contents
            {
                try Task.checkCancellation()
                let url = try access.resourceURL(uri: content.uri, parent: parent)
                switch url.pathExtension.lowercased()
                {
                    case "json":
                        if requests == limit, documents[access.identity(url)] == nil { nodes[index].checked = false }
                        else { _ = try await load(url, transform: world, refine: selected.refine, depth: depth + 1) }
                    case "glb": placements += 1
                    default: throw EarthImportError.unsupportedContent("Source content must be a GLB or an explicit JSON tileset.")
                }
            }
        }
        if placements > 0
        {
            let bounds = tile.boundingVolume
            let box = try bounds.region ?? selection.surfaceEnvelope(bounds: bounds, transform: world)
            let error = tile.geometricError * selection.errorScale(transform: world)
            guard error.isFinite else { throw EarthImportError.invalidContent("Non-finite geometric error.") }
            let region = EarthDetailRegion(
                west: box[0] * 180 / .pi,
                south: box[1] * 180 / .pi,
                east: box[2] * 180 / .pi,
                north: box[3] * 180 / .pi,
                geometricErrorMeters: error,
                blocksDetail: selected.needsDetail && selected.children.isEmpty,
                placementCount: placements
            )
            nodes[index].region = region
            if updates != nil
            {
                pending.append(region)
                try await publish()
            }
        }
        if selected.descend
        {
            for child in selected.children
            {
                try await visit(child, parent: parent, transform: world, refine: selected.refine, depth: depth + 1)
            }
        }
    }
}
