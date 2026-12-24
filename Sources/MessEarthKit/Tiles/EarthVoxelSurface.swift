import Foundation
import simd

/// A layer holds a bounded run of adjacent columns, with one lit material.
/// One flat texel per cell keeps the color independent of face direction.
struct EarthVoxelSurface: Sendable
{
    struct Cell: Sendable
    {
        let key: EarthVoxelGrid.Key
        let mask: UInt8
        let color: SIMD4<UInt8>
    }

    static let side = 128
    static let batch = side * side
    let cells: [Cell]
    let faces: Int
    let axes: simd_double3x3
    let extent: SIMD3<Double>
    let settings: EarthVoxelGridSettings
    var layerCount: Int { 1 + (cells.count - 1) / Self.batch }

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        let sampled = settings.appearance == .sampledColors
        return try EarthCaptureGeometryEstimate(vertices: faces * 4, indices: faces * 6, textureBytes: sampled ? layerCount * Self.batch * 4 : 0, textureDimension: sampled ? Self.side : 0)
    }

    func layer(_ index: Int) throws -> (EarthMesh, EarthMaterial)
    {
        let start = index * Self.batch
        let end = min(cells.count, start + Self.batch)
        let sampled = settings.appearance == .sampledColors
        var colors = Array(repeating: SIMD4<UInt8>(repeating: 255), count: Self.batch)
        var vertices: [EarthVertex] = [], indices: [UInt32] = []
        let size = Double(settings.size.rawValue)
        for i in start ..< end
        {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let cell = cells[i], pixel = i - start
            colors[pixel] = cell.color
            let uv = (SIMD2<Float>(Float(pixel % Self.side), Float(pixel / Self.side)) + 0.5) / Float(Self.side)
            let base = SIMD3<Double>(cell.key) - extent / 2
            for side in 0 ..< 6 where cell.mask & (1 << side) != 0
            {
                let axis = side / 2
                let normal = SIMD3<Float>(axes * SIMD3<Double>(EarthVoxelGrid.directions[side]))
                var origin = base
                if side.isMultiple(of: 2) { origin[axis] += 1 }
                var u = SIMD3<Double>.zero, v = SIMD3<Double>.zero
                u[(axis + 1) % 3] = 1
                v[(axis + 2) % 3] = 1
                if !side.isMultiple(of: 2) { swap(&u, &v) }
                let offset = UInt32(vertices.count)
                for corner in [origin, origin + u, origin + u + v, origin + v]
                {
                    let position = SIMD3<Float>(axes * (corner * size))
                    vertices.append(EarthVertex(position: position, normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
                }
                indices.append(contentsOf: [offset, offset + 1, offset + 2, offset, offset + 2, offset + 3])
            }
        }
        let mesh = EarthMesh(id: index, name: "Voxel Grid \(index + 1)", vertices: vertices, triangleIndices: indices, materialIndex: 0)
        var texture: EarthTexture?
        if sampled
        {
            let png = try EarthTextureRaster.png(pixels: colors.withUnsafeBytes { Data($0) }, outputWidth: Self.side, outputHeight: Self.side)
            texture = EarthTexture(encodedImage: png, mimeType: "image/png", width: Self.side, height: Self.side, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
        }
        let material = EarthMaterial(name: sampled ? "Sampled Colors" : settings.appearance == .clay ? "Clay" : "Solid", baseColor: settings.appearance.baseColor, baseColorTexture: texture, metallic: 0, roughness: 0.92, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
        return (mesh, material)
    }
}
