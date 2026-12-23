internal import MessEarthAssetKit
import Foundation
import simd

/// Independent closed boundaries let neighboring pages switch levels in
/// either order. Faces between occupied cells inside the page are omitted.
struct EarthVoxelRegion
{
    typealias Key = EarthVoxelGrid.Key
    private let grid: EarthVoxelGrid
    private let cells: [Key]
    private let settings: EarthVoxelGridSettings
    private let low: Key
    private let high: Key
    let bounds: EarthAssetBounds

    init(grid: EarthVoxelGrid, cells: [Key], settings: EarthVoxelGridSettings)
    {
        self.grid = grid
        self.cells = cells
        self.settings = settings
        var low = cells[0], high = low
        var minimum = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = -minimum
        let size = Double(settings.size.rawValue)
        for cell in cells
        {
            low = simd_min(low, cell)
            high = simd_max(high, cell)
            for offset in Self.corners
            {
                let point = Self.position(cell &+ offset, grid, size)
                minimum = simd_min(minimum, point)
                maximum = simd_max(maximum, point)
            }
        }
        self.low = low
        self.high = high &+ 1
        bounds = EarthAssetBounds(minimum: minimum, maximum: maximum)
    }

    private static func position(_ key: Key, _ grid: EarthVoxelGrid, _ size: Double) -> SIMD3<Float>
    {
        SIMD3<Float>(grid.axes * ((SIMD3<Double>(key) - grid.extent / 2) * size))
    }

    // Only yaw rotates the grid, so four horizontal corners can cover
    // both vertical extrema as well.
    private static let corners: [Key] = [.zero, Key(1, 0, 0), Key(0, 1, 1), Key(1, 1, 1)]

    private struct Axis
    {
        let start: Int32
        let cuts: [Int32]
        let bins: [Int32]

        init(_ low: Int32, _ high: Int32, _ step: Int32, refine: Set<Int32> = [])
        {
            start = low
            var cuts = [low], bins: [Int32] = []
            for i in low ..< high
            {
                if i != low, i.isMultiple(of: step) || refine.contains(i) { cuts.append(i) }
                bins.append(Int32(cuts.count - 1))
            }
            cuts.append(high)
            self.cuts = cuts
            self.bins = bins
        }

        func bin(_ index: Int32) -> Int32 { bins[Int(index - start)] }
    }

    func page(id: Int, stride step: Int32) throws -> (bytes: Data, faces: Int)
    {
        try Task.checkCancellation()
        let size = Double(settings.size.rawValue)
        var x = Axis(low.x, high.x, step), z = Axis(low.z, high.z, step)
        let y = Axis(low.y, high.y, step)
        // A rotated coarse corner may project beyond the native world bounds.
        // Bisect only the affected rows and columns. Every level
        // must attain exactly the native extrema for the v4 page reader.
        if step > 1, grid.axes.columns.0.z != 0
        {
            var refineX: Set<Int32> = [], refineZ: Set<Int32> = []
            while true
            {
                var seen = Set<SIMD2<Int32>>()
                var subdivided = false
                for cell in cells
                {
                    let i = Int(x.bin(cell.x)), k = Int(z.bin(cell.z))
                    guard seen.insert(SIMD2(Int32(i), Int32(k))).inserted else { continue }
                    for offset in Self.corners
                    {
                        let corner = Key(x.cuts[i + Int(offset.x)], cell.y, z.cuts[k + Int(offset.z)])
                        let p = Self.position(corner, grid, size)
                        if p.x < bounds.minimum.x || p.x > bounds.maximum.x || p.z < bounds.minimum.z || p.z > bounds.maximum.z
                        {
                            if x.cuts[i + 1] - x.cuts[i] > 1
                            {
                                refineX.insert(x.cuts[i] + (x.cuts[i + 1] - x.cuts[i]) / 2)
                                subdivided = true
                            }
                            if z.cuts[k + 1] - z.cuts[k] > 1
                            {
                                refineZ.insert(z.cuts[k] + (z.cuts[k + 1] - z.cuts[k]) / 2)
                                subdivided = true
                            }
                            break
                        }
                    }
                }
                if !subdivided { break }
                x = Axis(low.x, high.x, step, refine: refineX)
                z = Axis(low.z, high.z, step, refine: refineZ)
            }
        }
        var values: [Key: SIMD4<Double>] = [:]
        var keys: [Key] = []
        for cell in cells
        {
            let bin = Key(x.bin(cell.x), y.bin(cell.y), z.bin(cell.z))
            if values[bin] == nil { keys.append(bin) }
            guard let sample = grid.accumulated[cell] else { throw EarthAssetExportError.invalidDelivery }
            values[bin, default: .zero] += sample
        }
        var vertices: [(SIMD3<Float>, SIMD4<Float>)] = []
        var indices: [UInt32] = []
        let sampled = settings.appearance == .sampledColors
        for (index, key) in keys.enumerated()
        {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard let sum = values[key], sum.w > 0 else { throw EarthAssetExportError.invalidDelivery }
            let color = sampled ? simd_clamp(SIMD4<Float>(sum / sum.w), .zero, SIMD4(repeating: 1)) : SIMD4<Float>(repeating: 1)
            for (side, direction) in EarthVoxelGrid.directions.enumerated() where values[key &+ direction] == nil
            {
                let axis = side / 2
                var origin = key
                if side.isMultiple(of: 2) { origin[axis] += 1 }
                var u = Key.zero, v = Key.zero
                u[(axis + 1) % 3] = 1
                v[(axis + 2) % 3] = 1
                if !side.isMultiple(of: 2) { swap(&u, &v) }
                let offset = UInt32(vertices.count)
                for corner in [origin, origin &+ u, origin &+ u &+ v, origin &+ v]
                {
                    let point = Key(x.cuts[Int(corner.x)], y.cuts[Int(corner.y)], z.cuts[Int(corner.z)])
                    vertices.append((Self.position(point, grid, size), color))
                }
                indices.append(contentsOf: [offset, offset + 1, offset + 2, offset, offset + 2, offset + 3])
            }
        }
        var writer = try EarthAssetPageWriter(regionID: id, level: step == 8 ? .overview : .detail, maximumBytes: EarthAssetCatalog.maximumPackBytes)
        try writer.append(
            meshID: id,
            baseColor: sampled ? SIMD4(repeating: 1) : SIMD4(0.78, 0.71, 0.62, 1),
            isDoubleSided: false,
            width: 0,
            height: 0,
            pixels: Data(),
            sampler: nil,
            indices: indices,
            vertexCount: vertices.count
        )
        { i in (vertices[i].0, .zero, vertices[i].1) }
        return try (writer.finish(), indices.count / 6)
    }
}
