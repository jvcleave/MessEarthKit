import Foundation
import simd

/// Behavior at a terminal source placement below the requested detail.
public enum EarthDetailPolicy: String, Codable, Sendable, CaseIterable
{
    case strict, allowGaps, bestAvailable
}

/// Source selection only. Downloading has no aggregate request, tile, byte,
/// vertex or texture budget. Dimensions describe a conservative surface
/// footprint; source tiles intersecting its edges are retained whole.
public struct EarthDownloadRequest: Codable, Equatable, Sendable
{
    public let center: EarthGeographicOrigin
    public let widthMeters: Double
    public let depthMeters: Double
    /// Clockwise from north. Only the selection axes rotate.
    public let rotationDegrees: Double
    public let maximumGeometricErrorMeters: Double
    public let detailPolicy: EarthDetailPolicy

    public init(center: EarthGeographicOrigin, widthMeters: Double = 200, depthMeters: Double = 200, rotationDegrees: Double = 0, maximumGeometricErrorMeters: Double = 4, detailPolicy: EarthDetailPolicy = .strict) throws
    {
        guard widthMeters.isFinite, depthMeters.isFinite, maximumGeometricErrorMeters.isFinite,
              widthMeters > 0, widthMeters <= 2 * .pi * 6378137,
              depthMeters > 0, depthMeters <= .pi * 6378137,
              maximumGeometricErrorMeters > 0
        else { throw EarthImportError.invalidContent("Enter positive finite dimensions and resolution. Width must fit within one Earth circumference and depth within half a circumference.") }
        self.center = center
        self.widthMeters = widthMeters
        self.depthMeters = depthMeters
        guard (0 ..< 360).contains(rotationDegrees) else { throw EarthImportError.invalidContent("Rotation must be at least 0 and less than 360 degrees.") }
        self.rotationDegrees = rotationDegrees
        self.maximumGeometricErrorMeters = maximumGeometricErrorMeters
        self.detailPolicy = detailPolicy
    }

    /// Compares all four corners in the parent rectangle's rotated WGS84
    /// Mercator plane. Longitude wraps around the parent's central meridian.
    public func containsSelection(_ candidate: EarthDownloadRequest) -> Bool
    {
        guard detailPolicy == candidate.detailPolicy, maximumGeometricErrorMeters == candidate.maximumGeometricErrorMeters,
              abs(center.latitude) < 85, abs(candidate.center.latitude) < 85,
              center.ellipsoidHeight == candidate.center.ellipsoidHeight else { return false }
        func scale(_ latitude: Double) -> SIMD2<Double>
        {
            let e2 = 6.6943799901413165e-3
            let d = 1 - e2 * pow(sin(latitude), 2)
            let east = 6378137 * cos(latitude) / sqrt(d)
            return SIMD2(east, east * (1 - e2) / d)
        }

        let latitude = center.latitude * .pi / 180
        let childLatitude = candidate.center.latitude * .pi / 180
        let parentScale = scale(latitude)
        let childScale = scale(childLatitude)
        let delta = (candidate.center.longitude - center.longitude).remainder(dividingBy: 360)
        let offset = SIMD2(delta * .pi / 180, asinh(tan(latitude)) - asinh(tan(childLatitude)))
        let childAngle = candidate.rotationDegrees * .pi / 180
        let x = SIMD2(cos(childAngle), sin(childAngle)) * (candidate.widthMeters / 2) / childScale
        let y = SIMD2(-sin(childAngle), cos(childAngle)) * (candidate.depthMeters / 2) / childScale
        let angle = rotationDegrees * .pi / 180
        let right = SIMD2(cos(angle), sin(angle))
        let down = SIMD2(-sin(angle), cos(angle))
        for corner in [offset + x + y, offset + x - y, offset - x + y, offset - x - y]
        {
            let point = corner * parentScale
            guard abs(corner.x) < .pi,
                  abs(simd_dot(point, right)) <= widthMeters / 2 + 1e-7,
                  abs(simd_dot(point, down)) <= depthMeters / 2 + 1e-7 else { return false }
        }
        return true
    }

    private enum CodingKeys: String, CodingKey { case center, widthMeters, depthMeters, rotationDegrees, maximumGeometricErrorMeters, partialDetail }

    private struct PartialDetail: Codable
    {
        let target: Double
        let policy: EarthDetailPolicy
    }

    public func encode(to encoder: any Encoder) throws
    {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(center, forKey: .center)
        try values.encode(widthMeters, forKey: .widthMeters)
        try values.encode(depthMeters, forKey: .depthMeters)
        if rotationDegrees != 0 { try values.encode(rotationDegrees, forKey: .rotationDegrees) }
        // Older strict-only readers must reject partial archives instead of
        // silently treating their missing or coarser data as meeting the target.
        if detailPolicy == .strict { try values.encode(maximumGeometricErrorMeters, forKey: .maximumGeometricErrorMeters) }
        else { try values.encode(PartialDetail(target: maximumGeometricErrorMeters, policy: detailPolicy), forKey: .partialDetail) }
    }

