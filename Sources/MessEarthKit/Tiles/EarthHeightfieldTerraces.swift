import Foundation
import simd

/// Slice the original triangles into level polygons and join adjacent bands
/// with vertical faces. Keep only the source triangles between output layers.
struct EarthHeightfieldTerraces: Sendable
{
    private struct Sample: Sendable
    {
        let point: SIMD2<Float>
        let uv: SIMD2<Float>
        // The half-step shift puts the nearest tread in [band, band + 1).
        let level: Double

        /// Always evaluate original edges in ascending order. Adjacent triangles
        /// must produce identical endpoints, even across output layer boundaries.
        func crossing(to high: Sample, at cut: Double) -> Sample
        {
            let t = (cut - level) / (high.level - level)
            func interpolate(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> SIMD2<Float>
            {
                SIMD2<Float>(SIMD2<Double>(a) + (SIMD2<Double>(b) - SIMD2<Double>(a)) * t)
            }
            return Sample(point: interpolate(point, high.point), uv: interpolate(uv, high.uv), level: cut)
        }
    }

    static let maximumLayerVertices = 1048576
    private let samples: [Sample]
    private let indices: [UInt32]
    private let minimum: Double
    private let rise: Double
    private let highestBand: Double
    private let projected: Bool
    private var layers: [Range<Int>] = []
    private var upperEdges = Set<SIMD2<UInt32>>()
    var layerCount: Int { layers.count }

    init(positions: [SIMD3<Float>], indices: [UInt32], coordinates: [SIMD2<Float>], minimum: Float, maximum: Float, step: Int, heightPercent: Int) throws
    {
        self.indices = indices
        self.minimum = Double(minimum)
        rise = Double(step) * Double(heightPercent) / 100
        highestBand = max(1, ((Double(maximum) - Double(minimum)) / Double(step)).rounded())
        projected = !coordinates.isEmpty
        let tooMany = EarthUSDZExportError.requirements(["Choose a larger step height for this elevation range."])
        var nodes = [Sample]()
        nodes.reserveCapacity(positions.count)
        for (i, p) in positions.enumerated()
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let level = (Double(p.y) - Double(minimum)) / Double(step) + 0.5
            guard level.isFinite, level >= 0, level < Double(Int32.max) else { throw tooMany }
            nodes.append(Sample(point: SIMD2(p.x, p.z), uv: projected ? coordinates[i] : .zero, level: level))
        }
        samples = nodes
        var start = 0, bound = 0
        for i in stride(from: 0, to: indices.count, by: 3)
        {
            if i.isMultiple(of: 3072) { try Task.checkCancellation() }
            let ids = SIMD3(indices[i], indices[i + 1], indices[i + 2])
            let h = SIMD3(nodes[Int(ids.x)].level, nodes[Int(ids.y)].level, nodes[Int(ids.z)].level)
            // A cut adds at most four polygon corners and a four-vertex wall.
            let vertices = 3 + 8 * Int(floor(h.max()) - floor(h.min()))
            guard vertices <= Self.maximumLayerVertices else { throw tooMany }
            if bound + vertices > Self.maximumLayerVertices
            {
                layers.append(start ..< i)
                start = i
                bound = 0
            }
            bound += vertices
            // A cut can run exactly along a source edge. Only add its wall if
            // the neighboring face is in the upper band, never at a gap or ridge.
            for j in 0 ..< 3 where h[j] == h[j].rounded()
            {
                let next = (j + 1) % 3
                if h[next] == h[j], h[(j + 2) % 3] >= h[j]
                {
                    upperEdges.insert(SIMD2(ids[next], ids[j]))
                }
            }
        }
        if start < indices.count { layers.append(start ..< indices.count) }
    }

    static func name(layer: Int) -> String { "Terraced Heightfield \(layer + 1)" }

