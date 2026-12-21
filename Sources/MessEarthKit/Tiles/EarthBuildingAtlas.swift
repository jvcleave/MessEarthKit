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

    init(_ box: EarthBuildingBoxes.Box)
    {
        let up = SIMD3<Float>(0, 1, 0)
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
