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
        { throw EarthUSDZExportError.requirements(["Building export requires at least 0.5 m on both sides."]) }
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

    func heightfield(_ settings: EarthHeightfieldSettings) throws -> EarthHeightfieldSurface
    {
        try EarthHeightfieldSurface(grid: grid, width: width, depth: depth, step: Self.step, east: east, south: south, settings: settings)
    }

    struct Result: Sendable
    {
        let boxes: [Box]
        let footprints: [EarthFootprint]
        var count: Int { boxes.count + footprints.count }
        var vertexCount: Int { footprints.reduce(boxes.count * 24) { $0 + $1.vertexCount } }
        var triangleCount: Int { footprints.reduce(boxes.count * 12) { $0 + $1.triangleCount } }

        func layout(_ id: Int) -> EarthBuildingAtlas
        { footprints.isEmpty ? EarthBuildingAtlas(boxes[id]) : EarthBuildingAtlas(footprints[id]) }

        func mesh(_ id: Int, mapped: Bool) -> EarthMesh
        {
            let atlas = mapped ? layout(id) : nil
            return footprints.isEmpty ? boxes[id].mesh(id: id, atlas: atlas) : footprints[id].mesh(id: id, atlas: atlas)
        }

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

    func fit(stepped: Bool = false, extruded: Bool = false) throws -> Result
    {
        try Task.checkCancellation()
        let keys = grid.keys
        let ground = try streetLevel(keys)
        var boxes: [Box] = []
        var footprints: [EarthFootprint] = []
        var incomplete = 0
        var group = 0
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
                if stepped
                {
                    let stacks = try tiers(mass, floor: ground, mark: 1, parent: nil)
                    for stack in stacks
                    {
                        group += 1
                        for tier in stack
                        {
                            for var box in tier.parts ?? [tier.box]
                            {
                                box.groupID = group
                                boxes.append(box)
                                if tier.clipped { incomplete += 1 }
                            }
                        }
                    }
                    continue
                }
                let high = try mass.roofHeight()
                let start = boxes.count + footprints.count
                func append(_ region: Region, roof: Float) throws
                {
                    if extruded
                    {
                        var contour = EarthFootprintContour()
                        var clipped = false
                        for run in region.spans
                        {
                            try Task.checkCancellation()
                            contour.append(left: run.left, right: run.right, row: run.row)
                            if !clipped { clipped = try touchesGap(run) }
                        }
                        let origin = SIMD2(Double(width), Double(depth)) / 2
                        footprints.append(try EarthFootprint(contour: contour, origin: origin, east: east * Self.step, south: south * Self.step, ground: ground, roof: roof))
                        if clipped { incomplete += 1 }
                    }
                    else if let fit = try fitted(region, ground: ground, roof: roof)
                    {
                        boxes.append(fit.box)
                        if fit.clipped { incomplete += 1 }
                    }
                }
                if high - ground > 38
                {
                    let cut = ground + max(24, (high - ground) * 0.37)
                    try visitUpperRegions(mass, cut: cut, mark: 2)
                    { tower in try append(tower, roof: tower.roofHeight()) }
                }
                if boxes.count + footprints.count == start { try append(mass, roof: high) }
            }
        }
        guard !boxes.isEmpty || !footprints.isEmpty else { throw EarthUSDZExportError.requirements(["No building masses found. Choose an area with taller buildings and visible ground."]) }
        return Result(boxes: boxes, footprints: footprints, ground: ground, incomplete: incomplete)
    }

    private func visitUpperRegions(_ mass: Region, cut: Float, mark: UInt8, visit: (Region) throws -> Void) throws
    {
        for span in mass.spans
        {
            try Task.checkCancellation()
            var column = span.left
            while column <= span.right
            {
                let current = try grid.tile(grid.key(x: column, y: span.row))
                var i = EarthBuildingGrid.index(x: column, y: span.row)
                while column <= span.right, current.marks[i] != mark - 1 || current.heights[i] < cut
                {
                    column += 1
                    i += 1
                }
                guard column <= span.right else { break }
                let tower = try region(x: column, y: span.row, threshold: cut, mark: mark)
                column += 1
                if tower.count >= Self.minimumCells { try visit(tower) }
            }
        }
    }

    private struct Fit
    {
        let box: Box
        let clipped: Bool
        let occupancy: Double
        var parts: [Box]?
    }

    // Pick a broad lower roof peak. Round only for peak detection, then use
    // the median measured height in that band for the shared contact plane.
    private func lowerRoof(_ mass: Region, floor: Float, high: Float) throws -> Float?
    {
        guard high - floor >= 16, mass.count >= Self.minimumCells + 120 else { return nil }
        var meters: [Int: Int] = [:]
        for (key, count) in mass.histogram
        { meters[Int((Double(key) / 10).rounded()), default: 0] += count }
        let minimum = max(120, mass.count / 15)
        for m in meters.keys.sorted() where Float(m) >= floor + 8 && Float(m) <= high - 8
        {
            try Task.checkCancellation()
            let band = (m - 2) ... (m + 2)
            let peak = meters[m, default: 0]
            guard band.allSatisfy({ meters[$0, default: 0] <= peak }) else { continue }
            let support = band.reduce(0) { $0 + meters[$1, default: 0] }
            guard support >= minimum, peak * 3 >= support else { continue }
            let bins = (m * 10 - 25) ... (m * 10 + 25)
            var rank = bins.reduce(0) { $0 + mass.histogram[$1, default: 0] } / 2
            for bin in bins
            {
                rank -= mass.histogram[bin, default: 0]
                if rank < 0 { return Float(bin) / 10 }
            }
        }
        return nil
    }

    // Connected upper roofs support separate towers. A sparse footprint
    // cannot support a podium across streets, so its towers start at ground.
    private func tiers(_ mass: Region, floor: Float, mark: UInt8, parent: Box?) throws -> [[Fit]]
    {
        try Task.checkCancellation()
        let high = try mass.roofHeight()
        guard high >= floor + 6 else { return [] }
        let lower = mark < 8 ? try lowerRoof(mass, floor: floor, high: high) : nil
        let fit = try fitted(mass, ground: floor, roof: lower ?? high, parent: parent)
        let supported = (fit?.occupancy ?? 0) >= 0.55
        if !supported, parent == nil, mark < 8, high - floor > 24
        {
            let cut = lower.map { $0 + 6 } ?? floor + max(20, (high - floor) * 0.37)
            var groups: [[Fit]] = []
            try visitUpperRegions(mass, cut: cut, mark: mark + 1)
            { upper in
                if upper.count < mass.count
                { groups += try tiers(upper, floor: floor, mark: mark + 1, parent: nil) }
            }
            return groups
        }
        guard var fit, supported else { return [] }
        if fit.occupancy < 0.88
        { fit.parts = try splitRecesses(mass, box: fit.box) }
        guard let lower else { return [[fit]] }
        var towers: [[Fit]] = []
        try visitUpperRegions(mass, cut: lower + 6, mark: mark + 1)
        { upper in
            towers += try tiers(upper, floor: lower, mark: mark + 1, parent: fit.box)
        }
        // A nearly unchanged outline can hide further setbacks. Merge just
        // the shared wall and keep the remainder of the upper stack.
        let base = fit.box
        if towers.count == 1, let upper = towers[0].first,
           fit.parts == nil, upper.parts == nil, upper.box.area > 0.92 * base.area
        {
            let top = upper.box.center.y + upper.box.halfSize.y
            let combined = Box(
                center: SIMD3(base.center.x, (floor + top) / 2, base.center.z),
                axis: base.axis,
                halfSize: SIMD3(base.halfSize.x, (top - floor) / 2, base.halfSize.z)
            )
            towers[0][0] = Fit(box: combined, clipped: fit.clipped || upper.clipped, occupancy: fit.occupancy)
            return towers
        }
        var stack = [fit]
        var roots: [Box] = []
        for tower in towers.sorted(by: { $0[0].box.area > $1[0].box.area })
        {
            try Task.checkCancellation()
            let root = tower[0].box
            if roots.contains(where: { $0.overlaps(root) }) { continue }
            roots.append(root)
            stack += tower
        }
        return [stack]
    }

    // Opposite corner setbacks can leave both bounding dimensions unchanged.
    // Measure row envelopes in building coordinates, then cut up to two
    // broad recesses. Each band spans a disjoint interval of the local Z axis.
    private func splitRecesses(_ mass: Region, box: Box) throws -> [Box]?
    {
        let width = Double(box.halfSize.x * 2), length = Double(box.halfSize.z * 2)
        guard min(width, length) >= 12 else { return nil }
        let count = min(128, Int(length))
        let spacing = length / Double(count)
        let axis = SIMD2(Double(box.axis.x), Double(box.axis.z))
        let across = SIMD2(-axis.y, axis.x)
        let center = SIMD2(Double(box.center.x), Double(box.center.z))
        let delta = SIMD2(simd_dot(east, axis), simd_dot(east, across)) * Self.step
        var low = [Double](repeating: width, count: count)
        var high = [Double](repeating: -width, count: count)
        for span in mass.spans
        {
            try Task.checkCancellation()
            let x = (Double(span.left) - Double(self.width - 1) / 2) * Self.step
            let z = (Double(span.row) - Double(depth - 1) / 2) * Self.step
            let point = east * x + south * z - center
            var p = SIMD2(simd_dot(point, axis), simd_dot(point, across))
            for _ in span.left ... span.right
            {
                let row = max(0, min(count - 1, Int((p.y + length / 2) / spacing)))
                low[row] = min(low[row], p.x - Self.step / 2)
                high[row] = max(high[row], p.x + Self.step / 2)
                p += delta
            }
        }

        struct Band
        {
            let rows: Range<Int>
            let left: Double
            let right: Double
            var area: Double { (right - left) * Double(rows.count) }
        }

        func band(_ rows: Range<Int>) -> Band?
        {
            guard Double(rows.count) * spacing >= 4,
                  let left = low[rows].min(), let right = high[rows].max(), right - left >= 4,
                  (right - left) * Double(rows.count) * spacing >= 40 else { return nil }
            return Band(rows: rows, left: max(-width / 2, left), right: min(width / 2, right))
        }
        guard let all = band(0 ..< count) else { return nil }
        var bands = [all]
        while bands.count < 3
        {
            var best = all.area * 0.045
            var split: (Int, Band, Band)?
            for (i, current) in bands.enumerated()
            {
                for row in current.rows.dropFirst()
                {
                    guard let first = band(current.rows.lowerBound ..< row),
                          let second = band(row ..< current.rows.upperBound) else { continue }
                    let saving = current.area - first.area - second.area
                    if saving > best { best = saving; split = (i, first, second) }
                }
            }
            guard let (index, first, second) = split else { break }
            bands.replaceSubrange(index ... index, with: [first, second])
        }
        guard bands.count > 1 else { return nil }
        let normal = SIMD3(-box.axis.z, 0, box.axis.x)
        return bands.map
        { band in
            let x = Float((band.left + band.right) / 2)
            let z = Float((Double(band.rows.lowerBound + band.rows.upperBound) * spacing - length) / 2)
            let size = SIMD3(Float((band.right - band.left) / 2), box.halfSize.y, Float(Double(band.rows.count) * spacing / 2))
            return Box(center: box.center + x * box.axis + z * normal, axis: box.axis, halfSize: size)
        }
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

    private func fitted(_ region: Region, ground: Float, roof: Float, parent: Box? = nil) throws -> Fit?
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
        for degrees in 0 ..< (parent == nil ? 90 : 1)
        {
            try Task.checkCancellation()
            let angle = Double(degrees) * .pi / 180
            var a = SIMD2(cos(angle), sin(angle))
            if let parent
            {
                let direction = SIMD2(Double(parent.axis.x), Double(parent.axis.z))
                a = simd_normalize(SIMD2(simd_dot(direction, east), simd_dot(direction, south)))
            }
            let b = SIMD2(-a.y, a.x)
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
        let occupancy = Double(region.count) * Self.step * Self.step / bestArea
        guard min(size.x, size.y) >= 4, occupancy >= 0.22 else { return nil }
        let origin = east * center.x + south * center.y
        let right = east * axis.x + south * axis.y
        let box = Box(
            center: SIMD3(Float(origin.x), (ground + roof) / 2, Float(origin.y)),
            axis: parent?.axis ?? SIMD3(Float(right.x), 0, Float(right.y)),
            halfSize: SIMD3(Float(size.x / 2), (roof - ground) / 2, Float(size.y / 2))
        )
        return Fit(box: box, clipped: clipped, occupancy: occupancy)
    }

    struct Box: Sendable
    {
        let center: SIMD3<Float>
        let axis: SIMD3<Float>
        let halfSize: SIMD3<Float>
        var groupID: Int?

        var area: Float { 4 * halfSize.x * halfSize.z }

        func overlaps(_ other: Box) -> Bool
        {
            let delta = other.center - center
            let half = halfSize + other.halfSize
            let across = SIMD3(-axis.z, 0, axis.x)
            return abs(simd_dot(delta, axis)) < half.x - 0.001 && abs(simd_dot(delta, across)) < half.z - 0.001
        }

        func name(id: Int) -> String
        {
            groupID.map { "Building \($0) - Box \(id + 1)" } ?? "Building Box \(id + 1)"
        }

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
                    let along = axes[u] * halfSize[u]
                    let signedExtent: Float = halfSize[v] * sign
                    let across = axes[v] * signedExtent
                    let left = face - along
                    let right = face + along
                    let corners: [SIMD3<Float>] = [left - across, right - across, right + across, left + across]
                    let start = UInt32(vertices.count)
                    for p in corners
                    {
                        let uv = atlas?.uv(face: Int(start) / 4, position: p) ?? .zero
                        vertices.append(EarthVertex(position: p, normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
                    }
                    indices += [start, start + 1, start + 2, start, start + 2, start + 3]
                }
            }
            return EarthMesh(id: id, name: name(id: id), vertices: vertices, triangleIndices: indices, materialIndex: 0)
        }
    }
}
