internal import MessEarthAssetKit
import Foundation

/// Opt in to spatially subdivided, independently readable version 1 packages.
/// The payload budget counts both levels and leaves room for a full manifest.
public struct EarthAssetSpatialProfile: Encodable, Sendable
{
    public let maximumPageBytes: Int
    public let maximumAreaPayloadBytes: Int
    public let targetSpanMeters: Float

    public init(
        maximumPageBytes: Int = 8 * 1024 * 1024,
        maximumAreaPayloadBytes: Int = 96 * 1024 * 1024,
        targetSpanMeters: Float = 96
    ) throws
    {
        guard (1 ... EarthAssetCatalog.maximumPageBytes).contains(maximumPageBytes),
              (maximumPageBytes ... EarthAssetCatalog.maximumPageBytes).contains(maximumAreaPayloadBytes),
              maximumAreaPayloadBytes <= 128 * 1024 * 1024 - EarthAssetCatalog.maximumManifestBytes,
              targetSpanMeters.isFinite, targetSpanMeters > 0 else { throw EarthAssetExportError.invalidSpatialProfile }
        self.maximumPageBytes = maximumPageBytes
        self.maximumAreaPayloadBytes = maximumAreaPayloadBytes
        self.targetSpanMeters = targetSpanMeters
    }
}

/// A separate, explicitly approximate copy of an entire prepared collection.
/// Both levels keep the reduced surface, with independently scaled images.
public struct EarthAssetOverviewProfile: Sendable
{
    public let geometry: EarthMeshOptimizationProfile
    public let detailTextureDimension: Int
    public let overviewTextureDimension: Int
    public let maximumTriangles: Int
    public let maximumBytes: Int
    public let maximumRegions: Int
    let pages: EarthAssetSpatialProfile

    public init(
        geometry: EarthMeshOptimizationProfile,
        detailTextureDimension: Int = 160,
        overviewTextureDimension: Int = 64,
        maximumTriangles: Int = 250000,
        maximumBytes: Int = 64 * 1024 * 1024,
        maximumRegions: Int = 32
    ) throws
    {
        guard (1 ... 1024).contains(detailTextureDimension),
              (1 ... detailTextureDimension).contains(overviewTextureDimension),
              maximumTriangles > 0, (1 ... EarthAssetCatalog.maximumOverviewBytes).contains(maximumBytes),
              (1 ... EarthAssetCatalog.maximumRegions).contains(maximumRegions)
        else { throw EarthAssetExportError.invalidOverview }
        self.geometry = geometry
        self.detailTextureDimension = detailTextureDimension
        self.overviewTextureDimension = overviewTextureDimension
        self.maximumTriangles = maximumTriangles
        self.maximumBytes = maximumBytes
        self.maximumRegions = maximumRegions
        pages = try EarthAssetSpatialProfile(targetSpanMeters: 512)
    }
}

struct EarthAssetPageCounts: Encodable, Sendable
{
    var vertices = 0
    var triangles = 0
    var draws = 0
    var textures = 0
    var textureBytes = 0
    var additionalMipBytes = 0

    mutating func add(_ mesh: EarthMesh, width: Int, height: Int, mipmaps: Bool)
    {
        vertices += mesh.vertices.count
        triangles += mesh.triangleIndices.count / 3
        draws += 1
        guard width > 0 else { return }
        textures += 1
        textureBytes += width * height * 4
        if mipmaps
        {
            var w = width
            var h = height
            while w > 1 || h > 1
            {
                w = max(1, w / 2)
                h = max(1, h / 2)
                additionalMipBytes += w * h * 4
            }
        }
    }
}

struct EarthAssetPlannedRegion: Encodable, Sendable
{
    let modelID: Int
    let meshIndices: [Int]
    let inputVertices: Int
    let record: EarthAssetCatalog.Region
    let detailCounts: EarthAssetPageCounts
    let overviewCounts: EarthAssetPageCounts
}

struct EarthAssetPackagePlan: Sendable
{
    let folder: String
    let manifest: Data
    let catalog: EarthAssetCatalog
}

public struct EarthAssetExportPlan: Sendable
{
    struct Model: Sendable
    {
        let id: Int
        let rootHash: String
        let fingerprint: String
        let regions: [EarthAssetPlannedRegion]
        let attributions: [String]
    }

    private struct Area: Encodable
    {
        let folder: String
        let manifestSHA256: String
        let bounds: EarthAssetBounds
        let byteCount: Int
        let regions: [EarthAssetPlannedRegion]
    }

    private struct Inventory: Encodable
    {
        let version = 1
        let sourceSHA256: String
        let origin: SIMD3<Double>
        let coversEntireSource: Bool
        let spatial: EarthAssetSpatialProfile
        let areas: [Area]
    }

    /// SHA-256 of manifest.json for a single package, or areas.json for a spatial export.
    public let manifestSHA256: String
    public let regionCount: Int
    public let coversEntireSource: Bool
    public let overviewByteCount: Int
    public let outputByteCount: Int
    public let detailTriangleCount: Int
    public let detailTextureByteCount: Int
    public let largestPageByteCount: Int
    public let maximumReportedErrorMeters: Float
    public let optimizedOverview: EarthAssetOverviewProfile?
    public var packageCount: Int { packages.count }
    public var selectedModelCount: Int { models.count }

