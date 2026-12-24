import Foundation
import simd

/// Worker-local sparse grid shared by all prepared parts. Split triangles on
/// cell boundaries so even vertical walls and sub-cell details contribute.
final class EarthVoxelGrid
{
    typealias Key = SIMD3<Int32>
    private struct Point
    {
        var p: SIMD3<Double>
        let weights: SIMD3<Double>
    }

    private let settings: EarthVoxelGridSettings
    let axes: simd_double3x3
    let extent: SIMD3<Double>
    private(set) var accumulated: [Key: SIMD4<Double>] = [:]
    private var splits = 0
    // Account for the hash table, sorted output and growth during rehash.
    private let capacity = Int(ProcessInfo.processInfo.physicalMemory / 8 / 256)

    init(request: EarthDownloadRequest, settings: EarthVoxelGridSettings) throws
    {
        if case let .solid(rgb) = settings.appearance, rgb > 0xFFFFFF { throw EarthUSDZExportError.invalidOptions }
        self.settings = settings
        let angle = request.rotationDegrees * .pi / 180
        axes = simd_double3x3(SIMD3(cos(angle), 0, sin(angle)), SIMD3(0, 1, 0), SIMD3(-sin(angle), 0, cos(angle)))
        let size = Double(settings.size.rawValue)
        extent = SIMD3(floor(request.widthMeters / size), 0, floor(request.depthMeters / size))
        guard extent.x >= 1, extent.z >= 1
        else
        { throw EarthUSDZExportError.requirements(["Choose a voxel size that fits both sides of the selection."]) }
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    {
        guard material.alphaMode != .blend
        else
        { throw EarthUSDZExportError.unsupportedAppearance("Voxel Grid requires opaque or masked source surfaces.") }
        let sampled = settings.appearance == .sampledColors
        let texture = sampled || material.alphaMode == .mask ? material.baseColorTexture : nil
        let pixels = try texture?.decodedRGBA8() ?? Data()
        let size = Double(settings.size.rawValue)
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
                try split(triangle)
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

    private func split(_ polygon: [Point], sample: (SIMD3<Double>) throws -> SIMD3<Double>?) throws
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
            if end - first <= 1 { continue }
            let plane = floor((first + end) / 2)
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
            try split(left, sample: sample)
            try split(right, sample: sample)
            return
        }
        let key = Key(Int32(floor(low.x)), Int32(floor(low.y)), Int32(floor(low.z)))
        guard key.x >= 0, key.z >= 0 else { return }
        // Integrate linear-light colors with area weights. Centroids retain
        // the original triangle's barycentric coordinates after clipping.
        var sum = SIMD4<Double>.zero
        let a = polygon[0]
        for i in 2 ..< polygon.count
        {
            let b = polygon[i - 1], c = polygon[i]
            let area = simd_length(simd_cross(b.p - a.p, c.p - a.p))
            guard area > 0, let rgb = try sample((a.weights + b.weights + c.weights) / 3) else { continue }
            sum += SIMD4(rgb, 1) * area
        }
        if sum.w > 0 { accumulated[key, default: .zero] += sum }
        guard accumulated.count <= capacity
        else
        { throw EarthUSDZExportError.requirements(["Voxel Grid exceeds available working memory. Choose larger voxels or a smaller area."]) }
    }

    static let directions: [Key] = [Key(1, 0, 0), Key(-1, 0, 0), Key(0, 1, 0), Key(0, -1, 0), Key(0, 0, 1), Key(0, 0, -1)]

    func finish() throws -> EarthVoxelSurface
    {
        var cells: [EarthVoxelSurface.Cell] = []
        var faces = 0
        for (index, pair) in accumulated.enumerated()
        {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            var mask: UInt8 = 0
            for (side, offset) in Self.directions.enumerated() where accumulated[pair.key &+ offset] == nil { mask |= 1 << side }
            if mask == 0 { continue }
            faces += mask.nonzeroBitCount
            let color = SIMD4<Float>(pair.value / pair.value.w)
            let rgb = SIMD4<UInt8>(EarthBuildingBake.encode(color.x), EarthBuildingBake.encode(color.y), EarthBuildingBake.encode(color.z), 255)
            cells.append(.init(key: pair.key, mask: mask, color: rgb))
        }
        guard !cells.isEmpty else { throw EarthUSDZExportError.requirements(["No captured surfaces intersect this voxel grid."]) }
        cells.sort { ($0.key.z, $0.key.x, $0.key.y) < ($1.key.z, $1.key.x, $1.key.y) }
        return EarthVoxelSurface(cells: cells, faces: faces, axes: axes, extent: extent, settings: settings)
    }
}
