internal import MessEarthAssetKit
import Foundation

/// Encode an independently closed geometry region as one city page.
struct EarthVoxelRegion
{
    private let region: any EarthCityVoxelRegion
    private let settings: EarthVoxelGridSettings
    let bounds: EarthAssetBounds

    init(grid: any EarthCityVoxelGrid, cells: [SIMD3<Int32>], settings: EarthVoxelGridSettings) throws
    {
        region = try grid.region(cells: cells)
        bounds = EarthAssetBounds(minimum: region.minimum, maximum: region.maximum)
        self.settings = settings
    }

    func page(id: Int, stride step: Int32) throws -> (bytes: Data, faces: Int)
    {
        let vertices: [(SIMD3<Float>, SIMD4<Float>)]
        let indices: [UInt32]
        (vertices, indices) = try region.mesh(stride: step, sampled: settings.appearance == .sampledColors)
        var writer = try EarthAssetPageWriter(regionID: id, level: step == 8 ? .overview : .detail, maximumBytes: EarthAssetCatalog.maximumPackBytes)
        try writer.append(
            meshID: id,
            baseColor: settings.appearance.baseColor,
            isDoubleSided: false,
            width: 0,
            height: 0,
            pixels: Data(),
            sampler: nil,
            indices: indices,
            vertexCount: vertices.count
        )
        { i in (vertices[i].0, .zero, vertices[i].1) }
        return try (writer.finish(), indices.count / 6)
    }
}
