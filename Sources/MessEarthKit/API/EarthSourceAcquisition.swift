import Foundation
import simd

/// Serial, file-backed source acquisition. No mesh/image decoder or import
/// budget participates in download admission or completion.
public actor EarthSourceAcquisition
{
    typealias Downloader = @Sendable (URL, URL) async throws -> Int
    private let access: EarthSourceAccess
    private let transport: EarthRequestTransport
    private let downloader: Downloader
    private var isBusy = false

    // Only the acquisition that authenticated the scan can use its root.
    // Child URIs may carry session tokens. Keep them out of the public report.
    private struct CheckedRoot
    {
        let tileset: EarthTileset
        let report: EarthDetailAvailability
        let deadline: ContinuousClock.Instant
    }

    private var pausedScan: (scan: EarthAvailabilityScan, request: EarthDownloadRequest, deadline: ContinuousClock.Instant)?
    private var checkedRoot: CheckedRoot?
    private var expiration: Task<Void, Never>?
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(apiKey: String, requestObserver: EarthRequestObserver? = nil)
    {
        access = EarthSourceAccess(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
        now = { .now }
        let client = EarthGoogleTileClient()
        transport = EarthRequestTransport(observer: requestObserver, loader: { try await client.load(url: $0, maximumBytes: $1) })
        downloader = { try await client.download(url: $0, to: $1) }
    }

    init(apiKey: String, requestObserver: EarthRequestObserver? = nil, metadataLoader: @escaping EarthRequestTransport.Loader, downloader: @escaping Downloader, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now })
    {
        access = EarthSourceAccess(apiKey: apiKey)
        transport = EarthRequestTransport(observer: requestObserver, loader: metadataLoader)
        self.downloader = downloader
        self.now = now
    }

    deinit { expiration?.cancel() }

    /// Inspect a single detail target using only tileset JSON. No archive is created.
    /// Keep this actor for the matching download to continue the same session.
    public func checkAvailability(
        request: EarthDownloadRequest,
        maximumMetadataRequests: Int = .max,
        progress: @escaping @Sendable (EarthCaptureProgress) -> Void = { _ in }
    ) async throws -> EarthDetailAvailability
    {
        try await inspect(request: request, limit: maximumMetadataRequests, progress: progress, updates: nil)
    }

    /// Receive ordered batches of new tile bounds and the cumulative JSON
    /// request count. Only the returned snapshot establishes availability.
    public func checkAvailability(
        request: EarthDownloadRequest,
        maximumMetadataRequests: Int = .max,
        updates: @escaping @Sendable (Int, [EarthDetailRegion]) async throws -> Void
    ) async throws -> EarthDetailAvailability
    {
        try await inspect(request: request, limit: maximumMetadataRequests, progress: { _ in }, updates: updates)
    }

    /// Cooperatively stop before fetching another unknown branch. Continue
    /// on the same acquisition to replay cached metadata within three hours.
    public func checkPausableAvailability(
        request: EarthDownloadRequest,
        continuing: Bool = false,
        pauseRequested: @escaping @Sendable () async -> Bool,
        updates: @escaping @Sendable (Int, [EarthDetailRegion]) async throws -> Void
    ) async throws -> EarthDetailAvailability
    {
        try await inspect(request: request, limit: .max, progress: { _ in }, updates: updates, continuing: continuing, pauseRequested: pauseRequested)
    }

    private func inspect(
        request: EarthDownloadRequest,
        limit: Int,
        progress: @escaping @Sendable (EarthCaptureProgress) -> Void,
        updates: (@Sendable (Int, [EarthDetailRegion]) async throws -> Void)?,
        continuing: Bool = false,
        pauseRequested: (@Sendable () async -> Bool)? = nil
    ) async throws -> EarthDetailAvailability
    {
        guard !isBusy else { throw EarthCaptureError.alreadyCapturing }
        try Task.checkCancellation()
        guard !access.apiKey.isEmpty else { throw EarthCaptureError.missingAPIKey }
        let previous = pausedScan
        discardRoot()
        guard limit > 0 else { throw EarthImportError.invalidContent("Enter a positive metadata request limit.") }
        isBusy = true
        defer { isBusy = false }
        let deadline: ContinuousClock.Instant
        let scan: EarthAvailabilityScan
        if continuing
        {
            guard let previous, previous.request == request, now() < previous.deadline else { throw EarthAcquisitionError.sourceChanged }
            deadline = previous.deadline
            scan = previous.scan
        }
        else
        {
            deadline = now().advanced(by: .seconds(3 * 60 * 60))
            scan = EarthAvailabilityScan(access: access, transport: transport, request: request, limit: limit, progress: progress)
        }
        let (report, tileset) = try await scan.run(pauseRequested: pauseRequested, updates: updates)
        try Task.checkCancellation()
        if report.isPaused, now() >= deadline { throw EarthAcquisitionError.sourceChanged }
        if now() < deadline, report.isPaused || report.status == .available || report.status == .detailUnavailable
        {
            if report.isPaused { pausedScan = (scan, request, deadline) }
            else { checkedRoot = CheckedRoot(tileset: tileset, report: report, deadline: deadline) }
            expiration = Task
            { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled else { return }
                await self?.expireRoot(deadline)
            }
        }
        return report
    }

    private func expireRoot(_ deadline: ContinuousClock.Instant)
    {
        if checkedRoot?.deadline == deadline || pausedScan?.deadline == deadline { discardRoot() }
    }

    private func discardRoot()
    {
        expiration?.cancel()
        expiration = nil
        pausedScan = nil
        checkedRoot = nil
    }

    private func takeRoot(for request: EarthDownloadRequest) throws -> EarthTileset?
    {
        defer { discardRoot() }
        guard let checkedRoot, now() < checkedRoot.deadline else { return nil }
        let report = checkedRoot.report
        guard report.request.maximumGeometricErrorMeters == request.maximumGeometricErrorMeters else { return nil }
        let local = try report.request == request ? report : report.rechecking(request)
        guard local.supports(request.detailPolicy), now() < checkedRoot.deadline else { return nil }
        return checkedRoot.tileset
    }

    /// The next transfer on this actor can use the checked root for three hours
    /// from scan start, including a locally verified edit at the same detail.
    /// Resume revalidates metadata and completed files against the journal.
    /// Incomplete files retry from byte zero; no HTTP range support is assumed.
    /// Optional completed archives supply verified GLBs only. Current traversal
    /// owns selection, placement and detail decisions. Keep read access to all
    /// supplied directories until this operation returns.
    public func download(
        request: EarthDownloadRequest,
        directoryURL: URL,
        resuming: Bool = false,
        reusing archives: [EarthSourceArchive] = [],
        progress: @escaping @Sendable (EarthCaptureProgress) -> Void = { _ in }
    ) async throws -> EarthSourceArchive
    {
        guard !isBusy else { throw EarthCaptureError.alreadyCapturing }
        try Task.checkCancellation()
        guard !access.apiKey.isEmpty else { throw EarthCaptureError.missingAPIKey }
        isBusy = true
        defer { isBusy = false }
        let index = try EarthAcquisitionIndex(directoryURL: directoryURL, creating: resuming ? nil : request)
        let lock = try EarthAcquisitionLock(files: index.files)
        defer { withExtendedLifetime(lock) {} }
        let previous = try index.snapshot()
        guard previous.request == request else { throw EarthAcquisitionError.invalidArchive }
        if previous.state == .downloaded { return previous }
        let run = try index.begin(request: request)
        var state = EarthAcquisitionTraversal(archives: archives, verifiedOnly: previous.verifiedOnly, policy: request.detailPolicy, run: run, sourceRequests: previous.sourceRequests, downloadedTiles: previous.completedPayloadCount, downloadedBytes: previous.downloadedBytes)
        do
        {
            try index.indexSources(archives)
            let root = try access.resourceURL(uri: "/v1/3dtiles/root.json", parent: URL(string: "https://tile.googleapis.com")!)
            try await visitMetadata(url: root, checked: takeRoot(for: request), parentTransform: matrix_identity_double4x4, inheritedRefine: "REPLACE", depth: 0, selection: EarthRegionSelection(request: request), index: index, state: &state, progress: progress)
            guard state.selectedTiles > 0 else { throw EarthCaptureError.noCoverage }
            if state.skippedDetail, !state.hasTargetDetail { throw EarthCaptureError.detailUnavailable }
            try Task.checkCancellation()
            try EarthSourceMetadata.publishManifest(index: index, request: request)
            try index.finish(state: .downloaded)
            let archive = try index.snapshot()
            progress(.init(sourceRequests: archive.sourceRequests, visitedTiles: state.visitedTiles, downloadedTiles: archive.completedPayloadCount, downloadedBytes: archive.downloadedBytes))
            return archive
        }
        catch
        {
            let reason: String
            if error is CancellationError { reason = "Download paused. Resume to continue with completed files." }
            else if let error = error as? EarthAcquisitionError { reason = error.localizedDescription }
            else if let error = error as? EarthCaptureError { reason = error.localizedDescription }
            else { reason = "Download interrupted. Completed source files are retained." }
            try? index.finish(state: .paused, issue: reason)
            throw error
        }
    }

    private func visitMetadata(url: URL, checked: EarthTileset? = nil, parentTransform: simd_double4x4, inheritedRefine: String, depth: Int, selection: EarthRegionSelection, index: EarthAcquisitionIndex, state: inout EarthAcquisitionTraversal, progress: @Sendable (EarthCaptureProgress) -> Void) async throws
    {
        let id = access.identity(url)
        if state.verifiedOnly, try !index.hasVerifiedMetadata(id) { throw EarthAcquisitionError.sourceChanged }
        guard depth < 64, state.activeMetadata.insert(id).inserted else { throw EarthImportError.invalidContent("Source tilesets contain a cycle or excessive nesting.") }
        defer { state.activeMetadata.remove(id) }
        try Task.checkCancellation()
        let tileset: EarthTileset
        if let checked { tileset = checked }
        else
        {
            try index.requestStarted()
            state.sourceRequests += 1
            let data: Data
            do { data = try await transport.load(url: url, maximumBytes: EarthSourceMetadata.maximumBytes) }
            catch EarthImportError.limitExceeded { throw EarthAcquisitionError.metadataTooLarge }
            tileset = try EarthSourceMetadata.decode(data)
        }
        try index.registerMetadata(id: id, data: EarthSourceMetadata.sanitized(tileset, parent: url, access: access))
        try await visit(tile: tileset.root, parentTransform: parentTransform, inheritedRefine: inheritedRefine, parentURL: url, depth: depth, selection: selection, index: index, state: &state, progress: progress)
    }

    private func visit(tile: EarthTileset.Tile, parentTransform: simd_double4x4, inheritedRefine: String, parentURL: URL, depth: Int, selection: EarthRegionSelection, index: EarthAcquisitionIndex, state: inout EarthAcquisitionTraversal, progress: @Sendable (EarthCaptureProgress) -> Void) async throws
    {
        try Task.checkCancellation()
        guard depth < 64 else { throw EarthImportError.invalidContent("Source hierarchy exceeds supported structural nesting.") }
        state.visitedTiles += 1
        guard let selected = try EarthSourceTileSelection(tile: tile, parentTransform: parentTransform, inheritedRefine: inheritedRefine, selection: selection) else { return }
        if !selected.descend || selected.refine == "ADD"
        {
            for content in selected.contents
            {
                let url = try access.resourceURL(uri: content.uri, parent: parentURL)
                switch url.pathExtension.lowercased()
                {
                    case "json":
                        if state.verifiedOnly, try !index.hasVerifiedMetadata(access.identity(url))
                        {
                            let world = selected.transform
                            let columns = [world.columns.0, world.columns.1, world.columns.2, world.columns.3]
                            let omitted = EarthTileset.Tile(
                                boundingVolume: tile.boundingVolume,
                                geometricError: 0,
                                transform: columns.flatMap { [$0.x, $0.y, $0.z, $0.w] },
                                refine: "REPLACE",
                                content: .init(uri: "metadata/\(access.identity(url)).json"),
                                contents: nil,
                                children: nil,
                                implicitTiling: nil
                            )
                            try index.recordDetailException(omitted)
                            state.skippedDetail = true
                            continue
                        }
                        try await visitMetadata(url: url, parentTransform: selected.transform, inheritedRefine: selected.refine, depth: depth + 1, selection: selection, index: index, state: &state, progress: progress)
                    case "glb":
                        let path = "tiles/\(access.identity(url)).glb"
                        let transform = selected.transform
                        let columns = [transform.columns.0, transform.columns.1, transform.columns.2, transform.columns.3]
                        let placement = EarthTileset.Tile(boundingVolume: tile.boundingVolume, geometricError: 0, transform: columns.flatMap { [$0.x, $0.y, $0.z, $0.w] }, refine: "REPLACE", content: .init(uri: path), contents: nil, children: nil, implicitTiling: nil)
                        if selected.needsDetail, state.verifiedOnly || selected.children.isEmpty
                        {
                            guard state.policy != .strict else { throw EarthCaptureError.detailUnavailable }
                            try index.recordDetailException(placement)
                            if state.policy == .allowGaps { state.skippedDetail = true; continue }
                        }
                        if !selected.needsDetail { state.hasTargetDetail = true }
                        try index.place(tile: placement, run: state.run, ordinal: state.selectedTiles)
                        state.selectedTiles += 1
                        try await acquirePayload(url: url, index: index, state: &state)
                        if state.lastProgress.duration(to: .now) >= .milliseconds(200)
                        {
                            progress(.init(sourceRequests: state.sourceRequests, visitedTiles: state.visitedTiles, downloadedTiles: state.downloadedTiles, downloadedBytes: state.downloadedBytes))
                            state.lastProgress = .now
                        }
                    default: throw EarthImportError.unsupportedContent("Source content must be a GLB or an explicit JSON tileset.")
                }
            }
        }
        if selected.descend
        {
            for child in selected.children
            { try await visit(tile: child, parentTransform: selected.transform, inheritedRefine: selected.refine, parentURL: parentURL, depth: depth + 1, selection: selection, index: index, state: &state, progress: progress) }
        }
    }

    private func acquirePayload(url: URL, index: EarthAcquisitionIndex, state: inout EarthAcquisitionTraversal) async throws
    {
        let id = access.identity(url)
        let path = "tiles/\(id).glb"
        let destination = try index.files.checked(path)
        if let saved = try index.payload(id), !saved.hash.isEmpty
        {
            if saved.completed, saved.validatedRun == state.run { return }
            if let values = try? destination.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true, values.fileSize == saved.bytes
            {
                let actual = try index.files.integrity(destination)
                if actual.hash == saved.hash
                {
                    try index.complete(id, run: state.run)
                    if !saved.completed { state.downloadedTiles += 1; state.downloadedBytes += saved.bytes }
                    return
                }
            }
            if saved.completed { state.downloadedTiles -= 1; state.downloadedBytes -= saved.bytes }
        }
        try index.pending(id)
        let staging = try index.files.checked("staging/\(id).partial")
        do { if FileManager.default.fileExists(atPath: staging.path) { try FileManager.default.removeItem(at: staging) } }
        catch { throw EarthAcquisitionError.storage }
        try Task.checkCancellation()
        let integrity: (bytes: Int, hash: String)
        if let local = try index.reusePayload(id, hierarchy: state.activeMetadata, archives: state.archives, staging: staging)
        {
            integrity = local
        }
        else
        {
            try Task.checkCancellation()
            try index.requestStarted()
            state.sourceRequests += 1
            _ = try await transport.download(url: url, to: staging, using: downloader)
            try Task.checkCancellation()
            integrity = try index.files.integrity(staging)
            guard integrity.bytes > 0 else { throw EarthImportError.invalidContent("Empty source payload.") }
            try index.files.validateGLB(staging, bytes: integrity.bytes)
        }
        try Task.checkCancellation()
        try index.stage(id, bytes: integrity.bytes, hash: integrity.hash)
        try index.files.publish(staging: staging, path: path)
        try index.complete(id, run: state.run)
        state.downloadedTiles += 1
        state.downloadedBytes += integrity.bytes
    }
}

private struct EarthAcquisitionTraversal
{
    let archives: [EarthSourceArchive]
    let verifiedOnly: Bool
    let policy: EarthDetailPolicy
    let run: Int
    var sourceRequests: Int
    var downloadedTiles: Int
    var downloadedBytes: Int
    var visitedTiles = 0
    var selectedTiles = 0
    var hasTargetDetail = false
    var skippedDetail = false
    var activeMetadata: Set<String> = []
    var lastProgress = ContinuousClock.now
}