    let collection: EarthPreparedCollection
    let profile: EarthMeshOptimizationProfile
    let spatial: EarthAssetSpatialProfile?
    let models: [Model]
    let packages: [EarthAssetPackagePlan]
    let inventory: Data?
    let packageByRegion: [Int: Int]

    init(
        collection: EarthPreparedCollection,
        profile: EarthMeshOptimizationProfile,
        textureDimension: Int,
        spatial: EarthAssetSpatialProfile?,
        models: [Model],
        optimizedOverview: EarthAssetOverviewProfile?,
        sourceTriangleCount: Int
    ) throws
    {
        self.collection = collection
        self.profile = profile
        self.spatial = spatial
        self.optimizedOverview = optimizedOverview
        self.models = models
        let origin = collection.geographicOrigin
        let coordinate = SIMD3(origin.latitude, origin.longitude, origin.ellipsoidHeight)
        let entire = collection.coversEntireSource && models.count == collection.modelCount
        coversEntireSource = entire
        let all = models.flatMap(\.regions)
        regionCount = all.count
        detailTriangleCount = all.reduce(0) { $0 + $1.detailCounts.triangles }
        detailTextureByteCount = all.reduce(0) { $0 + $1.detailCounts.textureBytes }
        largestPageByteCount = all.reduce(0) { max($0, $1.record.detail.byteCount, $1.record.overview.byteCount) }
        maximumReportedErrorMeters = all.reduce(0) { max($0, $1.record.overviewErrorMeters) }
        var provenance: EarthAssetCatalog.OptimizedOverview?
        if let optimizedOverview
        {
            guard entire, regionCount <= optimizedOverview.maximumRegions,
                  detailTriangleCount <= optimizedOverview.maximumTriangles,
                  all.reduce(0, { $0 + $1.detailCounts.draws + $1.overviewCounts.draws }) <= 8192
            else { throw EarthAssetExportError.capacityExceeded }
            provenance = EarthAssetCatalog.OptimizedOverview(
                detailTextureDimension: optimizedOverview.detailTextureDimension,
                sourceTriangleCount: sourceTriangleCount
            )
        }
        let groups: [[Int]]
        if let spatial
        {
            let items = all.enumerated().map
            { index, region in
                EarthAssetPartition.Item(
                    index: index,
                    bounds: region.record.bounds,
                    bytes: region.record.overview.byteCount + region.record.detail.byteCount,
                    overviewBytes: region.record.overview.byteCount,
                    draws: region.overviewCounts.draws + region.detailCounts.draws
                )
            }
            groups = try EarthAssetPartition.split(items, payloadLimit: spatial.maximumAreaPayloadBytes).map(\.indices)
        }
        else { groups = [Array(all.indices)] }

        var credits: [Int: [String]] = [:]
        for model in models { credits[model.id] = model.attributions }
        var lookup: [Int: Int] = [:]
        var deliveries: [EarthAssetPackagePlan] = []
        var areas: [Area] = []
        var total = 0
        var overview = 0
        for (index, indices) in groups.enumerated()
        {
            try Task.checkCancellation()
            let regions = indices.map { all[$0] }
            var attribution: Set<String> = []
            for region in regions
            {
                guard lookup.updateValue(index, forKey: region.record.id) == nil,
                      let values = credits[region.modelID] else { throw EarthAssetExportError.invalidDelivery }
                attribution.formUnion(values)
            }
            let manifest = try EarthAssetCatalog.encode(
                sourceSHA256: collection.sourceIdentifier,
                coversEntireSource: entire && groups.count == 1,
                origin: coordinate,
                attributions: attribution.sorted(),
                overviewTriangleFraction: profile.triangleFraction,
                maximumErrorMeters: profile.maximumErrorMeters,
                overviewTextureDimension: textureDimension,
                regions: regions.map(\.record),
                optimizedOverview: provenance
            )
            let catalog = try EarthAssetCatalog(manifestData: manifest)
            let folder = spatial == nil ? "" : String(format: "Area-%04d.messearth", index + 1)
            deliveries.append(EarthAssetPackagePlan(folder: folder, manifest: manifest, catalog: catalog))
            let size = regions.reduce(manifest.count + catalog.overviewByteCount) { $0 + $1.record.detail.byteCount }
            areas.append(Area(folder: folder, manifestSHA256: catalog.sha256, bounds: catalog.bounds, byteCount: size, regions: regions))
            total += size
            overview += catalog.overviewByteCount
        }
        guard let first = deliveries.first, lookup.count == all.count else { throw EarthAssetExportError.invalidDelivery }
        packages = deliveries
        packageByRegion = lookup
        if let spatial
        {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(Inventory(
                sourceSHA256: collection.sourceIdentifier,
                origin: coordinate,
                coversEntireSource: entire,
                spatial: spatial,
                areas: areas
            ))
            guard data.count <= 16 * 1024 * 1024 else { throw EarthAssetExportError.capacityExceeded }
            inventory = data
            manifestSHA256 = EarthSourceAccess.digest(data)
            total += data.count
        }
        else
        {
            inventory = nil
            manifestSHA256 = first.catalog.sha256
        }
        if let optimizedOverview, total > optimizedOverview.maximumBytes { throw EarthAssetExportError.capacityExceeded }
        outputByteCount = total
        overviewByteCount = overview
    }
}
