internal import MessEarthAssetKit
import Darwin
import Foundation
import simd

/// A complete resident delivery. Ordinary overview regions keep their existing
/// partitions except for the meshes transferred to the paired region.
struct EarthAssetNeighborhood
{
    let overview: EarthAssetExportPlan
    let detail: EarthPreparedCollection
    let point: SIMD2<Double>

    private struct Extent
    {
        private var low = SIMD3<Float>(repeating: .infinity)
        private var high = SIMD3<Float>(repeating: -.infinity)

        mutating func include(_ mesh: EarthMesh)
        {
            for vertex in mesh.vertices
            {
                low = simd_min(low, vertex.position)
                high = simd_max(high, vertex.position)
            }
        }

        var bounds: EarthAssetBounds { EarthAssetBounds(minimum: low, maximum: high) }
    }

    func export(directoryURL: URL) async throws -> URL
    {
        try Task.checkCancellation()
        let base = overview.collection
        guard let profile = overview.optimizedOverview, let previous = overview.packages.first?.catalog.manifest,
              overview.coversEntireSource, base.geographicOrigin == detail.geographicOrigin,
              base.sourceIdentifier != detail.sourceIdentifier else { throw EarthAssetExportError.invalidSpatialProfile }
        let destination = try EarthAssetExporter.destination(directoryURL, source: base.directoryURL, partitioned: false)
        try EarthPreparedCollectionFiles.validateDestination(destination, outside: detail.directoryURL)
        let coarse = try EarthAssetColumn(collection: base, point: point)
        let fine = try EarthAssetColumn(collection: detail, point: point, parent: coarse.footprint)
        guard coarse.request.widthMeters == fine.request.widthMeters, coarse.request.depthMeters == fine.request.depthMeters,
              coarse.request.maximumGeometricErrorMeters > fine.request.maximumGeometricErrorMeters
        else { throw EarthAssetExportError.invalidSpatialProfile }

        let staging = destination.deletingLastPathComponent().appendingPathComponent(".earth-\(UUID().uuidString).partial")
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? manager.removeItem(at: staging) } }
        let files = EarthAcquisitionFiles(directoryURL: staging)
        let id = Int(UInt32.max)
        var parent = try EarthAssetPageWriter(regionID: id, level: .overview, maximumBytes: EarthAssetCatalog.maximumOverviewBytes)
        var parentBounds = Extent()
        var error: Float = 0
        var parentCount = 0
        var regions: [EarthAssetCatalog.Region] = []
        var attribution = Set(previous.attributions)
        let baseIndex = try EarthAssetExporter.checkedIndex(base)
        for model in overview.models
        {
            try Task.checkCancellation()
            let selected = coarse.models[model.id]
            let (capture, indices) = try await load(base, model: baseIndex.model(id: model.id), selection: selected)
            guard EarthGLBExporter.fingerprint(capture) == model.fingerprint else { throw EarthPreparationError.sourceChanged }
            let (meshes, errors) = try EarthAssetExporter.meshes(capture, modelID: model.id, spatial: nil, optimized: profile)
            for piece in model.regions
            {
                var remaining: [Int] = []
                var bounds = Extent()
                for index in piece.meshIndices
                {
                    let mesh = meshes[index]
                    if indices.contains(index)
                    {
                        try EarthAssetRegion.appendLevel(
                            mesh,
                            id: parentCount,
                            material: capture.materials[mesh.materialIndex],
                            textureLimit: profile.detailTextureDimension,
                            writer: &parent
                        )
                        parentCount += 1
                        error = max(error, errors[index])
                        parentBounds.include(mesh)
                    }
                    else
                    {
                        remaining.append(index)
                        bounds.include(mesh)
                    }
                }
                if remaining.isEmpty { continue }
                let pages = try EarthAssetRegion(
                    meshes: meshes,
                    materials: capture.materials,
                    indices: remaining,
                    modelID: model.id,
                    id: piece.record.id,
                    profile: overview.profile,
                    textureDimension: profile.overviewTextureDimension,
                    overviewBudget: piece.record.overview.byteCount,
                    detailBudget: piece.record.detail.byteCount,
                    optimizedOverview: profile,
                    meshErrors: errors
                )
                let region = EarthAssetCatalog.Region(
                    id: piece.record.id,
                    bounds: bounds.bounds,
                    sourceSHA256: model.fingerprint,
                    overviewErrorMeters: pages.errorMeters,
                    overview: pages.overview,
                    detail: pages.detail
                )
                try files.write(pages.overview, to: region.overview.name)
                try files.write(pages.detail, to: region.detail.name)
                regions.append(region)
            }
        }

        let small = try parent.finish()
        let fixedBytes = regions.reduce(small.count) { $0 + $1.overview.byteCount + $1.detail.byteCount }
        let budget = EarthAssetCatalog.maximumPageBytes - fixedBytes
        var child = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: budget)
        let skirt = EarthAssetSkirt(
            center: SIMD2<Float>(coarse.footprint.center),
            half: SIMD2<Float>(coarse.footprint.half),
            depth: Float(fine.request.maximumGeometricErrorMeters) * 0.5
        )
        var childBounds = Extent()
        var childCount = 0
        let detailIndex = try EarthAssetExporter.checkedIndex(detail)
        for modelID in fine.models.keys.sorted()
        {
            try Task.checkCancellation()
            let (capture, indices) = try await load(detail, model: detailIndex.model(id: modelID), selection: fine.models[modelID])
            attribution.formUnion(capture.attributions)
            for index in indices.sorted()
            {
                try Task.checkCancellation()
                let mesh = try skirt.closeBoundary(EarthAssetPartition.compact(capture.meshes[index]))
                guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthPreparationError.invalidCollection }
                let material = capture.materials[mesh.materialIndex]
                guard material.isUnlit, material.alphaMode == .opaque
                else { throw EarthAssetExportError.unsupportedMaterial(modelID: modelID, meshID: mesh.id) }
                try EarthAssetRegion.appendLevel(mesh, id: childCount, material: material, textureLimit: 16384, writer: &child)
                childCount += 1
                childBounds.include(mesh)
            }
        }
        let large = try child.finish()
        let pair = EarthAssetCatalog.Neighborhood(
            regionID: id,
            detailSourceSHA256: detail.sourceIdentifier,
            overviewBounds: parentBounds.bounds,
            detailBounds: childBounds.bounds,
            overviewRequestMeters: Float(coarse.request.maximumGeometricErrorMeters),
            detailRequestMeters: Float(fine.request.maximumGeometricErrorMeters)
        )
        let combined = EarthAssetBounds(
            minimum: simd_min(pair.overviewBounds.minimum, pair.detailBounds.minimum),
            maximum: simd_max(pair.overviewBounds.maximum, pair.detailBounds.maximum)
        )
        let region = EarthAssetCatalog.Region(
            id: id,
            bounds: combined,
            sourceSHA256: detail.sourceIdentifier,
            overviewErrorMeters: error,
            overview: small,
            detail: large
        )
        try files.write(small, to: region.overview.name)
        try files.write(large, to: region.detail.name)
        regions.append(region)
        let manifest = try EarthAssetCatalog.encode(
            sourceSHA256: base.sourceIdentifier,
            coversEntireSource: true,
            origin: previous.origin,
            attributions: attribution.sorted(),
            overviewTriangleFraction: previous.overviewTriangleFraction,
            maximumErrorMeters: previous.maximumErrorMeters,
            overviewTextureDimension: previous.overviewTextureDimension,
            regions: regions,
            optimizedOverview: previous.optimizedOverview,
            neighborhood: pair
        )
        guard manifest.count + large.count <= budget else { throw EarthAssetExportError.capacityExceeded }
        let catalog = try EarthAssetCatalog(manifestData: manifest)
        var draws = 0
        for entry in regions
        {
            for level in [EarthAssetCatalog.Level.overview, .detail]
            {
                let file = entry.file(level)
                let input = try FileHandle(forReadingFrom: files.checked(file.name, regularFile: true))
                defer { try? input.close() }
                let bytes = try input.read(upToCount: file.byteCount + 1) ?? Data()
                draws += try catalog.decode(bytes, regionID: entry.id, level: level).draws.count
                guard draws <= 8192 else { throw EarthAssetExportError.capacityExceeded }
            }
        }
        try files.write(manifest, to: EarthAssetCatalog.manifestName)
        try EarthAssetExporter.verify(EarthAssetPackagePlan(folder: "", manifest: manifest, catalog: catalog), files: files)
        try EarthAssetExporter.verifySources(overview)
        let current = try EarthAssetExporter.checkedIndex(detail)
        for (modelID, selection) in fine.models
        {
            try EarthAssetExporter.verifyModel(current, id: modelID, rootHash: selection.rootHash)
        }
        try Task.checkCancellation()
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0
        else { throw errno == EEXIST ? EarthPreparationError.invalidDestination : EarthPreparationError.storage }
        published = true
        return destination
    }

    private func load(
        _ collection: EarthPreparedCollection,
        model: EarthPreparedModel,
        selection: EarthAssetColumn.Selection?
    ) async throws -> (EarthCapture, Set<Int>)
    {
        try EarthAssetExporter.checkBudget(model, partitioned: true)
        let importer = EarthCaptureImporter(limits: collection.profile.importLimits)
        let (capture, ranges) = try await importer.importTiles(fileURL: model.rootSourceURL)
        guard capture.incompleteReason == nil, capture.geographicOrigin == collection.geographicOrigin,
              capture.triangleCount <= collection.profile.maximumIndicesPerModel / 3, ranges.count == model.tileCount
        else { throw EarthPreparationError.invalidCollection }
        guard let selection else { return (capture, []) }
        guard let root = capture.sourceFiles.first(where: { $0.relativePath == capture.rootSourcePath }),
              EarthSourceAccess.digest(root.data) == selection.rootHash else { throw EarthPreparationError.sourceChanged }
        var indices: Set<Int> = []
        for tile in selection.tiles
        {
            guard ranges.indices.contains(tile), !ranges[tile].isEmpty else { throw EarthAssetExportError.invalidSpatialProfile }
            indices.formUnion(ranges[tile])
        }
        return (capture, indices)
    }
}
