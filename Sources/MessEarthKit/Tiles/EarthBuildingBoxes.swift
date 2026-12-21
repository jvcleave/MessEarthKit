import Foundation
import simd

/// One worker-local height field across every prepared part. Grid axes follow
/// the requested footprint. Positions in the delivered model remain east/up/south.
final class EarthBuildingBoxes
{
    static let options = EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: false, includeTextures: false)
    static let material = EarthMaterial(name: "Buildings", baseColor: SIMD4(0.68, 0.71, 0.74, 1), baseColorTexture: nil, metallic: 0, roughness: 0.9, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    // Version 2 files originally held at most one layer of 4096 boxes.
    static let boxesPerLayer = 4096
    // The ZIP32 writer reserves UInt16.max. Allow for the scene root
    // and a pair of geometry and appearance members for each layer.
    static let archiveCapacity = (Int(UInt16.max) - 2) / 2 * boxesPerLayer
    private static let side = EarthBuildingGrid.side
    private static let step = 0.5
    private static let minimumCells = 380 // 95 square meters
    private let width: Int
    private let depth: Int
    private let east: SIMD2<Double>
    private let south: SIMD2<Double>
    private let grid: EarthBuildingGrid

    init(request: EarthDownloadRequest, residentTiles: Int = 128) throws
    {
        width = Int(request.widthMeters / Self.step)
        depth = Int(request.depthMeters / Self.step)
        guard width > 0, depth > 0
        else
        { throw EarthUSDZExportError.requirements(["Building Boxes requires at least 0.5 m on both sides."]) }
        grid = EarthBuildingGrid(width: width, capacity: residentTiles)
        let angle = request.rotationDegrees * .pi / 180
        east = SIMD2(cos(angle), sin(angle))
        south = SIMD2(-east.y, east.x)
    }

    private func sample(_ position: SIMD3<Float>) throws -> SIMD3<Double>
    {
        let p = SIMD2(Double(position.x), Double(position.z))
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
        return SIMD3(
            simd_dot(p, east) / Self.step + Double(width - 1) / 2,
            simd_dot(p, south) / Self.step + Double(depth - 1) / 2,
            Double(position.y)
        )
    }

    func consume(_ mesh: EarthMesh) throws
    {
        var current: EarthBuildingGrid.Tile?
        var currentKey = -1
        let indices = mesh.triangleIndices
        guard indices.count.isMultiple(of: 3) else { throw EarthUSDZExportError.sourceChanged }
        for i in stride(from: 0, to: indices.count, by: 3)
        {
            if i.isMultiple(of: 3072) { try Task.checkCancellation() }
            guard max(indices[i], indices[i + 1], indices[i + 2]) < mesh.vertices.count else { throw EarthUSDZExportError.sourceChanged }
            let a = try sample(mesh.vertices[Int(indices[i])].position)
            let b = try sample(mesh.vertices[Int(indices[i + 1])].position)
            let c = try sample(mesh.vertices[Int(indices[i + 2])].position)
            let u = b - a, v = c - a
            let determinant = u.x * v.y - u.y * v.x
            guard abs(determinant) > 1e-10 else { continue }
            let left = max(0, ceil(min(a.x, b.x, c.x))), right = min(Double(width - 1), floor(max(a.x, b.x, c.x)))
            let near = max(0, ceil(min(a.y, b.y, c.y))), far = min(Double(depth - 1), floor(max(a.y, b.y, c.y)))
            guard left <= right, near <= far else { continue }
            for row in Int(near) ... Int(far)
            {
                if row.isMultiple(of: 128) { try Task.checkCancellation() }
                let y = Double(row) - a.y
                for column in Int(left) ... Int(right)
                {
                    if column.isMultiple(of: 16384) { try Task.checkCancellation() }
                    let x = Double(column) - a.x
                    let s = (x * v.y - y * v.x) / determinant
                    let t = (y * u.x - x * u.y) / determinant
                    if s >= -1e-8, t >= -1e-8, s + t <= 1.00000001
                    {
                        let key = grid.key(x: column, y: row)
                        if currentKey != key
                        {
                            current = try grid.tile(key)
                            currentKey = key
                        }
                        guard let current else { throw EarthUSDZExportError.storage }
                        let index = EarthBuildingGrid.index(x: column, y: row)
                        let height = Float(a.z + s * u.z + t * v.z)
                        if height > current.heights[index]
                        {
                            current.heights[index] = height
                            current.dirty = true
                        }
                    }
                }
            }
        }
    }

    struct Result: Sendable
    {
        let boxes: [Box]
        let ground: Float
        let incomplete: Int
    }

    /// Each span is a horizontal run inside one tile. Global coordinates
    /// preserve the fit across tile seams without retaining one ID per cell.
    private struct Span
    {
        let left: Int
        let right: Int
        let row: Int
    }

    private struct Region
    {
        var spans: [Span] = []
        var count = 0
        var histogram: [Int: Int] = [:]

        func roofHeight() throws -> Float
        {
            var rank = count * 96 / 100
            for key in histogram.keys.sorted()
            {
                rank -= histogram[key, default: 0]
                if rank < 0 { return Float(key) / 10 }
            }
            throw EarthUSDZExportError.sourceChanged
        }
    }

    func fit() throws -> Result
    {
        try Task.checkCancellation()
        let keys = grid.keys
        let ground = try streetLevel(keys)
        var boxes: [Box] = []
        var incomplete = 0
        for key in keys
        {
            try Task.checkCancellation()
            let origin = grid.origin(key)
            var offset = 0
            while offset < Self.side * Self.side
            {
                let tile = try grid.tile(key)
                while offset < tile.heights.count, tile.marks[offset] != 0 || tile.heights[offset] < ground + 13
                { offset += 1 }
                guard offset < tile.heights.count else { break }
                let x = origin.x + offset % Self.side, y = origin.y + offset / Self.side
                offset += 1
                let mass = try region(x: x, y: y, threshold: ground + 13, mark: 1)
                guard mass.count >= Self.minimumCells else { continue }
                let high = try mass.roofHeight()
                let start = boxes.count
                if high - ground > 38
                {
                    let cut = ground + max(24, (high - ground) * 0.37)
                    for span in mass.spans
                    {
                        try Task.checkCancellation()
                        var column = span.left
                        while column <= span.right
                        {
                            let current = try grid.tile(grid.key(x: column, y: span.row))
                            var i = EarthBuildingGrid.index(x: column, y: span.row)
                            while column <= span.right, current.marks[i] != 1 || current.heights[i] < cut
                            {
                                column += 1
                                i += 1
                            }
                            guard column <= span.right else { break }
                            let tower = try region(x: column, y: span.row, threshold: cut, mark: 2)
                            column += 1
                            guard tower.count >= Self.minimumCells else { continue }
                            try append(tower, ground: ground, roof: tower.roofHeight(), boxes: &boxes, incomplete: &incomplete)
                        }
                    }
                }
                if boxes.count == start
                { try append(mass, ground: ground, roof: high, boxes: &boxes, incomplete: &incomplete) }
            }
        }
        guard !boxes.isEmpty else { throw EarthUSDZExportError.requirements(["No building masses found. Choose an area with taller buildings and visible ground."]) }
        return Result(boxes: boxes, ground: ground, incomplete: incomplete)
    }

    private func streetLevel(_ keys: [Int]) throws -> Float
    {
        var levels: [Int: Int] = [:]
        var count = 0
        for key in keys
        {
            try Task.checkCancellation()
            let tile = try grid.tile(key)
            if tile.marks.contains(where: { $0 != 0 })
            {
                tile.marks = Array(repeating: 0, count: tile.heights.count)
                tile.dirty = true
            }
            for y in tile.heights where y.isFinite
            {
                guard abs(y) < 100000 else { throw EarthUSDZExportError.sourceChanged }
                levels[Int(y.rounded()), default: 0] += 1
                count += 1
            }
        }
        var rank = count / 5
        for level in levels.keys.sorted()
        {
            rank -= levels[level, default: 0]
            if rank < 0 { return Float(level) }
        }
        throw EarthUSDZExportError.requirements(["No surface samples inside the selected area."])
    }

    private func region(x: Int, y: Int, threshold: Float, mark: UInt8) throws -> Region
    {
        var result = Region()
        // Look for runs overlapping a previously visited span. Each probe
        // stays in one tile. Immediately mark the entire run before enqueueing.
        func scan(_ first: Int, _ last: Int, row: Int) throws
        {
            guard row >= 0, row < depth, first >= 0, last < width,
                  let tile = try grid.existing(grid.key(x: first, y: row)) else { return }
            let base = row % Self.side * Self.side
            let origin = first - first % Self.side
            func qualifies(_ i: Int) -> Bool
            { tile.marks[base + i] == mark - 1 && tile.heights[base + i] >= threshold }
            var i = first - origin
            while i <= last - origin
            {
                guard qualifies(i)
                else
                {
                    i += 1
                    continue
                }
                var left = i
                while left > 0, qualifies(left - 1) { left -= 1 }
                i = left
                while i < Self.side, qualifies(i)
                {
                    tile.marks[base + i] = mark
                    result.histogram[Int((tile.heights[base + i] * 10).rounded()), default: 0] += 1
                    i += 1
                }
                tile.dirty = true
                result.count += i - left
                result.spans.append(Span(left: origin + left, right: origin + i - 1, row: row))
            }
        }
        try scan(x, x, row: y)
        var cursor = 0
        while cursor < result.spans.count
        {
            if cursor.isMultiple(of: 256) { try Task.checkCancellation() }
            let run = result.spans[cursor]
            cursor += 1
            try scan(run.left, run.right, row: run.row - 1)
            try scan(run.left, run.right, row: run.row + 1)
            if run.left.isMultiple(of: Self.side) { try scan(run.left - 1, run.left - 1, row: run.row) }
            if (run.right + 1).isMultiple(of: Self.side) { try scan(run.right + 1, run.right + 1, row: run.row) }
        }
        return result
    }

    private func touchesGap(_ run: Span) throws -> Bool
    {
        func missing(_ x: Int, _ row: Int, _ count: Int) throws -> Bool
        {
            guard x >= 0, x < width, row >= 0, row < depth,
                  let tile = try grid.existing(grid.key(x: x, y: row)) else { return true }
            let start = EarthBuildingGrid.index(x: x, y: row)
            return tile.heights[start ..< start + count].contains { !$0.isFinite }
        }
        let length = run.right - run.left + 1
        return try missing(run.left - 1, run.row, 1) || missing(run.right + 1, run.row, 1) ||
            missing(run.left, run.row - 1, length) || missing(run.left, run.row + 1, length)
    }

    private func append(_ region: Region, ground: Float, roof: Float, boxes: inout [Box], incomplete: inout Int) throws
    {
        var rows: [Int: ClosedRange<Int>] = [:]
        var clipped = false
        for run in region.spans
        {
            try Task.checkCancellation()
            let line = rows[run.row] ?? run.left ... run.right
            rows[run.row] = min(line.lowerBound, run.left) ... max(line.upperBound, run.right)
            if !clipped { clipped = try touchesGap(run) }
        }
        var points: [SIMD2<Double>] = []
        for (row, line) in rows
        {
            for column in [line.lowerBound, line.upperBound]
            { points.append(SIMD2(Double(column) - Double(width - 1) / 2, Double(row) - Double(depth - 1) / 2) * Self.step) }
        }
        var bestArea = Double.infinity
        var axis = SIMD2<Double>(1, 0), center = SIMD2<Double>.zero, size = SIMD2<Double>.zero
        for degrees in 0 ..< 90
        {
            try Task.checkCancellation()
            let angle = Double(degrees) * .pi / 180
            let a = SIMD2(cos(angle), sin(angle)), b = SIMD2(-a.y, a.x)
            var low = SIMD2<Double>(repeating: .infinity), high = -low
            for p in points
            {
                let local = SIMD2(simd_dot(p, a), simd_dot(p, b))
                low = simd_min(low, local)
                high = simd_max(high, local)
            }
            let extent = high - low + SIMD2(repeating: Self.step)
            let area = extent.x * extent.y
            if area < bestArea
            {
                bestArea = area
                size = extent
                center = a * ((low.x + high.x) / 2) + b * ((low.y + high.y) / 2)
                axis = a
            }
        }
        guard min(size.x, size.y) >= 4, Double(region.count) * Self.step * Self.step >= bestArea * 0.22 else { return }
        if clipped { incomplete += 1 }
        let origin = east * center.x + south * center.y
        let right = east * axis.x + south * axis.y
        boxes.append(Box(
            center: SIMD3(Float(origin.x), (ground + roof) / 2, Float(origin.y)),
            axis: SIMD3(Float(right.x), 0, Float(right.y)),
            halfSize: SIMD3(Float(size.x / 2), (roof - ground) / 2, Float(size.y / 2))
        ))
    }

    struct Box: Sendable
    {
        let center: SIMD3<Float>
        let axis: SIMD3<Float>
        let halfSize: SIMD3<Float>

        func mesh(id: Int, atlas: EarthBuildingAtlas? = nil) -> EarthMesh
        {
            let up = SIMD3<Float>(0, 1, 0)
            let axes = [axis, up, simd_cross(axis, up)]
            var vertices: [EarthVertex] = []
            var indices: [UInt32] = []
            for i in 0 ..< 3
            {
                let u = (i + 1) % 3, v = (i + 2) % 3
                for sign: Float in [-1, 1]
                {
                    let normal = axes[i] * sign
                    let face = center + normal * halfSize[i]
                    let along = axes[u] * halfSize[u], across = axes[v] * (halfSize[v] * sign)
                    let start = UInt32(vertices.count)
                    for p in [face - along - across, face + along - across, face + along + across, face - along + across]
                    {
                        let uv = atlas?.uv(face: Int(start) / 4, position: p) ?? .zero
                        vertices.append(EarthVertex(position: p, normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
                    }
                    indices += [start, start + 1, start + 2, start, start + 2, start + 3]
                }
            }
            return EarthMesh(id: id, name: "Building Box \(id + 1)", vertices: vertices, triangleIndices: indices, materialIndex: 0)
        }
    }
}
