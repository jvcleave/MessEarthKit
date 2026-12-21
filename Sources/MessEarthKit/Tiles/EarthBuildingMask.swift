/// Work in one UV island at a time. An uncovered pixel may borrow RGB to
/// keep linear filtering from introducing a dark fringe. Only small enclosed
/// holes can also borrow opacity, and only in the repair profile.
enum EarthBuildingMask
{
    static func apply(to colors: inout [SIMD4<UInt8>], face: EarthBuildingAtlas.Face, stride: Int, fillHoles: Bool) throws
    {
        let width = face.width, height = face.height
        let origin = face.y * stride + face.x
        func offset(_ i: Int) -> Int { origin + (i / width) * stride + i % width }

        // Face-local indices prevent sampling the gutters or adjacent walls.
        let neighbors = [(-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]
        var covered = [Bool](repeating: false, count: width * height)
        for i in covered.indices { covered[i] = colors[offset(i)].w == 255 }

        if fillHoles
        {
            var visited = covered
            var component: [Int] = []
            for seed in visited.indices where !visited[seed]
            {
                component.removeAll(keepingCapacity: true)
                component.append(seed)
                visited[seed] = true
                var cursor = 0
                var touchesEdge = false
                while cursor < component.count
                {
                    if cursor.isMultiple(of: 2048) { try Task.checkCancellation() }
                    let i = component[cursor]
                    cursor += 1
                    let x = i % width, y = i / width
                    for (dx, dy) in neighbors
                    {
                        guard x + dx >= 0, x + dx < width, y + dy >= 0, y + dy < height
                        else { touchesEdge = true; continue }
                        let next = i + dx + dy * width
                        if !visited[next]
                        {
                            visited[next] = true
                            component.append(next)
                        }
                    }
                }
                if !touchesEdge, component.count <= 9
                {
                    for i in component { colors[offset(i)].w = 255 }
                }
            }
        }

        // Two simultaneous one-pixel expansions reach even the center of an
        // enclosed 3 x 3 hole. Keep the alpha chosen above at every pixel.
        for _ in 0 ..< 2
        {
            var expanded = covered
            for y in 0 ..< height
            {
                try Task.checkCancellation()
                for x in 0 ..< width
                {
                    let i = y * width + x
                    if covered[i] { continue }
                    for (dx, dy) in neighbors
                    {
                        guard x + dx >= 0, x + dx < width, y + dy >= 0, y + dy < height else { continue }
                        let next = i + dx + dy * width
                        if covered[next]
                        {
                            let dst = offset(i)
                            var color = colors[offset(next)]
                            color.w = colors[dst].w
                            colors[dst] = color
                            expanded[i] = true
                            break
                        }
                    }
                }
            }
            covered = expanded
        }
    }
}
