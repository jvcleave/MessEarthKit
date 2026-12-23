internal import MessEarthAssetKit
import Foundation
import simd

/// Accumulate all source parts on one grid before assigning spatial pages.
/// The four levels share a region ID, one draw and the same world bounds.
struct EarthVoxelCity
{
    let request: EarthDownloadRequest
    let settings: EarthVoxelGridSettings

    func write(
        collection: EarthPreparedCollection,
        files: EarthAcquisitionFiles,
        maximumRegions: Int,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void
    ) async throws -> (EarthCityLayout, [EarthAssetCity.Source])
    {
        let grid = try EarthVoxelGrid(request: request, settings: settings)
        var sources: [EarthAssetCity.Source] = []
        var credits = Set<String>()
        while sources.count < collection.modelCount
        {
            let batch = try await collection.models(offset: sources.count, limit: 256)
            guard !batch.isEmpty else { throw EarthPreparationError.sourceChanged }
            for model in batch
            {
                try Task.checkCancellation()
                let capture = try await collection.importModel(id: model.id)
                guard capture.incompleteReason == nil, capture.geographicOrigin == collection.geographicOrigin,
                      let root = capture.sourceFiles.first(where: { $0.relativePath == capture.rootSourcePath })
                else { throw EarthPreparationError.invalidCollection }
                try autoreleasepool
                {
                    for mesh in capture.meshes
                    {
                        guard capture.materials.indices.contains(mesh.materialIndex) else { throw EarthPreparationError.invalidCollection }
                        let material = capture.materials[mesh.materialIndex]
                        guard material.alphaMode != .blend else { throw EarthAssetExportError.unsupportedMaterial(modelID: model.id, meshID: mesh.id) }
                        try grid.consume(mesh, material: material)
                    }
                }
                sources.append((model.id, EarthSourceAccess.digest(root.data)))
                credits.formUnion(capture.attributions)
                progress(.init(phase: .checking, completedModels: sources.count, totalModels: collection.modelCount))
            }
        }
        let layout = try layout(grid: grid, source: collection.sourceIdentifier, credits: credits.sorted(), files: files, maximumRegions: maximumRegions)
        progress(.init(phase: .writing, completedModels: sources.count, totalModels: collection.modelCount))
        return (layout, sources)
    }

    func layout(grid: EarthVoxelGrid, source: String, credits: [String], files: EarthAcquisitionFiles, maximumRegions: Int) throws -> EarthCityLayout
    {
        typealias Key = EarthVoxelGrid.Key
        // At worst 32^3 cells with six 168-byte quads each fit a 64 MiB page.
        // Arithmetic right shift also floors negative elevations.
        var groups: [Key: [Key]] = [:]
        for (offset, key) in grid.accumulated.keys.enumerated()
        {
            if offset.isMultiple(of: 4096) { try Task.checkCancellation() }
            groups[key &>> 5, default: []].append(key)
            guard groups.count <= maximumRegions else { throw EarthAssetExportError.capacityExceeded }
        }
        guard !groups.isEmpty else { throw EarthAssetExportError.invalidDelivery }
        let order: (Key, Key) -> Bool = { ($0.z, $0.x, $0.y) < ($1.z, $1.x, $1.y) }
        var entries: [EarthCityLayout.Entry] = []
        var nativeFaces = 0, overviewFaces = 0
        let error = Float(settings.size.rawValue * 8) * sqrt(Float(3))
        for key in groups.keys.sorted(by: order)
        {
            try Task.checkCancellation()
            try autoreleasepool
            {
                guard var cells = groups.removeValue(forKey: key) else { throw EarthAssetExportError.invalidDelivery }
                cells.sort(by: order)
                let region = EarthVoxelRegion(grid: grid, cells: cells, settings: settings)
                let id = entries.count + 1
                let native = try region.page(id: id, stride: 1)
                let medium = try region.page(id: id, stride: 2)
                let distant = try region.page(id: id, stride: 4)
                let overview = try region.page(id: id, stride: 8)
                nativeFaces += native.faces
                overviewFaces += overview.faces
                let intermediate = EarthAssetCatalog.Intermediate(id: id, distant: distant.bytes, medium: medium.bytes)
                let record = EarthAssetCatalog.Region(
                    id: id,
                    bounds: region.bounds,
                    sourceSHA256: source,
                    overviewErrorMeters: error,
                    overview: overview.bytes,
                    detail: native.bytes,
                    intermediate: intermediate
                )
                try files.write(overview.bytes, to: record.overview.name)
                try files.write(distant.bytes, to: intermediate.distant.name)
                try files.write(medium.bytes, to: intermediate.medium.name)
                try files.write(native.bytes, to: record.detail.name)
                entries.append(.init(region: record, draws: 1, intermediate: intermediate))
            }
        }
        let coarse = try EarthMeshOptimizationProfile(triangleFraction: min(1, Float(overviewFaces) / Float(nativeFaces)), maximumErrorMeters: error)
        let origin = request.center
        return EarthCityLayout(sourceSHA256: source, origin: SIMD3(origin.latitude, origin.longitude, origin.ellipsoidHeight), credits: credits, coarse: coarse, entries: entries)
    }
}