    func mesh(layer: Int) throws -> EarthMesh
    {
        var vertices = [EarthVertex](), triangles = [UInt32]()
        var polygon = [Sample]()
        polygon.reserveCapacity(5)
        let up = SIMD3<Float>(0, 1, 0)
        func vertex(_ sample: Sample, _ band: Int, _ normal: SIMD3<Float>) throws
        {
            let y = Float(minimum + Double(band) * rise)
            guard y.isFinite else { throw EarthUSDZExportError.sourceChanged }
            let uv = projected ? sample.uv : EarthHeightfieldSurface.rampUV(Float(Double(band) / highestBand))
            vertices.append(EarthVertex(position: SIMD3(sample.point.x, y, sample.point.y), normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
        }
        func wall(_ a: Sample, _ b: Sample, _ band: Int) throws
        {
            let d = b.point - a.point
            guard rise > 0, simd_length_squared(d) > 0 else { return }
            let normal = simd_normalize(SIMD3(d.y, 0, -d.x))
            let base = UInt32(vertices.count)
            try vertex(a, band, normal)
            try vertex(a, band + 1, normal)
            try vertex(b, band + 1, normal)
            try vertex(b, band, normal)
            triangles.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }
        func tread(_ band: Int) throws
        {
            let base = UInt32(vertices.count)
            for sample in polygon { try vertex(sample, band, up) }
            for i in 2 ..< polygon.count
            {
                // A crossing within a Float ulp of a grid corner can collapse
                // to the corner. Never emit a reversed or zero-area sliver.
                let a = polygon[i - 1].point - polygon[0].point
                let b = polygon[i].point - polygon[0].point
                if a.y * b.x > a.x * b.y
                {
                    triangles.append(contentsOf: [base, base + UInt32(i - 1), base + UInt32(i)])
                }
            }
        }
        let range = layers[layer]
        for i in stride(from: range.lowerBound, to: range.upperBound, by: 3)
        {
            if i.isMultiple(of: 3072) { try Task.checkCancellation() }
            let ids = SIMD3(indices[i], indices[i + 1], indices[i + 2])
            let a = samples[Int(ids.x)], b = samples[Int(ids.y)], c = samples[Int(ids.z)]
            let first = Int(min(a.level, b.level, c.level))
            let highest = max(a.level, b.level, c.level)
            // A peak exactly on a cut contributes no area in the next band.
            let last = max(first, Int(ceil(highest)) - 1)
            for band in first ... last
            {
                if band.isMultiple(of: 1024) { try Task.checkCancellation() }
                let lower = Double(band), upper = lower + 1
                polygon.removeAll(keepingCapacity: true)
                for j in 0 ..< 3
                {
                    let u = ids[j], v = ids[(j + 1) % 3]
                    let p = samples[Int(u)], q = samples[Int(v)]
                    if lower <= p.level, p.level <= upper { polygon.append(p) }
                    if p.level < q.level
                    {
                        if p.level < lower, lower < q.level { polygon.append(p.crossing(to: q, at: lower)) }
                        if p.level < upper, upper < q.level { polygon.append(p.crossing(to: q, at: upper)) }
                    }
                    else if p.level > q.level
                    {
                        if q.level < upper, upper < p.level { polygon.append(q.crossing(to: p, at: upper)) }
                        if q.level < lower, lower < p.level { polygon.append(q.crossing(to: p, at: lower)) }
                    }
                    else if p.level == upper, upperEdges.contains(SIMD2(u, v))
                    {
                        try wall(p, q, band)
                    }
                }
                try tread(band)
                if highest > upper
                {
                    for j in polygon.indices where polygon[j].level == upper
                    {
                        let next = polygon[(j + 1) % polygon.count]
                        if next.level == upper { try wall(polygon[j], next, band) }
                    }
                }
            }
        }
        return EarthMesh(id: layer, name: Self.name(layer: layer), vertices: vertices, triangleIndices: triangles, materialIndex: 0)
    }
}
