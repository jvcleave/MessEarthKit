import CryptoKit
import Foundation

public enum EarthAssetError: Error, Equatable, Sendable
{
    case unsupportedFormat
    case invalidIndex
    case invalidPage
    case integrityMismatch
    case capacityExceeded
}

public struct EarthAssetBounds: Codable, Sendable, Equatable
{
    public let minimum: SIMD3<Float>
    public let maximum: SIMD3<Float>

    public init(minimum: SIMD3<Float>, maximum: SIMD3<Float>)
    {
        self.minimum = minimum
        self.maximum = maximum
    }

    var isValid: Bool
    {
        (0 ..< 3).allSatisfy { minimum[$0].isFinite && maximum[$0].isFinite && minimum[$0] <= maximum[$0] }
    }
}

/// A flat two-level tree. Every region belongs to root zero and has exactly
/// one independently addressable page at each level. No paths come from clients.
public struct EarthAssetCatalog: Sendable
{
    public static let maximumManifestBytes = 4 * 1024 * 1024
    public static let maximumRegions = 4096
    public static let maximumOverviewBytes = 64 * 1024 * 1024
    public static let maximumPageBytes = 128 * 1024 * 1024
    public static let manifestName = "manifest.json"

    public enum Level: UInt32, Sendable { case overview = 0, detail = 1 }

    public struct File: Codable, Sendable
    {
        public let name: String
        public let byteCount: Int
        public let sha256: String

        init(name: String, bytes: Data)
        {
            self.name = name
            byteCount = bytes.count
            sha256 = EarthAssetCatalog.digest(bytes)
        }

        func validate(name: String) throws
        {
            guard self.name == name, (1 ... EarthAssetCatalog.maximumPageBytes).contains(byteCount),
                  EarthAssetCatalog.isDigest(sha256) else { throw EarthAssetError.invalidIndex }
        }
    }

    public struct Region: Codable, Sendable, Identifiable
    {
        public let id: Int
        public let parentID: Int
        public let bounds: EarthAssetBounds
        public let sourceSHA256: String
        public let overviewErrorMeters: Float
        public let overview: File
        public let detail: File

        public init(id: Int, bounds: EarthAssetBounds, sourceSHA256: String, overviewErrorMeters: Float, overview: Data, detail: Data)
        {
            self.id = id
            parentID = 0
            self.bounds = bounds
            self.sourceSHA256 = sourceSHA256
            self.overviewErrorMeters = overviewErrorMeters
            self.overview = File(name: "overview-\(id).bin", bytes: overview)
            self.detail = File(name: "detail-\(id).bin", bytes: detail)
        }

        public func file(_ level: Level) -> File
        { level == .overview ? overview : detail }
    }

    /// Optional provenance for a complete distant representation. Both levels
    /// use the reduced geometry. The detail image is also an optimized copy.
    public struct OptimizedOverview: Codable, Equatable, Sendable
    {
        public let detailTextureDimension: Int
        public let sourceTriangleCount: Int

        public init(detailTextureDimension: Int, sourceTriangleCount: Int)
        {
            self.detailTextureDimension = detailTextureDimension
            self.sourceTriangleCount = sourceTriangleCount
        }
    }

    /// One complete column with two independently captured surfaces.
    /// Request spacing controls selection. It does not bound the difference
    /// between two acquisitions of the same location.
    public struct Neighborhood: Codable, Sendable
    {
        public let regionID: Int
        public let detailSourceSHA256: String
        public let overviewBounds: EarthAssetBounds
        public let detailBounds: EarthAssetBounds
        public let overviewRequestMeters: Float
        public let detailRequestMeters: Float

