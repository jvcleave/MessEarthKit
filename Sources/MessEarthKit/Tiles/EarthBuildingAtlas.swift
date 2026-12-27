import Foundation
import simd

/// Local Y is up. Pixel coordinates and EarthVertex UVs start at the top left.
/// The USD geometry writer performs the one conversion to bottom-left st.
struct EarthBuildingAtlas
{
    struct Face
    {
        let center: SIMD3<Float>
        let normal: SIMD3<Float>
        let right: SIMD3<Float>
        let down: SIMD3<Float>
        let meters: SIMD2<Float>
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let reach: Float

        func project(_ position: SIMD3<Float>) -> SIMD3<Float>
        {
            let p = position - center
            return SIMD3(
                (simd_dot(p, right) / meters.x + 0.5) * Float(width),
                (simd_dot(p, down) / meters.y + 0.5) * Float(height),
                simd_dot(p, normal)
            )
        }
    }

    static let gutter = 2
    let width: Int
    let height: Int
    let faces: [Face]
    let minimum: SIMD3<Float>
    let maximum: SIMD3<Float>

    private let outline: EarthFootprint?

    enum Overhead
    {
        case street, heightfield
    }

    private(set) var overhead: Overhead?

    /// A single overhead image has no neighboring atlas islands or padding.
    init(ground face: Face)
    {
        self.init(overhead: face, surface: .street)
    }

    init(overhead face: Face, surface: Overhead)
    {
        overhead = surface
        outline = nil
        width = face.width
        height = face.height
        faces = [face]
        let radius = (abs(face.right) * face.meters.x + abs(face.down) * face.meters.y) * 0.5
        let rise = surface == .street ? Self.groundRise : Float.greatestFiniteMagnitude
        minimum = face.center - radius - face.normal * face.reach
        maximum = face.center + radius + face.normal * rise
    }

    /// Stay below the 13 m building cutoff when projecting onto a flat street.
    private static let groundRise: Float = 12
    var outwardReach: Float
    {
        switch overhead
        {
            case .street: Self.groundRise
            case .heightfield: .greatestFiniteMagnitude
            case nil: 2
        }
    }

    var minimumFacing: Float
    {
        switch overhead
        {
            case .street: 0.7
            case .heightfield: 0
            case nil: 0.3
        }
    }

    // Pack wall strips into rows, reserving the last row for both caps.
    // Shrink the common texel density for long or intricate perimeters.
    init(_ footprint: EarthFootprint)
    {
        outline = footprint
        let up = SIMD3<Float>(0, 1, 0)
        let low = footprint.points.reduce(SIMD2<Float>(repeating: .infinity), simd_min)
        let high = footprint.points.reduce(SIMD2<Float>(repeating: -.infinity), simd_max)
        let size = high - low
        let rise = footprint.roof - footprint.ground
        minimum = SIMD3(low.x, footprint.ground, low.y) - SIMD3(repeating: 2)
        maximum = SIMD3(high.x, footprint.roof, high.y) + SIMD3(repeating: 2)
        let pad = Self.gutter
        var scale: Float = 2
        var packed: [Face] = []
        var w = 0, h = 0
        repeat
        {
            packed.removeAll(keepingCapacity: true)
            func pixels(_ value: Float) -> Int { max(4, Int((value * scale).rounded())) }
            let wallHeight = pixels(rise)
            var x = pad, y = pad
            w = 0
            for i in footprint.points.indices
            {
                let a = footprint.position(i, at: footprint.ground)
                let b = footprint.position(footprint.next[i], at: footprint.ground)
                let length = simd_distance(a, b), right = (a - b) / length
                let wallWidth = pixels(length)
                if x > pad, x + wallWidth + pad > 512 { x = pad; y += wallHeight + 2 * pad }
                packed.append(Face(center: (a + b) / 2 + up * (rise / 2), normal: simd_cross(right, up), right: right, down: -up, meters: SIMD2(length, rise), x: x, y: y, width: wallWidth, height: wallHeight, reach: 4))
                x += wallWidth + 2 * pad
                w = max(w, x - pad)
            }
            y += wallHeight + 2 * pad
            let mid = (low + high) / 2
            let capWidth = pixels(size.x), capHeight = pixels(size.y)
            for top in [false, true]
            {
                packed.append(
                    Face(center: SIMD3(mid.x, top ? footprint.roof : footprint.ground, mid.y), normal: top ? up : -up, right: SIMD3(1, 0, 0), down: SIMD3(0, 0, top ? 1 : -1), meters: size, x: top ? pad : capWidth + 3 * pad, y: y, width: capWidth, height: capHeight, reach: min(24, rise * 0.325))
                )
            }
            w = max(w, 2 * capWidth + 4 * pad)
            h = y + capHeight + pad
            scale *= 0.8
        }
        while max(w, h) > 512 && (packed.contains { $0.width > 4 || $0.height > 4 })
        width = w
        height = h
        faces = packed
    }

