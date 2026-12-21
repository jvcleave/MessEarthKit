/// Work in one UV island at a time. An uncovered pixel may borrow RGB to
/// keep linear filtering from introducing a dark fringe. Only small enclosed
/// holes can also borrow opacity, and only in the repair profile.
enum EarthBuildingMask
{
    /// Exact squared Euclidean distance transform. Resolve ties in row-major
    /// order. Only original observations compete, regardless of fill order.
    static func extendNearest(to colors: inout [SIMD4<UInt8>], face: EarthBuildingAtlas.Face, stride: Int, observed: (Int) -> Bool) throws
    {
        let width = face.width, height = face.height
        let origin = face.y * stride + face.x
        var nearestX = [Int](repeating: -1, count: width * height)
        for y in 0 ..< height
        {
            try Task.checkCancellation()
            let row = y * width
            var left = -1, right = width
            for x in 0 ..< width
            {
                if observed(origin + y * stride + x) { left = x }
                nearestX[row + x] = left
            }
            for x in (0 ..< width).reversed()
            {
                left = nearestX[row + x]
                if left == x { right = x }
                if right < width, left == -1 || right - x < x - left { nearestX[row + x] = right }
            }
        }

        // In each column the cost of a source row is dx² + (y - row)².
        // Keep rows in order of the first pixel where each wins. Each row
        // enters and leaves this list at most once, so work is linear.
        var winners: [(row: Int, cost: Int, start: Int)] = []
        for x in 0 ..< width
        {
            try Task.checkCancellation()
            winners.removeAll(keepingCapacity: true)
            for y in 0 ..< height
            {
                let sourceX = nearestX[y * width + x]
                if sourceX < 0 { continue }
                let dx = sourceX - x
                let cost = dx * dx + y * y
                var start = 0
                while let previous = winners.last
                {
                    let difference = cost - previous.cost
                    start = difference < 0 ? 0 : difference / (2 * (y - previous.row)) + 1
                    if start > previous.start { break }
                    winners.removeLast()
                }
                if start < height { winners.append((y, cost, start)) }
            }
            if winners.isEmpty { continue }
            var index = 0
            for y in 0 ..< height
            {
                if index + 1 < winners.count, winners[index + 1].start <= y { index += 1 }
                let row = winners[index].row
                let sourceX = nearestX[row * width + x]
                colors[origin + y * stride + x] = colors[origin + row * stride + sourceX]
            }
        }
    }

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
