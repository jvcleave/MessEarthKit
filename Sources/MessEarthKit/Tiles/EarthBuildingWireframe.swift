import simd

/// A 3 × 3 × 3 grid with the center and six face centers removed.
/// Each outer plane has eight quads and each inner plane has four.
/// The corners join without buried caps or overlapping beams.
enum EarthBuildingWireframe
{
    static let trianglesPerBox = 144

    static func mesh(id: Int, name: String, indices: [Int], boxes: [EarthBuildingBoxes.Box], style: EarthUSDZBuildingSettings.Wireframe) throws -> EarthMesh
    {
        var vertices: [EarthVertex] = []
        var triangles: [UInt32] = []
        vertices.reserveCapacity(indices.count * trianglesPerBox * 2)
        triangles.reserveCapacity(indices.count * trianglesPerBox * 3)
        for index in indices
        {
            try Task.checkCancellation()
            let box = boxes[index]
            let up = SIMD3<Float>(0, 1, 0)
            let axes = [box.axis, up, simd_cross(box.axis, up)]
            let half = box.halfSize
            let width = min(Float(style.widthCentimeters) / 100, half.min() * (2 / 3))
            let inner = half - SIMD3<Float>(repeating: width)
            let levels = [-half, -inner, inner, half]
            // Always evaluate shared corners in the same order, including on rotated boxes.
            func point(_ cell: SIMD3<Int>) -> SIMD3<Float>
            {
                box.center + axes[0] * levels[cell.x].x + axes[1] * levels[cell.y].y + axes[2] * levels[cell.z].z
            }
            for i in 0 ..< 3
            {
                let u = (i + 1) % 3, v = (i + 2) % 3
                for plane in 0 ... 3
                {
                    let outer = plane == 0 || plane == 3
                    let positive = plane == 1 || plane == 3
                    let normal = positive ? axes[i] : -axes[i]
                    for a in 0 ..< 3
                    {
                        for b in 0 ..< 3
                        {
                            // A corner meets the outside only. An arm has both an inside and an outside.
                            guard a != 1 || b != 1, outer || a == 1 || b == 1 else { continue }
                            var cell = SIMD3<Int>.zero
                            cell[i] = plane
                            cell[u] = a
                            cell[v] = b
                            let start = UInt32(vertices.count)
                            for corner in 0 ..< 4
                            {
                                vertices.append(EarthVertex(position: point(cell), normal: normal, textureCoordinate: .zero, color: SIMD4(repeating: 1)))
                                if corner == 0 { cell[u] += 1 }
                                if corner == 1 { cell[v] += 1 }
                                if corner == 2 { cell[u] -= 1 }
                            }
                            if positive { triangles += [start, start + 1, start + 2, start, start + 2, start + 3] }
                            else { triangles += [start, start + 2, start + 1, start, start + 3, start + 2] }
                        }
                    }
                }
            }
        }
        return EarthMesh(id: id, name: name, vertices: vertices, triangleIndices: triangles, materialIndex: 0)
    }
}