    // Exclude courtyards and outside corners from roof observations and
    // coverage statistics. The rectangular island can extend past the cap.
    func roofMask() throws -> [Bool]?
    {
        guard let outline, let roof = faces.last else { return nil }
        let points = outline.points.map { roof.project(SIMD3($0.x, outline.roof, $0.y)) }
        var mask = Array(repeating: false, count: roof.width * roof.height)
        for row in 0 ..< roof.height
        {
            try Task.checkCancellation()
            let y = Float(row) + 0.5
            var cuts: [Float] = []
            for i in points.indices
            {
                let a = points[i], b = points[outline.next[i]]
                if (a.y > y) != (b.y > y) { cuts.append(a.x + (b.x - a.x) * ((y - a.y) / (b.y - a.y))) }
            }
            cuts.sort()
            var cursor = 0
            for x in 0 ..< roof.width
            {
                while cursor < cuts.count, cuts[cursor] <= Float(x) + 0.5 { cursor += 1 }
                mask[row * roof.width + x] = !cursor.isMultiple(of: 2)
            }
        }
        return mask
    }

    init(_ box: EarthBuildingBoxes.Box)
    {
        let up = SIMD3<Float>(0, 1, 0)
        outline = nil
        let z = simd_cross(box.axis, up)
        let axes = [box.axis, up, z]
        let size = box.halfSize * 2
        // Four upright walls in the first row. Roof and underside below.
        // Preserve physical proportions up to rounding and minimum face size.
        let scale = min(2, 480 / max(2 * (size.x + size.z), size.y + size.z))
        let pixels = (0 ..< 3).map { max(4, Int((size[$0] * scale).rounded())) }
        let pad = Self.gutter
        width = 2 * (pixels[0] + pixels[2]) + 8 * pad
        height = pixels[1] + pixels[2] + 4 * pad
        var wallX = pad
        var faces: [Face] = []
        for i in 0 ..< 3
        {
            for sign: Float in [-1, 1]
            {
                let normal = axes[i] * sign
                let horizontal = i == 1
                let right = horizontal ? box.axis : simd_cross(up, normal)
                let down = simd_cross(right, normal)
                let u = i == 0 ? 2 : 0
                let v = horizontal ? 2 : 1
                let originX = horizontal ? pad + (sign < 0 ? pixels[0] + 2 * pad : 0) : wallX
                faces.append(Face(
                    center: box.center + normal * box.halfSize[i],
                    normal: normal,
                    right: right,
                    down: down,
                    meters: SIMD2(size[u], size[v]),
                    x: originX,
                    y: horizontal ? pixels[1] + 3 * pad : pad,
                    width: pixels[u],
                    height: pixels[v],
                    reach: min(horizontal ? 24 : 16, max(2, box.halfSize[i] * 0.65))
                ))
                if !horizontal { wallX += pixels[u] + 2 * pad }
            }
        }
        self.faces = faces
        let extent = abs(box.axis) * box.halfSize.x + up * box.halfSize.y + abs(z) * box.halfSize.z
        let margin = SIMD3<Float>(repeating: 2)
        minimum = box.center - extent - margin
        maximum = box.center + extent + margin
    }

    func uv(face index: Int, position: SIMD3<Float>) -> SIMD2<Float>
    {
        let face = faces[index]
        let p = face.project(position)
        return SIMD2((Float(face.x) + p.x) / Float(width), (Float(face.y) + p.y) / Float(height))
    }
}
