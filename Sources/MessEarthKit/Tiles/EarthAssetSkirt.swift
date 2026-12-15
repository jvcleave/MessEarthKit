import Foundation
import simd

/// Close the visible step between acquisitions without drawing the coarse
/// surface under the fine one. Duplicate only the exposed outward edges.
/// The skirt inherits the boundary texels and shares the existing material.
struct EarthAssetSkirt
{
    private struct Edge: Hashable
    {
        let start: SIMD3<Float>
        let end: SIMD3<Float>
    }

    let center: SIMD2<Float>
    let half: SIMD2<Float>
    let depth: Float

    func closeBoundary(_ mesh: EarthMesh) throws -> EarthMesh
    {
        let indices = mesh.triangleIndices
        guard indices.count.isMultiple(of: 3), depth.isFinite, depth > 0 else { throw EarthAssetExportError.invalidSpatialProfile }
        let band = min(half.x, half.y) * 0.01
        var candidates: [(first: UInt32, second: UInt32, edge: Edge)] = []
        var counts: [Edge: Int] = [:]
        for i in indices.indices
        {
            if i.isMultiple(of: 8192) { try Task.checkCancellation() }
            let a = indices[i]
            let b = indices[i % 3 == 2 ? i - 2 : i + 1]
            guard Int(a) < mesh.vertices.count, Int(b) < mesh.vertices.count else { throw EarthPreparationError.invalidCollection }
            let p = mesh.vertices[Int(a)].position
            let q = mesh.vertices[Int(b)].position
            let from = SIMD2(p.x, p.z) - center
            let to = SIMD2(q.x, q.z) - center
            for axis in 0 ..< 2
            {
                let direction: Float = from[axis] < 0 ? -1 : 1
                let rim = direction * half[axis]
                guard abs(from[axis] - rim) <= band, abs(to[axis] - rim) <= band,
                      abs(from[axis] - to[axis]) <= band * 0.1 else { continue }
                let tangent = to[1 - axis] - from[1 - axis]
                if tangent == 0 { continue }
                // Coincident positions across a UV split still share an edge.
                // Count both directions before selecting the outward winding.
                let outward = (axis == 0 ? -tangent : tangent) * direction > 0
                let key = outward ? Edge(start: p, end: q) : Edge(start: q, end: p)
                counts[key, default: 0] += 1
                if outward { candidates.append((a, b, key)) }
                break
            }
        }
        var vertices = mesh.vertices
        var triangles = indices
        var bottom: [UInt32: UInt32] = [:]
        func lower(_ index: UInt32) throws -> UInt32
        {
            if let existing = bottom[index] { return existing }
            guard let next = UInt32(exactly: vertices.count) else { throw EarthAssetExportError.capacityExceeded }
            let vertex = mesh.vertices[Int(index)]
            vertices.append(EarthVertex(
                position: vertex.position - SIMD3(0, depth, 0),
                normal: vertex.normal,
                textureCoordinate: vertex.textureCoordinate,
                color: vertex.color
            ))
            bottom[index] = next
            return next
        }
        for (a, b, key) in candidates where counts[key] == 1
        {
            let u = try lower(a)
            let v = try lower(b)
            triangles.append(contentsOf: [b, a, u, u, v, b])
        }
        return EarthMesh(id: mesh.id, name: mesh.name, vertices: vertices, triangleIndices: triangles, materialIndex: mesh.materialIndex)
    }
}