    public init(from decoder: any Decoder) throws
    {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let partial = values.contains(.partialDetail) ? try values.decode(PartialDetail.self, forKey: .partialDetail) : nil
        guard partial == nil || (!values.contains(.maximumGeometricErrorMeters) && partial?.policy != .strict)
        else { throw EarthAcquisitionError.invalidArchive }
        try self.init(
            center: values.decode(EarthGeographicOrigin.self, forKey: .center),
            widthMeters: values.decode(Double.self, forKey: .widthMeters),
            depthMeters: values.decode(Double.self, forKey: .depthMeters),
            rotationDegrees: values.contains(.rotationDegrees) ? values.decode(Double.self, forKey: .rotationDegrees) : 0,
            maximumGeometricErrorMeters: partial?.target ?? values.decode(Double.self, forKey: .maximumGeometricErrorMeters),
            detailPolicy: partial?.policy ?? .strict
        )
    }
}

/// A snapshot of a durable raw download, independent of mesh/image codecs.
/// The host owns directory access and retention. A completed archive is immutable.
public struct EarthSourceArchive: Sendable
{
    public enum State: String, Codable, Sendable { case downloading, paused, downloaded }

    public let directoryURL: URL
    public let request: EarthDownloadRequest
    public let state: State
    /// A paused check restricted acquisition to the metadata it verified.
    public let verifiedOnly: Bool
    public let completedPayloadCount: Int
    /// Terminal placements skipped by allowGaps or retained at coarser detail by bestAvailable.
    public let detailExceptionCount: Int
    /// Discovered placements; a lower bound until acquisition completes.
    public let selectedTileCount: Int
    /// Job attempts across resumes, separate from the clearable usage ledger.
    public let sourceRequests: Int
    /// Unique committed GLB bytes, excluding metadata/journal overhead.
    public let downloadedBytes: Int
    public let interruptionReason: String?
    public var rootSourceURL: URL? { state == .downloaded ? directoryURL.appendingPathComponent("tileset.json") : nil }

    /// Initializes a paused journal offline so a host can persist its project
    /// reference before any request. The destination must not exist. Begin its
    /// first transfer using EarthSourceAcquisition.download with resuming: true.
    public static func create(request: EarthDownloadRequest, directoryURL: URL) async throws -> Self
    {
        try Task.checkCancellation()
        return try EarthAcquisitionIndex(directoryURL: directoryURL, creating: request).snapshot()
    }

    /// Reads the journal without contacting the service or decoding any models.
    public static func open(directoryURL: URL) async throws -> Self
    {
        try EarthAcquisitionIndex(directoryURL: directoryURL, creating: nil, readOnly: true).snapshot()
    }

    /// Checks for local coverage without reading payloads or creating files.
    public func canExtract(_ candidate: EarthDownloadRequest) async throws -> Bool
    {
        guard state == .downloaded, request.containsSelection(candidate) else { return false }
        let source = try verifiedSource()
        let selection = EarthRegionSelection(request: candidate)
        enum Match: Error { case found }
        do
        {
            try source.forEachPlacement
            { data in
                try Task.checkCancellation()
                if try Self.intersectingTile(data, selection: selection) != nil { throw Match.found }
            }
        }
        catch Match.found { return true }
        return false
    }

