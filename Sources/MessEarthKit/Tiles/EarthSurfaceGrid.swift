import Foundation
import simd

/// Worker-local sparse grid shared by all prepared parts. Split triangles on
/// cell boundaries so even vertical walls and sub-cell details contribute.
final class EarthSurfaceGrid
{
    typealias Key = SIMD3<Int32>
    private struct Point
    {
        var p: SIMD3<Double>
        let weights: SIMD3<Double>
    }

    let axes: simd_double3x3
    let extent: SIMD3<Double>
    let size: Double
    private let name: String
    private var splits = 0

    init(request: EarthDownloadRequest, size: Int, wholeCells: Bool)
    {
        self.size = Double(size)
        name = wholeCells ? "Voxel Grid" : "Point Cloud"
        let angle = request.rotationDegrees * .pi / 180
        axes = simd_double3x3(SIMD3(cos(angle), 0, sin(angle)), SIMD3(0, 1, 0), SIMD3(-sin(angle), 0, cos(angle)))
        let bounds = SIMD3(request.widthMeters, 0, request.depthMeters) / Double(size)
        extent = wholeCells ? bounds.rounded(.down) : bounds
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial, sampled: Bool, receive: (Key, SIMD3<Double>, SIMD3<Double>, Double) throws -> Void) throws
    {
        guard material.alphaMode != .blend
        else
        { throw EarthUSDZExportError.unsupportedAppearance("\(name) requires opaque or masked source surfaces.") }
        let texture = sampled || material.alphaMode == .mask ? material.baseColorTexture : nil
        let pixels = try texture?.decodedRGBA8() ?? Data()
        let positions = try mesh.vertices.map
        { vertex in
            var p = axes.transpose * SIMD3<Double>(vertex.position) / size + extent / 2
            for i in 0 ..< 3
            {
                guard abs(p[i]) < Double(Int32.max - 2) else { throw EarthUSDZExportError.sourceChanged }
                if abs(p[i] - p[i].rounded()) < 0.000001 { p[i] = p[i].rounded() }
            }
            return p
        }
        try pixels.withUnsafeBytes
        { bytes in
            let rgba = bytes.bindMemory(to: UInt8.self)
            let indices = mesh.triangleIndices
            for i in stride(from: 0, to: indices.count, by: 3)
            {
                if i.isMultiple(of: 3072) { try Task.checkCancellation() }
                let ia = Int(indices[i]), ib = Int(indices[i + 1]), ic = Int(indices[i + 2])
                let a = positions[ia], b = positions[ib], c = positions[ic]
                let low = simd_min(a, simd_min(b, c)), high = simd_max(a, simd_max(b, c))
                if high.x < 0 || high.z < 0 || low.x >= extent.x || low.z >= extent.z { continue }
                let triangle = [Point(p: a, weights: SIMD3(1, 0, 0)), Point(p: b, weights: SIMD3(0, 1, 0)), Point(p: c, weights: SIMD3(0, 0, 1))]
                try split(triangle, receive: receive)
                { weights in
                    if !sampled && material.alphaMode == .opaque { return SIMD3(repeating: 1) }
                    let u = mesh.vertices[ia], v = mesh.vertices[ib], w = mesh.vertices[ic]
                    let t = SIMD3<Float>(weights)
                    let tint = u.color * t.x + v.color * t.y + w.color * t.z
                    var color = material.baseColor * tint
                    if let texture
                    {
                        let uv = u.textureCoordinate * t.x + v.textureCoordinate * t.y + w.textureCoordinate * t.z
                        guard uv.x.isFinite, uv.y.isFinite else { throw EarthUSDZExportError.sourceChanged }
                        color *= EarthBuildingBake.sample(texture, uv: uv, pixels: rgba)
                    }
                    if material.alphaMode == .mask && color.w < material.alphaCutoff { return nil }
                    guard color.x.isFinite, color.y.isFinite, color.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
                    return SIMD3<Double>(SIMD3(color.x, color.y, color.z))
                }
            }
        }
    }

    private func split(_ polygon: [Point], receive: (Key, SIMD3<Double>, SIMD3<Double>, Double) throws -> Void, sample: (SIMD3<Double>) throws -> SIMD3<Double>?) throws
    {
        guard polygon.count >= 3 else { return }
        splits += 1
        if splits.isMultiple(of: 4096) { try Task.checkCancellation() }
        var low = polygon[0].p, high = low
        for point in polygon.dropFirst()
        {
            low = simd_min(low, point.p)
            high = simd_max(high, point.p)
        }
        guard high.x >= 0, high.z >= 0, low.x < extent.x, low.z < extent.z else { return }
        for axis in 0 ..< 3
        {
            let first = floor(low[axis]), end = ceil(high[axis])
            // Only point clouds include the fractional cell at the far boundary.
            let plane: Double
            if end - first > 1 { plane = floor((first + end) / 2) }
            else if axis != 1, high[axis] > extent[axis] { plane = extent[axis] }
            else { continue }
            var left: [Point] = [], right: [Point] = []
            var prev = polygon[polygon.count - 1]
            for next in polygon
            {
                let a = prev.p[axis] - plane, b = next.p[axis] - plane
                if a * b < 0
                {
                    let fraction = a / (a - b)
                    var point = Point(p: prev.p + fraction * (next.p - prev.p), weights: prev.weights + fraction * (next.weights - prev.weights))
                    point.p[axis] = plane
                    left.append(point)
                    right.append(point)
                }
                if b <= 0 { left.append(next) }
                if b >= 0 { right.append(next) }
                prev = next
            }
            try split(left, receive: receive, sample: sample)
            try split(right, receive: receive, sample: sample)
            return
        }
        let key = Key(Int32(floor(low.x)), Int32(floor(low.y)), Int32(floor(low.z)))
        guard key.x >= 0, key.z >= 0 else { return }
        // Integrate linear-light colors with area weights. Centroids retain
        // the original triangle's barycentric coordinates after clipping.
        let a = polygon[0]
        for i in 2 ..< polygon.count
        {
            let b = polygon[i - 1], c = polygon[i]
            let area = simd_length(simd_cross(b.p - a.p, c.p - a.p))
            guard area > 0, let rgb = try sample((a.weights + b.weights + c.weights) / 3) else { continue }
            try receive(key, (a.p + b.p + c.p) / 3, rgb, area)
        }
    }
}
