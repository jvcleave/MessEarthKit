import Foundation
import simd

/// Slice the same triangles used by the filled heightfield. Keep the paths in
/// source coordinates until all joins have been found, including at 0% relief.
struct EarthHeightfieldContours: Sendable
{
    static let rows = 128
    static let batch = rows * rows
    static let width = rows * 2

    private struct Joint: Sendable
    {
        var center: SIMD3<Float>
        var offset = SIMD2<Float>.zero
        var degree = 0

        mutating func connect(_ delta: SIMD2<Float>, radius: Float)
        {
            degree += 1
            if degree == 1 { offset = delta; return }
            guard degree == 2 else { offset = .zero; return }

            // Both segments share one cross section. Shorten the miter at
            // tight turns so it cannot fold back over the neighboring join.
            let a = simd_normalize(offset), b = simd_normalize(delta)
            let length = min(simd_length(offset), simd_length(delta))
            offset = .zero
            let tangent = a - b
            guard simd_length_squared(tangent) > 1e-6 else { return }
            let along = simd_normalize(tangent)
            let normal = SIMD2(-along.y, along.x)
            let width = radius / max(0.5, simd_dot(along, a))
            let shift = max(abs(simd_dot(a, normal)), abs(simd_dot(b, normal)))
            offset = normal * (shift > 0 ? min(width, 0.4 * length / shift) : width)
        }
    }

    private var joints = [Joint]()
    private var segments = [SIMD2<Int>]()
    private var samplePositions: [SIMD3<Float>]?
    private var caps = 0
    private let radius: Float
    var count: Int { segments.count }

