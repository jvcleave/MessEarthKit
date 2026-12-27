import Foundation
import simd

/// A layer is one mesh with one palette or a uniform material.
struct EarthPointSurface: Sendable
{
    struct Point: Sendable
    {
        let center: SIMD3<Float>
        let color: SIMD4<UInt8>
    }

    static let side = 128
    static let batch = side * side
    let points: [Point]
    let axes: simd_double3x3
    let settings: EarthPointCloudSettings
    var layerCount: Int { 1 + (points.count - 1) / Self.batch }

    static func name(layer: Int) -> String { "Point Cloud \(layer + 1)" }

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        let sampled = settings.solidSRGB == nil
        return try EarthCaptureGeometryEstimate(
            vertices: points.count * settings.shape.vertices,
            indices: points.count * settings.shape.triangles * 3,
            textureBytes: sampled ? layerCount * Self.batch * 4 : 0,
            textureDimension: sampled ? Self.side : 0
        )
    }

    /// Offsets and normals are already in capture coordinates when instanced.
    private func marker() -> (vertices: [(SIMD3<Float>, SIMD3<Float>)], indices: [UInt32])
    {
        var offsets: [SIMD3<Double>] = []
        var normals: [SIMD3<Double>] = []
        var indices: [UInt32] = []
        switch settings.shape
        {
            case .diamond:
                offsets = [SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 0, 1)]
                indices = [0, 2, 3, 0, 3, 4, 0, 4, 5, 0, 5, 2, 1, 3, 2, 1, 4, 3, 1, 5, 4, 1, 2, 5]
            case .round:
                // Icosahedron with unit half-width and radial shading normals.
                let a = (sqrt(5.0) - 1) / 2
                offsets = [
                    SIMD3(-a, 1, 0), SIMD3(a, 1, 0), SIMD3(-a, -1, 0), SIMD3(a, -1, 0),
                    SIMD3(0, -a, 1), SIMD3(0, a, 1), SIMD3(0, -a, -1), SIMD3(0, a, -1),
                    SIMD3(1, 0, -a), SIMD3(1, 0, a), SIMD3(-1, 0, -a), SIMD3(-1, 0, a),
                ]
                indices = [
                    0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11,
                    1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                    3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9,
                    4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1,
                ]
            case .cube:
                for axis in 0 ..< 3
                {
                    for sign in [-1.0, 1.0]
                    {
                        var n = SIMD3<Double>.zero, u = n, v = n
                        n[axis] = sign
                        u[(axis + 1) % 3] = 1
                        v[(axis + 2) % 3] = sign
                        let base = UInt32(offsets.count)
                        offsets += [n - u - v, n + u - v, n + u + v, n - u + v]
                        normals += [n, n, n, n]
                        indices += [base, base + 1, base + 2, base, base + 2, base + 3]
                    }
                }
        }
        let radius = Double(settings.sizeCentimeters) / 200
        let vertices = offsets.indices.map
        { i in
            let normal = normals.isEmpty ? simd_normalize(offsets[i]) : normals[i]
            return (SIMD3<Float>(axes * offsets[i] * radius), SIMD3<Float>(axes * normal))
        }
        return (vertices, indices)
    }

    func layer(_ index: Int) throws -> (EarthMesh, EarthMaterial)
    {
        let start = index * Self.batch
        let end = min(points.count, start + Self.batch)
        let stamp = marker()
        var vertices: [EarthVertex] = [], indices: [UInt32] = []
        vertices.reserveCapacity((end - start) * stamp.vertices.count)
        indices.reserveCapacity((end - start) * stamp.indices.count)
        let sampled = settings.solidSRGB == nil
        var colors = Array(repeating: SIMD4<UInt8>(repeating: 255), count: sampled ? Self.batch : 0)
        for i in start ..< end
        {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let point = points[i], pixel = i - start
            var uv = SIMD2<Float>.zero
            if sampled
            {
                colors[pixel] = point.color
                uv = (SIMD2<Float>(Float(pixel % Self.side), Float(pixel / Self.side)) + 0.5) / Float(Self.side)
            }
            let base = UInt32(vertices.count)
            for (offset, normal) in stamp.vertices
            {
                vertices.append(EarthVertex(position: point.center + offset, normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
            }
            for local in stamp.indices { indices.append(base + local) }
        }
        let mesh = EarthMesh(id: index, name: Self.name(layer: index), vertices: vertices, triangleIndices: indices, materialIndex: 0)
        var texture: EarthTexture?
        if sampled
        {
            let png = try EarthTextureRaster.png(pixels: colors.withUnsafeBytes { Data($0) }, outputWidth: Self.side, outputHeight: Self.side)
            texture = EarthTexture(encodedImage: png, mimeType: "image/png", width: Self.side, height: Self.side, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
        }
        let color = EarthUSDZBuildingSettings.linearColor(settings.solidSRGB ?? 0xFFFFFF)
        let material = EarthMaterial(name: sampled ? "Sampled Colors" : "Solid", baseColor: color, baseColorTexture: texture, metallic: 0, roughness: 0.72, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
        return (mesh, material)
    }
}
