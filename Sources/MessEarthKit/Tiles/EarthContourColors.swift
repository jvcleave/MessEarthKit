import Foundation
import simd

/// Index the unscaled contour joints, then stream original triangles once.
/// Keep the nearest visible surface within one grid spacing horizontally
/// and one meter vertically. This favors the right floor on a tall facade.
final class EarthContourColors
{
    private typealias Key = SIMD3<Int32>
    private typealias Vector = SIMD3<Float>
    private typealias Pixel = SIMD4<UInt8>
    private var buckets: [Key: [Int]] = [:]
    private let scale: Vector
    private let interval: Float
    private let points: [Vector]
    private let segments: [SIMD2<Int>]
    private let extend: Bool
    private var distance: [Float]
    private var colors: [Pixel]

    init(positions: [SIMD3<Float>], segments: [SIMD2<Int>], spacing: Int, interval: Int, extend: Bool, fallback: UInt32) throws
    {
        let scale = Vector(1 / Float(spacing), 1, 1 / Float(spacing))
        self.scale = scale
        self.interval = Float(interval)
        self.segments = segments
        self.extend = extend
        points = positions.map { $0 * scale }
        distance = Array(repeating: .infinity, count: points.count)
        let missing = Pixel(UInt8(truncatingIfNeeded: fallback >> 16), UInt8(truncatingIfNeeded: fallback >> 8), UInt8(truncatingIfNeeded: fallback), 255)
        colors = Array(repeating: missing, count: points.count)
        for (i, p) in points.enumerated()
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard simd_reduce_max(abs(p)) < 1e9 else { throw EarthUSDZExportError.sourceChanged }
            let key = Key(Int32(floor(p.x)), Int32((p.y / self.interval).rounded()), Int32(floor(p.z)))
            buckets[key, default: []].append(i)
        }
    }

    /// Barycentric coordinates of the closest point, including edges and
    /// corners outside the perpendicular projection of the triangle.
    private static func closest(_ p: Vector, _ a: Vector, _ b: Vector, _ c: Vector) -> Vector
    {
        let ab = b - a, ac = c - a
        let d1 = simd_dot(ab, p - a), d2 = simd_dot(ac, p - a)
        if d1 <= 0, d2 <= 0 { return Vector(1, 0, 0) }
        let d3 = simd_dot(ab, p - b), d4 = simd_dot(ac, p - b)
        if d3 >= 0, d4 <= d3 { return Vector(0, 1, 0) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0
        {
            let t = d1 / (d1 - d3)
            return Vector(1 - t, t, 0)
        }
        let d5 = simd_dot(ab, p - c), d6 = simd_dot(ac, p - c)
        if d6 >= 0, d5 <= d6 { return Vector(0, 0, 1) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0
        {
            let t = d2 / (d2 - d6)
            return Vector(1 - t, 0, t)
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 >= d3, d5 >= d6
        {
            let t = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            return Vector(0, 1 - t, t)
        }
        return Vector(va, vb, vc) / (va + vb + vc)
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    {
        guard material.alphaMode != .blend else { throw EarthUSDZExportError.unsupportedAppearance("Sampled contours require opaque or masked source surfaces.") }
        let texture = material.baseColorTexture
        let pixels = try texture?.decodedRGBA8() ?? Data()
        try pixels.withUnsafeBytes
        { bytes in
            let rgba = bytes.bindMemory(to: UInt8.self)
            let indices = mesh.triangleIndices
            for i in stride(from: 0, to: indices.count, by: 3)
            {
                if i.isMultiple(of: 3072) { try Task.checkCancellation() }
                let u = mesh.vertices[Int(indices[i])], v = mesh.vertices[Int(indices[i + 1])], w = mesh.vertices[Int(indices[i + 2])]
                let a = u.position * scale, b = v.position * scale, c = w.position * scale
                let low = simd_min(a, simd_min(b, c)) - 1, high = simd_max(a, simd_max(b, c)) + 1
                guard simd_reduce_max(simd_max(abs(low), abs(high))) < 1e9 else { throw EarthUSDZExportError.sourceChanged }
                let first = Int32(ceil(low.y / interval)), last = Int32(floor(high.y / interval))
                if first > last || simd_length_squared(simd_cross(b - a, c - a)) == 0 { continue }

                func visit(_ ids: [Int]) throws
                {
                    for id in ids
                    {
                        let p = points[id]
                        let weights = Self.closest(p, a, b, c)
                        let d = simd_distance_squared(p, a * weights.x + b * weights.y + c * weights.z)
                        guard d <= 1, d < distance[id],
                              let rgb = try EarthBuildingBake.surfaceColor(u, v, w, weights: weights, material: material, texture: texture, pixels: rgba) else { continue }
                        colors[id] = Pixel(EarthBuildingBake.encode(rgb.x), EarthBuildingBake.encode(rgb.y), EarthBuildingBake.encode(rgb.z), 255)
                        distance[id] = d
                    }
                }

                let xs = Int32(floor(low.x)) ... Int32(floor(high.x))
                let zs = Int32(floor(low.z)) ... Int32(floor(high.z))
                // A very large triangle can span mostly empty buckets.
                if Double(xs.count) * Double(zs.count) * Double(last - first + 1) > Double(max(64, buckets.count))
                {
                    for (key, ids) in buckets where key.y >= first && key.y <= last && xs.contains(key.x) && zs.contains(key.z)
                    {
                        try Task.checkCancellation()
                        try visit(ids)
                    }
                    continue
                }
                for y in first ... last
                {
                    for z in zs
                    {
                        for x in xs
                        {
                            if let ids = buckets[Key(x, y, z)] { try visit(ids) }
                        }
                    }
                }
            }
        }
    }

    /// Propagate by distance along the contour graph. Never cross the gap
    /// between separate lines, even if they coincide after flattening.
    func finish() throws
    {
        buckets.removeAll()
        guard extend, distance.contains(.infinity) else { return }
        var neighbors = Array(repeating: [Int](), count: points.count)
        var queue = [Int]()
        for (i, pair) in segments.enumerated()
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            if distance[pair.x].isFinite, distance[pair.y].isFinite { continue }
            neighbors[pair.x].append(pair.y)
            neighbors[pair.y].append(pair.x)
        }
        for i in points.indices where distance[i].isFinite && !neighbors[i].isEmpty
        {
            distance[i] = 0
            queue.append(i)
        }
        var cursor = 0
        while cursor < queue.count
        {
            if cursor.isMultiple(of: 4096) { try Task.checkCancellation() }
            let i = queue[cursor]
            cursor += 1
            for j in neighbors[i]
            {
                let d = distance[i] + simd_distance(points[i], points[j])
                if d >= distance[j] { continue }
                distance[j] = d
                colors[j] = colors[i]
                queue.append(j)
            }
        }
    }

    func material(layer: Int) throws -> EarthMaterial
    {
        let batch = EarthHeightfieldContours.batch
        let width = EarthHeightfieldContours.width, height = EarthHeightfieldContours.rows
        var pixels = Array(repeating: Pixel(repeating: 255), count: batch * 2)
        for (i, pair) in segments.dropFirst(layer * batch).prefix(batch).enumerated()
        {
            pixels[i * 2] = colors[pair.x]
            pixels[i * 2 + 1] = colors[pair.y]
        }
        let png = try EarthTextureRaster.png(pixels: pixels.withUnsafeBytes { Data($0) }, outputWidth: width, outputHeight: height)
        let texture = EarthTexture(encodedImage: png, mimeType: "image/png", width: width, height: height, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
        return EarthMaterial(name: "Sampled Surface Colors", baseColor: SIMD4(repeating: 1), baseColorTexture: texture, metallic: 0, roughness: 0.85, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    }
}