        public init(
            regionID: Int,
            detailSourceSHA256: String,
            overviewBounds: EarthAssetBounds,
            detailBounds: EarthAssetBounds,
            overviewRequestMeters: Float,
            detailRequestMeters: Float
        )
        {
            self.regionID = regionID
            self.detailSourceSHA256 = detailSourceSHA256
            self.overviewBounds = overviewBounds
            self.detailBounds = detailBounds
            self.overviewRequestMeters = overviewRequestMeters
            self.detailRequestMeters = detailRequestMeters
        }
    }

    public struct Manifest: Codable, Sendable
    {
        public let version: Int
        public let profile: String
        public let sourceSHA256: String
        public let coversEntireSource: Bool
        /// WGS84 latitude and longitude in degrees, ellipsoid height in meters.
        public let origin: SIMD3<Double>
        public let attributions: [String]
        public let overviewTriangleFraction: Float
        public let maximumErrorMeters: Float
        public let overviewTextureDimension: Int
        public let regions: [Region]
        public let optimizedOverview: OptimizedOverview?
        public let neighborhood: Neighborhood?
    }

    public let manifest: Manifest
    /// Identity of the exact manifest bytes, including the hashes of every page.
    public let sha256: String
    public let bounds: EarthAssetBounds
    public let overviewByteCount: Int
    private let indices: [Int: Int]