    /// Produces an independently owned, complete archive. The original GLBs
    /// and Earth-centered placement transforms are retained without clipping.
    public func extract(_ candidate: EarthDownloadRequest, directoryURL destination: URL) async throws -> Self
    {
        try Task.checkCancellation()
        guard state == .downloaded, request.containsSelection(candidate) else { throw EarthAcquisitionError.invalidArchive }
        try EarthPreparedCollectionFiles.validateDestination(destination, outside: directoryURL)
        let source = try verifiedSource()
        let selection = EarthRegionSelection(request: candidate)
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".subset-" + UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false) }
        catch { throw EarthAcquisitionError.storage }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let staging = temporary.appendingPathComponent("archive", isDirectory: true)
        do
        {
            let index = try EarthAcquisitionIndex(directoryURL: staging, creating: candidate)
            let run = try index.begin(request: candidate)
            try index.inheritMetadataHashes(from: source)
            var ordinal = 0
            try source.forEachPlacement
            { data in
                try Task.checkCancellation()
                try autoreleasepool
                {
                    guard let tile = try Self.intersectingTile(data, selection: selection),
                          let path = tile.content?.uri else { return }
                    let id = String(path.dropFirst(6).dropLast(4))
                    if try index.payload(id) == nil
                    {
                        guard let saved = try source.payload(id), saved.completed else { throw EarthAcquisitionError.invalidArchive }
                        let input = try source.files.checked(path, regularFile: true)
                        let output = try index.files.checked(path)
                        do { try FileManager.default.copyItem(at: input, to: output) }
                        catch { throw EarthAcquisitionError.storage }
                        let integrity = try index.files.integrity(index.files.checked(path, regularFile: true))
                        guard saved.bytes == integrity.bytes, saved.hash == integrity.hash else { throw EarthAcquisitionError.sourceChanged }
                        try index.pending(id)
                        try index.stage(id, bytes: saved.bytes, hash: saved.hash)
                        try index.complete(id, run: run)
                    }
                    try index.place(tile: tile, run: run, ordinal: ordinal)
                    ordinal += 1
                }
            }
            if request.detailPolicy != .strict
            {
                try source.forEachDetailException
                { data in
                    try Task.checkCancellation()
                    if let tile = try Self.intersectingTile(data, selection: selection, exception: true)
                    { try index.recordDetailException(tile) }
                }
            }
            guard ordinal > 0 else { throw EarthCaptureError.noCoverage }
            try EarthSourceMetadata.publishManifest(index: index, request: candidate)
            try index.finish(state: .downloaded)
        }
        try Task.checkCancellation()
        do { try FileManager.default.moveItem(at: staging, to: destination) }
        catch { throw EarthAcquisitionError.storage }
        do { return try await Self.open(directoryURL: destination) }
        catch
        {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    func verifiedSource() throws -> EarthAcquisitionIndex
    {
        let index = try EarthAcquisitionIndex(directoryURL: directoryURL, creating: nil, readOnly: true)
        let current = try index.snapshot()
        guard current.state == .downloaded, current.request == request, current.selectedTileCount == selectedTileCount,
              current.detailExceptionCount == detailExceptionCount, current.completedPayloadCount == completedPayloadCount else { throw EarthAcquisitionError.sourceChanged }
        return index
    }

    private static func intersectingTile(_ data: Data, selection: EarthRegionSelection, exception: Bool = false) throws -> EarthTileset.Tile?
    {
        let tile = try JSONDecoder().decode(EarthTileset.Tile.self, from: data)
        guard let uri = tile.content?.uri else { throw EarthAcquisitionError.invalidArchive }
        let metadata = exception && uri.hasPrefix("metadata/")
        let prefix = metadata ? "metadata/" : "tiles/"
        let suffix = metadata ? ".json" : ".glb"
        guard uri.hasPrefix(prefix), uri.hasSuffix(suffix), uri.utf8.count == prefix.count + 64 + suffix.count,
              uri.dropFirst(prefix.count).dropLast(suffix.count).allSatisfy({ $0.isASCII && $0.isHexDigit }),
              tile.contents == nil, (tile.children ?? []).isEmpty, tile.geometricError == 0 else { throw EarthAcquisitionError.invalidArchive }
        let match = try EarthSourceTileSelection(tile: tile, parentTransform: matrix_identity_double4x4, inheritedRefine: "REPLACE", selection: selection)
        return match == nil ? nil : tile
    }

    /// Completed-manifest identity used by prepared collections. For recovery,
    /// use matchesSource to check original payload hashes too. Reads bounded
    /// file buffers only; no transport, payload decode or journal writes.
    public func sourceIdentifier() async throws -> String
    {
        try Task.checkCancellation()
        let index = try EarthAcquisitionIndex(directoryURL: directoryURL, creating: nil, readOnly: true)
        let current = try index.snapshot()
        guard state == .downloaded, current.state == .downloaded, current.request == request
        else { throw EarthAcquisitionError.invalidArchive }
        return try index.files.integrity(index.files.checked("tileset.json", regularFile: true)).hash
    }
}

public enum EarthAcquisitionError: Error, Equatable, LocalizedError, Sendable
{
    case storage
    case invalidArchive
    case archiveInUse
    case sourceChanged
    case metadataTooLarge

    public var errorDescription: String?
    {
        switch self
        {
            case .storage: "The download could not be stored. Check available disk space and folder access. Completed files are retained."
            case .invalidArchive: "This folder is not a valid source archive for this selection."
            case .archiveInUse: "This source archive is already in use by another download."
            case .sourceChanged: "The source hierarchy or version has changed. Completed files are retained; start a new download to avoid mixing source versions."
            case .metadataTooLarge: "Source metadata exceeds the bounded JSON parser's size or nesting support. Completed files are retained."
        }
    }
}
