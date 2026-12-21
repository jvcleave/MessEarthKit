import Foundation
import simd

/// Rings are oriented with the occupied side to the right in the X/Z
/// plan view. The same cap indices serve both planes with opposite winding.
struct EarthFootprint: Sendable
{
    let points: [SIMD2<Float>]
    let next: [Int]
    let cap: [Int]
    let ground: Float
    let roof: Float
    var vertexCount: Int { points.count * 6 }
    var triangleCount: Int { points.count * 2 + cap.count / 3 * 2 }

    init(contour: EarthFootprintContour, origin: SIMD2<Double>, east: SIMD2<Double>, south: SIMD2<Double>, ground: Float, roof: Float) throws
    {
        let fit = try contour.triangulate()
        var points: [SIMD2<Float>] = [], next: [Int] = []
        for ring in fit.rings
        {
            let base = points.count
            for p in ring
            {
                let d = p - origin
                points.append(SIMD2<Float>(east * d.x + south * d.y))
                next.append(points.count)
            }
            next[points.count - 1] = base
        }
        for i in stride(from: 0, to: fit.cap.count, by: 3)
        {
            let a = points[fit.cap[i]]
            let b = points[fit.cap[i + 1]] - a, c = points[fit.cap[i + 2]] - a
            guard b.x * c.y > b.y * c.x else { throw EarthUSDZExportError.requirements(["The inferred footprint has a degenerate roof triangle."]) }
        }
        self.points = points
        self.next = next
        cap = fit.cap
        self.ground = ground
        self.roof = roof
    }

    func position(_ i: Int, at height: Float) -> SIMD3<Float>
    { SIMD3(points[i].x, height, points[i].y) }

    func mesh(id: Int, atlas: EarthBuildingAtlas?) -> EarthMesh
    {
        let up = SIMD3<Float>(0, 1, 0)
        var vertices: [EarthVertex] = []
        var indices: [UInt32] = []
        func append(_ p: SIMD3<Float>, _ normal: SIMD3<Float>, face: Int)
        {
            vertices.append(EarthVertex(position: p, normal: normal, textureCoordinate: atlas?.uv(face: face, position: p) ?? .zero, color: SIMD4(repeating: 1)))
        }
        for i in points.indices
        {
            let a = position(i, at: ground), b = position(next[i], at: ground)
            let normal = simd_normalize(simd_cross(up, b - a))
            let start = UInt32(vertices.count)
            append(a, normal, face: i)
            append(position(i, at: roof), normal, face: i)
            append(position(next[i], at: roof), normal, face: i)
            append(b, normal, face: i)
            indices += [start, start + 1, start + 2, start, start + 2, start + 3]
        }
        for top in [false, true]
        {
            let start = UInt32(vertices.count)
            for i in points.indices { append(position(i, at: top ? roof : ground), top ? up : -up, face: points.count + (top ? 1 : 0)) }
            for j in cap.indices { indices.append(start + UInt32(cap[top ? cap.count - 1 - j : j])) }
        }
        return EarthMesh(id: id, name: "Building Footprint \(id + 1)", vertices: vertices, triangleIndices: indices, materialIndex: 0)
    }
}
