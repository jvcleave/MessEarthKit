internal import MessEarthAssetKit
import Foundation

/// Only compact, immutable inputs survive the import task. Decoder objects,
/// source files and the preparation index stay with the importing worker.
struct EarthCityModel: Sendable
{
    struct Profiles: Sendable
    {
        let spatial: EarthAssetSpatialProfile
        let coarse: EarthMeshOptimizationProfile
        let distant: EarthMeshOptimizationProfile
        let medium: EarthMeshOptimizationProfile

        init() throws
        {
            spatial = try EarthAssetSpatialProfile()
            coarse = try EarthMeshOptimizationProfile(triangleFraction: 0.15, maximumErrorMeters: 3)
            distant = try EarthMeshOptimizationProfile(triangleFraction: 0.35, maximumErrorMeters: 1.25)
            medium = try EarthMeshOptimizationProfile(triangleFraction: 0.65, maximumErrorMeters: 0.4)
        }
    }

    struct Written: Sendable
    {
        let id: Int
        let rootHash: String
        let credits: [String]
        let entries: [EarthCityLayout.Entry]
    }

    let modelID: Int
    let pieces: [EarthAssetPartition]
    private let meshes: [EarthMesh]
    private let materials: [EarthMaterial]
    private let rootHash: String
    private let fingerprint: String
    private let credits: [String]

    init(collection: EarthPreparedCollection, id: Int, spatial: EarthAssetSpatialProfile) async throws
    {
        try Task.checkCancellation()
        let capture = try await collection.importModel(id: id)
        guard capture.incompleteReason == nil, capture.geographicOrigin == collection.geographicOrigin,
              let root = capture.sourceFiles.first(where: { $0.relativePath == capture.rootSourcePath })
        else { throw EarthPreparationError.invalidCollection }
        modelID = id
        rootHash = EarthSourceAccess.digest(root.data)
        fingerprint = EarthGLBExporter.fingerprint(capture)
        credits = capture.attributions
        materials = capture.materials
        meshes = try capture.meshes.map(EarthAssetPartition.compact)
        pieces = try EarthAssetPartition.regions(
            meshes: meshes,
            materials: materials,
            profile: spatial,
            textureLimit: nil,
            city: true
        )
    }

    func write(firstID: Int, profiles: Profiles, files: EarthAcquisitionFiles) throws -> Written
    {
        var entries: [EarthCityLayout.Entry] = []
        for (ordinal, piece) in pieces.enumerated()
        {
            try Task.checkCancellation()
            let id = firstID + ordinal
            try autoreleasepool
            {
                let limit = EarthAssetCatalog.maximumPackBytes
                var overview = try EarthAssetPageWriter(regionID: id, level: .overview, maximumBytes: limit)
                var farWriter = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
                var nearWriter = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
                var detail = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
                var errorMeters: Float = 0
                for index in piece.indices
                {
                    try Task.checkCancellation()
                    try autoreleasepool
                    {
                        let mesh = meshes[index]
                        let material = materials[mesh.materialIndex]
                        guard material.isUnlit, material.alphaMode == .opaque
                        else { throw EarthAssetExportError.unsupportedMaterial(modelID: modelID, meshID: mesh.id) }
                        let source = try EarthAssetRegion.LevelSource(material)
                        func reduce(_ profile: EarthMeshOptimizationProfile, limit: Int, writer: inout EarthAssetPageWriter) throws -> Float
                        {
                            let reduced = try EarthMeshOptimization.optimize(
                                mesh,
                                material: material,
                                options: EarthExportOptions(includeNormals: false),
                                profile: profile,
                                cityCopy: true
                            )
                            try source.append(reduced.mesh, id: mesh.id, textureLimit: limit, writer: &writer)
                            return reduced.error
                        }
                        errorMeters = try max(errorMeters, reduce(profiles.coarse, limit: 64, writer: &overview))
                        _ = try reduce(profiles.distant, limit: EarthAssetCatalog.Refinement.distant.textureLimit, writer: &farWriter)
                        _ = try reduce(profiles.medium, limit: EarthAssetCatalog.Refinement.medium.textureLimit, writer: &nearWriter)
                        try source.append(mesh, id: mesh.id, textureLimit: EarthAssetCatalog.Refinement.native.textureLimit, writer: &detail)
                    }
                }
                let base = try overview.finish()
                let far = try farWriter.finish()
                let near = try nearWriter.finish()
                let native = try detail.finish()
                let middle = EarthAssetCatalog.Intermediate(id: id, distant: far, medium: near)
                let region = EarthAssetCatalog.Region(
                    id: id,
                    bounds: piece.bounds,
                    sourceSHA256: fingerprint,
                    overviewErrorMeters: errorMeters,
                    overview: base,
                    detail: native,
                    intermediate: middle
                )
                for (data, file) in [(base, region.overview), (far, middle.distant), (near, middle.medium), (native, region.detail)]
                {
                    try Task.checkCancellation()
                    try files.write(data, to: file.name)
                }
                entries.append(.init(region: region, draws: piece.indices.count, intermediate: middle))
            }
        }
        return Written(id: modelID, rootHash: rootHash, credits: credits, entries: entries)
    }
}
