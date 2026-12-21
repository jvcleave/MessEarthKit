import Foundation
import simd

/// One worker-local height field across every prepared part. Grid axes follow
/// the requested footprint. Positions in the delivered model remain east/up/south.
struct EarthBuildingBoxes
{
    static let options = EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: false, includeTextures: false)
    static let material = EarthMaterial(name: "Buildings", baseColor: SIMD4(0.68, 0.71, 0.74, 1), baseColorTexture: nil, metallic: 0, roughness: 0.9, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    private static let maximumSide = 16384
    private static let maximumCells = 12000000
    private let step: Double
    private let minimumCells: Int
    private let width: Int
    private let depth: Int
    private let east: SIMD2<Double>
    private let south: SIMD2<Double>
    private var heights: [Float]

    init(request: EarthDownloadRequest) throws
    {
        let w = request.widthMeters, d = request.depthMeters
        guard min(w, d) >= 0.5
        else
        { throw EarthUSDZExportError.requirements(["Building Boxes requires at least 0.5 m on both sides."]) }

        // Preserve the original sampling lattice wherever it fits. Otherwise
        // increase both axes together, rounding the spacing up to a centimeter.
        let columns = Int(w / 0.5), rows = Int(d / 0.5)
        if max(columns, rows) <= Self.maximumSide, columns * rows <= Self.maximumCells
        { step = 0.5 }
        else
        {
            let sideStep = max(w, d) / Double(Self.maximumSide)
            let areaStep = sqrt(w * d / Double(Self.maximumCells))
            step = ceil(max(sideStep, areaStep) * 100) / 100
        }
        width = max(1, Int(w / step))
        depth = max(1, Int(d / step))
        // Keep the roof area threshold in square meters. At coarse resolutions
        // a single sample cannot establish a building footprint.
        minimumCells = max(4, Int(ceil(95 / (step * step))))
        let angle = request.rotationDegrees * .pi / 180
        east = SIMD2(cos(angle), sin(angle))
        south = SIMD2(-east.y, east.x)
        heights = Array(repeating: -.infinity, count: width * depth)
    }

    private func sample(_ position: SIMD3<Float>) throws -> SIMD3<Double>
    {
        let p = SIMD2(Double(position.x), Double(position.z))
        guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { throw EarthUSDZExportError.sourceChanged }
        return SIMD3(
            simd_dot(p, east) / step + Double(width - 1) / 2,
            simd_dot(p, south) / step + Double(depth - 1) / 2,
            Double(position.y)
        )
    }

    mutating func consume(_ mesh: EarthMesh) throws
    {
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
                    let x = Double(column) - a.x
                    let s = (x * v.y - y * v.x) / determinant
                    let t = (y * u.x - x * u.y) / determinant
                    if s >= -1e-8, t >= -1e-8, s + t <= 1.00000001
                    {
                        let index = row * width + column
                        heights[index] = max(heights[index], Float(a.z + s * u.z + t * v.z))
                    }
                }
            }
        }
    }

    struct Result: Sendable
    {
        let meshes: [EarthMesh]
        let ground: Float
        let incomplete: Int
    }

    func fit() throws -> Result
    {
        try Task.checkCancellation()
        // A low quantile of observed heights rejects isolated depressions.
        // Missing samples never participate in the ground estimate or a roof.
        let ground = try streetLevel()
        var state = [UInt8](repeating: 0, count: heights.count)
        var meshes: [EarthMesh] = []
        var incomplete = 0
        for seed in heights.indices
        {
            if seed.isMultiple(of: 16384) { try Task.checkCancellation() }
            guard state[seed] == 0, heights[seed] >= ground + 13 else { continue }
            let mass = try region(seed, threshold: ground + 13, mark: 1, state: &state)
            guard mass.count >= minimumCells else { continue }
            let high = try roofHeight(mass)
            let start = meshes.count
            // Only split a tall mass where distinct upper roofs rise above a shared base.
            if high - ground > 38
            {
                let cut = ground + max(24, (high - ground) * 0.37)
                for (offset, cell) in mass.enumerated()
                {
                    if offset.isMultiple(of: 16384) { try Task.checkCancellation() }
                    let id = Int(cell)
                    guard state[id] == 1, heights[id] >= cut else { continue }
                    let tower = try region(id, threshold: cut, mark: 2, state: &state)
                    guard tower.count >= minimumCells else { continue }
                    try append(tower, ground: ground, roof: roofHeight(tower), meshes: &meshes, incomplete: &incomplete)
                }
            }
            if meshes.count == start
            { try append(mass, ground: ground, roof: high, meshes: &meshes, incomplete: &incomplete) }
        }
        guard !meshes.isEmpty else { throw EarthUSDZExportError.requirements(["No building masses found. Choose an area with taller buildings and visible ground."]) }
        return Result(meshes: meshes, ground: ground, incomplete: incomplete)
    }

    private func streetLevel() throws -> Float
    {
        var levels: [Int: Int] = [:]
        var count = 0
        for i in heights.indices
        {
            if i.isMultiple(of: 16384) { try Task.checkCancellation() }
            let y = heights[i]
            guard y.isFinite else { continue }
            guard abs(y) < 100000 else { throw EarthUSDZExportError.sourceChanged }
            levels[Int(y.rounded()), default: 0] += 1
            count += 1
        }
        var rank = count / 5
        for level in levels.keys.sorted()
        {
            rank -= levels[level, default: 0]
            if rank < 0 { return Float(level) }
        }
        throw EarthUSDZExportError.requirements(["No surface samples inside the selected area."])
    }

    private func region(_ seed: Int, threshold: Float, mark: UInt8, state: inout [UInt8]) throws -> [Int32]
    {
        var cells = [Int32(seed)]
        state[seed] = mark
        var cursor = 0
        while cursor < cells.count
        {
            if cursor.isMultiple(of: 16384) { try Task.checkCancellation() }
            let i = Int(cells[cursor])
            cursor += 1
            for direction in 0 ..< 4
            {
                let next: Int
                switch direction
                {
                    case 0:
                        guard i % width > 0 else { continue }
                        next = i - 1
                    case 1:
                        guard i % width < width - 1 else { continue }
                        next = i + 1
                    case 2:
                        guard i >= width else { continue }
                        next = i - width
                    default:
                        guard i + width < heights.count else { continue }
                        next = i + width
                }
                if state[next] == mark - 1, heights[next] >= threshold
                {
                    state[next] = mark
                    cells.append(Int32(next))
                }
            }
        }
        return cells
    }

    private func roofHeight(_ cells: [Int32]) throws -> Float
    {
        var histogram: [Int: Int] = [:]
        for (offset, cell) in cells.enumerated()
        {
            if offset.isMultiple(of: 16384) { try Task.checkCancellation() }
            histogram[Int((heights[Int(cell)] * 10).rounded()), default: 0] += 1
        }
        var rank = cells.count * 96 / 100
        for key in histogram.keys.sorted()
        {
            rank -= histogram[key, default: 0]
            if rank < 0 { return Float(key) / 10 }
        }
        throw EarthUSDZExportError.sourceChanged
    }

    private func append(_ cells: [Int32], ground: Float, roof: Float, meshes: inout [EarthMesh], incomplete: inout Int) throws
    {
        // Only the left and right extrema of each row can support a bounding line.
        var rows: [Int: ClosedRange<Int>] = [:]
        var clipped = false
        for (offset, cell) in cells.enumerated()
        {
            if offset.isMultiple(of: 16384) { try Task.checkCancellation() }
            let i = Int(cell), row = i / width, x = i % width
            let line = rows[row] ?? x ... x
            rows[row] = min(line.lowerBound, x) ... max(line.upperBound, x)
            if x == 0 || row == 0 || x == width - 1 || row == depth - 1 ||
                !heights[i - 1].isFinite || !heights[i + 1].isFinite ||
                !heights[i - width].isFinite || !heights[i + width].isFinite { clipped = true }
        }
        // A single row or column can look wide enough when samples are far apart.
        guard rows.count > 1, rows.values.contains(where: { $0.lowerBound < $0.upperBound }) else { return }
        var points: [SIMD2<Double>] = []
        for (row, line) in rows
        {
            for column in [line.lowerBound, line.upperBound]
            { points.append(SIMD2(Double(column) - Double(width - 1) / 2, Double(row) - Double(depth - 1) / 2) * step) }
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
            let extent = high - low + SIMD2(repeating: step)
            let area = extent.x * extent.y
            if area < bestArea
            {
                bestArea = area
                size = extent
                center = a * ((low.x + high.x) / 2) + b * ((low.y + high.y) / 2)
                axis = a
            }
        }
        guard min(size.x, size.y) >= 4, Double(cells.count) * step * step >= bestArea * 0.22 else { return }
        guard meshes.count < 4096 else { throw EarthUSDZExportError.requirements(["More than 4096 boxes detected. Choose a smaller area."]) }
        if clipped { incomplete += 1 }
        let origin = east * center.x + south * center.y
        let right = east * axis.x + south * axis.y
        let x = SIMD3(Float(right.x), 0, Float(right.y)), y = SIMD3<Float>(0, 1, 0)
        let z = simd_cross(x, y)
        let middle = SIMD3(Float(origin.x), (ground + roof) / 2, Float(origin.y))
        let axes = [x, y, z]
        let half = [Float(size.x / 2), (roof - ground) / 2, Float(size.y / 2)]
        var vertices: [EarthVertex] = []
        var indices: [UInt32] = []
        for i in 0 ..< 3
        {
            let u = (i + 1) % 3, v = (i + 2) % 3
            for sign: Float in [-1, 1]
            {
                let normal = axes[i] * sign
                let face = middle + normal * half[i]
                let along = axes[u] * half[u], across = axes[v] * (half[v] * sign)
                let start = UInt32(vertices.count)
                for p in [face - along - across, face + along - across, face + along + across, face - along + across]
                { vertices.append(EarthVertex(position: p, normal: normal, textureCoordinate: .zero, color: SIMD4(repeating: 1))) }
                indices += [start, start + 1, start + 2, start, start + 2, start + 3]
            }
        }
        meshes.append(EarthMesh(id: meshes.count, name: "Building Box \(meshes.count + 1)", vertices: vertices, triangleIndices: indices, materialIndex: 0))
    }
}
