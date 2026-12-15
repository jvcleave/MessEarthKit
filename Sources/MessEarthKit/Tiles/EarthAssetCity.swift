internal import MessEarthAssetKit
import Darwin
import Foundation

/// Partition exactly once, before simplification. Each reduced surface
/// starts from the same compact native vertices, indices and material.
struct EarthAssetCity
{
    let collection: EarthPreparedCollection

    func export(directoryURL: URL, progress: @Sendable (EarthAssetExporter.Progress) -> Void) async throws -> URL
    {
        try Task.checkCancellation()
        _ = try EarthAssetExporter.checkedIndex(collection)
        guard collection.coversEntireSource, collection.modelCount > 0,
              collection.modelCount <= EarthAssetCatalog.maximumRegions else { throw EarthPreparationError.incompleteSource }
        let destination = try EarthAssetExporter.destination(directoryURL, source: collection.directoryURL, partitioned: false)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".earth-\(UUID().uuidString).partial")
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? manager.removeItem(at: staging) } }
        let files = EarthAcquisitionFiles(directoryURL: staging)
        let spatial = try EarthAssetSpatialProfile()
        let coarse = try EarthMeshOptimizationProfile(triangleFraction: 0.15, maximumErrorMeters: 3)
        let distant = try EarthMeshOptimizationProfile(triangleFraction: 0.35, maximumErrorMeters: 1.25)
        let medium = try EarthMeshOptimizationProfile(triangleFraction: 0.65, maximumErrorMeters: 0.4)
        var roots: [Int: String] = [:]
        var credits: Set<String> = []
        var regions: [EarthAssetCatalog.Region] = []
        var baseBytes = 0
        var draws = 0
        var pack = Data()
        var packID = 0
        func flush() throws
        {
            guard packID < 96 else { throw EarthAssetExportError.capacityExceeded }
            try files.write(pack, to: "levels-\(packID).bin")
            pack.removeAll(keepingCapacity: true)
            packID += 1
        }
        while roots.count < collection.modelCount
        {
            let batch = try await collection.models(offset: roots.count, limit: 64)
            guard !batch.isEmpty else { throw EarthPreparationError.sourceChanged }
            for model in batch
            {
                try Task.checkCancellation()
                try EarthAssetExporter.checkBudget(model, partitioned: true)
                let capture = try await collection.importModel(id: model.id)
                guard capture.incompleteReason == nil, capture.geographicOrigin == collection.geographicOrigin,
                      let root = capture.sourceFiles.first(where: { $0.relativePath == capture.rootSourcePath }),
                      roots.updateValue(EarthSourceAccess.digest(root.data), forKey: model.id) == nil
                else { throw EarthPreparationError.invalidCollection }
                credits.formUnion(capture.attributions)
                let fingerprint = EarthGLBExporter.fingerprint(capture)
                let meshes = try capture.meshes.map(EarthAssetPartition.compact)
                draws += meshes.count
                guard draws <= 8192 else { throw EarthAssetExportError.capacityExceeded }
                let pieces = try EarthAssetPartition.regions(meshes: meshes, materials: capture.materials, profile: spatial, textureLimit: nil)
                guard regions.count + pieces.count <= EarthAssetCatalog.maximumRegions else { throw EarthAssetExportError.capacityExceeded }
                for (ordinal, piece) in pieces.enumerated()
                {
                    let id = try EarthAssetExporter.regionID(model.id, ordinal: ordinal, partitioned: true)
                    try autoreleasepool
                    {
                        var errorMeters: Float = 0
                        func page(_ profile: EarthMeshOptimizationProfile?, limit: Int, overview: Bool = false) throws -> Data
                        {
                            var writer = try EarthAssetPageWriter(regionID: id, level: overview ? .overview : .detail, maximumBytes: spatial.maximumPageBytes)
                            for index in piece.indices
                            {
                                try Task.checkCancellation()
                                let mesh = meshes[index]
                                let material = capture.materials[mesh.materialIndex]
                                guard material.isUnlit, material.alphaMode == .opaque
                                else { throw EarthAssetExportError.unsupportedMaterial(modelID: model.id, meshID: mesh.id) }
                                let surface: EarthMesh
                                if let profile
                                {
                                    let reduced = try EarthMeshOptimization.optimize(
                                        mesh,
                                        material: material,
                                        options: EarthExportOptions(includeNormals: false),
                                        profile: profile,
                                        cityCopy: true
                                    )
                                    surface = reduced.mesh
                                    if overview { errorMeters = max(errorMeters, reduced.error) }
                                }
                                else { surface = mesh }
                                try EarthAssetRegion.appendLevel(surface, id: mesh.id, material: material, textureLimit: limit, writer: &writer)
                            }
                            return try writer.finish()
                        }
                        let base = try page(coarse, limit: 64, overview: true)
                        baseBytes += base.count
                        guard baseBytes <= EarthAssetCatalog.maximumCityBaseBytes else { throw EarthAssetExportError.capacityExceeded }
                        let far = try page(distant, limit: EarthAssetCatalog.Refinement.distant.textureLimit)
                        let near = try page(medium, limit: EarthAssetCatalog.Refinement.medium.textureLimit)
                        let native = try page(nil, limit: EarthAssetCatalog.Refinement.native.textureLimit)
                        let region = EarthAssetCatalog.Region(
                            id: id,
                            bounds: piece.bounds,
                            sourceSHA256: fingerprint,
                            overviewErrorMeters: errorMeters,
                            overview: base,
                            detail: native,
                            intermediate: .init(id: id, distant: far, medium: near)
                        )
                        try files.write(base, to: region.overview.name)
                        for bytes in [far, near, native]
                        {
                            if pack.count + bytes.count > EarthAssetCatalog.maximumPackBytes { try flush() }
                            pack.append(bytes)
                        }
                        regions.append(region)
                    }
                }
                progress(.init(phase: .writing, completedModels: roots.count, totalModels: collection.modelCount))
            }
        }
        if !pack.isEmpty { try flush() }
        let origin = collection.geographicOrigin
        let manifest = try EarthAssetCatalog.encode(
            sourceSHA256: collection.sourceIdentifier,
            coversEntireSource: true,
            origin: SIMD3(origin.latitude, origin.longitude, origin.ellipsoidHeight),
            attributions: credits.sorted(),
            overviewTriangleFraction: coarse.triangleFraction,
            maximumErrorMeters: coarse.maximumErrorMeters,
            overviewTextureDimension: 64,
            regions: regions
        )
        let catalog = try EarthAssetCatalog(manifestData: manifest)
        guard catalog.packs.count == packID else { throw EarthAssetExportError.invalidDelivery }
        let preview = EarthAssetPreviewWriter(bounds: catalog.bounds)
        for region in regions
        {
            let bytes = try read(files, name: region.overview.name, count: region.overview.byteCount)
            try preview.draw(catalog.decode(bytes, regionID: region.id, level: .overview))
        }
        for archive in catalog.packs
        {
            let bytes = try read(files, name: archive.name, count: archive.byteCount)
            for part in archive.pages
            {
                _ = try catalog.decode(bytes.subdata(in: part.range), regionID: part.regionID, refinement: part.level)
            }
        }
        try files.write(manifest, to: EarthAssetCatalog.manifestName)
        try preview.write(name: destination.deletingPathExtension().lastPathComponent, catalog: catalog, files: files)
        let current = try EarthAssetExporter.checkedIndex(collection)
        for (id, hash) in roots { try EarthAssetExporter.verifyModel(current, id: id, rootHash: hash) }
        try Task.checkCancellation()
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0
        else { throw errno == EEXIST ? EarthPreparationError.invalidDestination : EarthPreparationError.storage }
        published = true
        return destination
    }

    private func read(_ files: EarthAcquisitionFiles, name: String, count: Int) throws -> Data
    {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: files.checked(name, regularFile: true))
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: count + 1), bytes.count == count else { throw EarthAssetExportError.invalidDelivery }
        return bytes
    }
}