    public static func encode(
        sourceSHA256: String,
        coversEntireSource: Bool,
        origin: SIMD3<Double>,
        attributions: [String],
        overviewTriangleFraction: Float,
        maximumErrorMeters: Float,
        overviewTextureDimension: Int,
        regions: [Region],
        optimizedOverview: OptimizedOverview? = nil,
        neighborhood: Neighborhood? = nil
    ) throws -> Data
    {
        let manifest = Manifest(
            version: neighborhood == nil ? 1 : 2,
            profile: neighborhood == nil ? "opaque-unlit-rgba8" : "opaque-unlit-neighborhood-rgba8",
            sourceSHA256: sourceSHA256,
            coversEntireSource: coversEntireSource,
            origin: origin,
            attributions: attributions,
            overviewTriangleFraction: overviewTriangleFraction,
            maximumErrorMeters: maximumErrorMeters,
            overviewTextureDimension: overviewTextureDimension,
            regions: regions,
            optimizedOverview: optimizedOverview,
            neighborhood: neighborhood
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(manifest)
        _ = try Self(manifestData: bytes)
        return bytes
    }

    public init(manifestData: Data, expectedSHA256: String? = nil) throws
    {
        guard manifestData.count <= Self.maximumManifestBytes else { throw EarthAssetError.capacityExceeded }
        sha256 = Self.digest(manifestData)
        if let expectedSHA256, sha256 != expectedSHA256 { throw EarthAssetError.integrityMismatch }
        do { manifest = try JSONDecoder().decode(Manifest.self, from: manifestData) }
        catch { throw EarthAssetError.invalidIndex }
        switch (manifest.version, manifest.profile, manifest.neighborhood)
        {
            case (1, "opaque-unlit-rgba8", nil): break
            case let (2, "opaque-unlit-neighborhood-rgba8", pair?):
                guard manifest.optimizedOverview != nil, Self.isDigest(pair.detailSourceSHA256),
                      pair.detailSourceSHA256 != manifest.sourceSHA256,
                      pair.overviewRequestMeters.isFinite, pair.overviewRequestMeters > pair.detailRequestMeters,
                      pair.detailRequestMeters > 0, pair.overviewBounds.isValid, pair.detailBounds.isValid,
                      let region = manifest.regions.first(where: { $0.id == pair.regionID }),
                      region.sourceSHA256 == pair.detailSourceSHA256
                else { throw EarthAssetError.invalidIndex }
                for axis in 0 ..< 3
                {
                    guard region.bounds.minimum[axis] == min(pair.overviewBounds.minimum[axis], pair.detailBounds.minimum[axis]),
                          region.bounds.maximum[axis] == max(pair.overviewBounds.maximum[axis], pair.detailBounds.maximum[axis]),
                          max(pair.overviewBounds.minimum[axis], pair.detailBounds.minimum[axis])
                          <= min(pair.overviewBounds.maximum[axis], pair.detailBounds.maximum[axis])
                    else { throw EarthAssetError.invalidIndex }
                }
            default: throw EarthAssetError.unsupportedFormat
        }
        guard Self.isDigest(manifest.sourceSHA256), (-90 ... 90).contains(manifest.origin.x),
              (-180 ... 180).contains(manifest.origin.y), manifest.origin.z.isFinite,
              manifest.overviewTriangleFraction > 0, manifest.overviewTriangleFraction <= 1,
              manifest.maximumErrorMeters.isFinite, manifest.maximumErrorMeters >= 0,
              (1 ... 1024).contains(manifest.overviewTextureDimension),
              (1 ... Self.maximumRegions).contains(manifest.regions.count),
              let first = manifest.regions.first else { throw EarthAssetError.invalidIndex }

        if let optimized = manifest.optimizedOverview
        {
            guard manifest.coversEntireSource, optimized.sourceTriangleCount > 0,
                  (manifest.overviewTextureDimension ... 1024).contains(optimized.detailTextureDimension)
            else { throw EarthAssetError.invalidIndex }
        }

        var lookup: [Int: Int] = [:]
        var bytes = 0
        var minimum = first.bounds.minimum
        var maximum = first.bounds.maximum
        for (offset, region) in manifest.regions.enumerated()
        {
            guard region.id > 0, UInt32(exactly: region.id) != nil, region.parentID == 0,
                  lookup.updateValue(offset, forKey: region.id) == nil, region.bounds.isValid,
                  Self.isDigest(region.sourceSHA256), region.overviewErrorMeters.isFinite,
                  region.overviewErrorMeters >= 0, region.overviewErrorMeters <= manifest.maximumErrorMeters,
                  region.overview.sha256 != region.detail.sha256 else { throw EarthAssetError.invalidIndex }
            try region.overview.validate(name: "overview-\(region.id).bin")
            try region.detail.validate(name: "detail-\(region.id).bin")
            bytes += region.overview.byteCount
            guard bytes <= Self.maximumOverviewBytes else { throw EarthAssetError.capacityExceeded }
            for axis in 0 ..< 3
            {
                minimum[axis] = min(minimum[axis], region.bounds.minimum[axis])
                maximum[axis] = max(maximum[axis], region.bounds.maximum[axis])
            }
        }
        indices = lookup
        bounds = EarthAssetBounds(minimum: minimum, maximum: maximum)
        overviewByteCount = bytes
    }

    public func region(_ id: Int) throws -> Region
    {
        guard let index = indices[id] else { throw EarthAssetError.invalidIndex }
        return manifest.regions[index]
    }

    /// The caller reads only the named, bounded file for this region and level.
    public func decode(_ bytes: Data, regionID: Int, level: Level) throws -> EarthAssetPage
    {
        try Task.checkCancellation()
        let region = try region(regionID)
        let file = region.file(level)
        guard bytes.count == file.byteCount, Self.digest(bytes) == file.sha256 else { throw EarthAssetError.integrityMismatch }
        let limit = manifest.optimizedOverview?.detailTextureDimension ?? 16384
        if let pair = manifest.neighborhood, pair.regionID == regionID
        {
            return try EarthAssetPage(
                bytes: bytes,
                region: region,
                level: level,
                maximumDimension: level == .overview ? limit : 16384,
                exactBounds: level == .overview ? pair.overviewBounds : pair.detailBounds
            )
        }
        return try EarthAssetPage(
            bytes: bytes,
            region: region,
            level: level,
            maximumDimension: level == .overview ? manifest.overviewTextureDimension : limit
        )
    }

    static func digest(_ bytes: Data) -> String
    { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    private static func isDigest(_ value: String) -> Bool
    { value.utf8.count == 64 && value.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) } }
}