    init(positions: [SIMD3<Float>], indices: [UInt32], minimum: Float, heightPercent: Int, style: EarthHeightfieldSettings.Contours) throws
    {
        radius = Float(style.line.widthCentimeters) / 200
        let interval = Double(style.intervalMeters)
        var lookup = [SIMD3<Float>: Int]()
        var ridges = Set<SIMD2<UInt32>>()
        func index(_ p: SIMD3<Float>) -> Int
        {
            if let i = lookup[p] { return i }
            let i = joints.count
            lookup[p] = i
            joints.append(Joint(center: p))
            return i
        }
        // Always interpolate low to high in double precision. Adjacent
        // triangles then agree exactly, even on a rotated diagonal.
        func crossing(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ level: Double) -> SIMD3<Float>
        {
            if level == Double(b.y) { return b }
            let t = (level - Double(a.y)) / (Double(b.y) - Double(a.y))
            let x = Double(a.x) + (Double(b.x) - Double(a.x)) * t
            let z = Double(a.z) + (Double(b.z) - Double(a.z)) * t
            return SIMD3(Float(x), Float(level), Float(z))
        }

        for i in stride(from: 0, to: indices.count, by: 3)
        {
            if i.isMultiple(of: 3072) { try Task.checkCancellation() }
            var u = indices[i], v = indices[i + 1], w = indices[i + 2]
            if positions[Int(u)].y > positions[Int(v)].y { swap(&u, &v) }
            if positions[Int(v)].y > positions[Int(w)].y { swap(&v, &w) }
            if positions[Int(u)].y > positions[Int(v)].y { swap(&u, &v) }
            let a = positions[Int(u)], b = positions[Int(v)], c = positions[Int(w)]
            // (minimum, maximum] gives a level edge to the lower triangle.
            // Ignore horizontal triangles and point contacts at isolated peaks.
            let first = floor(Double(a.y) / interval) + 1
            let last = floor(Double(c.y) / interval)
            guard first <= last else { continue }
            guard let start = Int(exactly: first), let end = Int(exactly: last),
                  last - first < Double(Self.batch * (Int(UInt16.max) / 2))
            else { throw EarthUSDZExportError.requirements(["Choose a larger contour interval for this elevation range."]) }
            for step in start ... end
            {
                if step.isMultiple(of: 1024) { try Task.checkCancellation() }
                let level = Double(step) * interval
                if level == Double(c.y)
                {
                    guard b.y == c.y, ridges.insert(SIMD2(min(v, w), max(v, w))).inserted else { continue }
                }
                let p = crossing(a, c, level)
                let q = level <= Double(b.y) ? crossing(a, b, level) : crossing(b, c, level)
                let delta = SIMD2(q.x - p.x, q.z - p.z)
                guard simd_length_squared(delta) > 0 else { continue }
                let from = index(p), to = index(q)
                joints[from].connect(delta, radius: radius)
                joints[to].connect(-delta, radius: radius)
                segments.append(SIMD2(from, to))
            }
        }
        guard !segments.isEmpty
        else
        {
            throw EarthUSDZExportError.requirements(["No contour lines cross the sampled surface. Try a smaller interval, finer grid or an area with more relief."])
        }
        if style.surfaceColors != nil { samplePositions = joints.map(\.center) }
        for i in joints.indices
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            var point = joints[i]
            if heightPercent != 100 { point.center.y = minimum + (point.center.y - minimum) * (Float(heightPercent) / 100) }
            guard point.center.y.isFinite else { throw EarthUSDZExportError.sourceChanged }
            // At a boundary or a branched contour, terminate each run with a cap.
            let xz = SIMD2(point.center.x, point.center.z)
            if point.degree != 2 || xz + point.offset == xz - point.offset
            {
                point.offset = .zero
                caps += point.degree
            }
            joints[i] = point
        }
    }

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        let faces = count * 4 + caps
        let layers = samplePositions == nil ? 0 : 1 + (count - 1) / Self.batch
        return try EarthCaptureGeometryEstimate(vertices: faces * 4, indices: faces * 6, textureBytes: layers * Self.batch * 8, textureDimension: layers == 0 ? 0 : Self.width)
    }

    func sampler(spacing: Int, style: EarthHeightfieldSettings.Contours) throws -> EarthContourColors?
    {
        guard let samplePositions, let colors = style.surfaceColors else { return nil }
        return try EarthContourColors(positions: samplePositions, segments: segments, spacing: spacing, interval: style.intervalMeters, extend: colors.extendNearest, fallback: style.line.sRGB)
    }

    static func name(layer: Int) -> String { "Contour Lines \(layer + 1)" }

    func mesh(layer: Int = 0) throws -> EarthMesh
    {
        let start = layer * Self.batch, end = min(count, start + Self.batch)
        var vertices = [EarthVertex](), indices = [UInt32]()
        vertices.reserveCapacity((end - start) * 16)
        indices.reserveCapacity((end - start) * 24)
        let up = SIMD3<Float>(0, radius, 0)

        // Each beam spans exactly two texel centers. Duplicate each joint
        // color into both adjacent strips, even across a layer boundary.
        var startUV = SIMD2<Float>.zero, endUV = SIMD2<Float>.zero
        func face(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, normal: SIMD3<Float>, ends: SIMD4<Float>)
        {
            let base = UInt32(vertices.count)
            for (i, p) in [a, b, c, d].enumerated()
            {
                vertices.append(EarthVertex(position: p, normal: normal, textureCoordinate: ends[i] == 0 ? startUV : endUV, color: SIMD4(repeating: 1)))
            }
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }
        func side(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ from: Float, _ to: Float) throws
        {
            let normal = simd_normalize(simd_cross(up, b - a))
            guard normal.x.isFinite, normal.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
            face(a + up, b + up, b - up, a - up, normal: normal, ends: SIMD4(from, to, to, from))
        }
        func offset(_ joint: Joint, _ normal: SIMD2<Float>) -> SIMD3<Float>
        {
            let v = joint.offset == .zero ? normal * radius : joint.offset
            let oriented = simd_dot(v, normal) < 0 ? -v : v
            return SIMD3(oriented.x, 0, oriented.y)
        }

        for i in start ..< end
        {
            if i.isMultiple(of: 512) { try Task.checkCancellation() }
            if samplePositions != nil
            {
                let pixel = i - start
                let u = (Float((pixel % Self.rows) * 2) + 0.5) / Float(Self.width)
                let v = (Float(pixel / Self.rows) + 0.5) / Float(Self.rows)
                startUV = SIMD2(u, v)
                endUV = SIMD2(u + 1 / Float(Self.width), v)
            }
            let a = joints[segments[i].x], b = joints[segments[i].y]
            let normal = simd_normalize(SIMD2(a.center.z - b.center.z, b.center.x - a.center.x))
            let left = offset(a, normal), right = offset(b, normal)
            let p = a.center - left, q = a.center + left
            let r = b.center + right, s = b.center - right
            // A short segment between unequal miters can be concave. Use
            // the interior diagonal for both lids so neither folds over.
            if simd_cross(q - p, r - p).y > 0, simd_cross(r - p, s - p).y > 0
            {
                face(p + up, q + up, r + up, s + up, normal: SIMD3(0, 1, 0), ends: SIMD4(0, 0, 1, 1))
                face(p - up, s - up, r - up, q - up, normal: SIMD3(0, -1, 0), ends: SIMD4(0, 1, 1, 0))
            }
            else
            {
                face(q + up, r + up, s + up, p + up, normal: SIMD3(0, 1, 0), ends: SIMD4(0, 1, 1, 0))
                face(q - up, p - up, s - up, r - up, normal: SIMD3(0, -1, 0), ends: SIMD4(0, 0, 1, 1))
            }
            try side(p, s, 0, 1)
            try side(r, q, 1, 0)
            if a.offset == .zero { try side(q, p, 0, 0) }
            if b.offset == .zero { try side(s, r, 1, 1) }
        }
        return EarthMesh(id: 0, name: Self.name(layer: layer), vertices: vertices, triangleIndices: indices, materialIndex: 0)
    }
}
