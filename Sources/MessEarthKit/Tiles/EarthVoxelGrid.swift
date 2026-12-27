import Foundation
import simd

/// Accumulate area-weighted colors before culling interior faces.
final class EarthVoxelGrid
{
    typealias Key = SIMD3<Int32>
    private let settings: EarthVoxelGridSettings
    private let grid: EarthSurfaceGrid
    var axes: simd_double3x3 { grid.axes }
    var extent: SIMD3<Double> { grid.extent }
    private(set) var accumulated: [Key: SIMD4<Double>] = [:]
    // Account for the hash table, sorted output and growth during rehash.
    private let capacity = Int(ProcessInfo.processInfo.physicalMemory / 8 / 256)

    init(request: EarthDownloadRequest, settings: EarthVoxelGridSettings) throws
    {
        if case let .solid(rgb) = settings.appearance, rgb > 0xFFFFFF { throw EarthUSDZExportError.invalidOptions }
        self.settings = settings
        grid = EarthSurfaceGrid(request: request, size: settings.size.rawValue, wholeCells: true)
        guard extent.x >= 1, extent.z >= 1
        else
        { throw EarthUSDZExportError.requirements(["Choose a voxel size that fits both sides of the selection."]) }
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    {
        try grid.consume(mesh, material: material, sampled: settings.appearance == .sampledColors)
        { key, _, rgb, area in
            accumulated[key, default: .zero] += SIMD4(rgb, 1) * area
            guard accumulated.count <= capacity
            else { throw EarthUSDZExportError.requirements(["Voxel Grid exceeds available working memory. Choose larger voxels or a smaller area."]) }
        }
    }

    static let directions: [Key] = [Key(1, 0, 0), Key(-1, 0, 0), Key(0, 1, 0), Key(0, -1, 0), Key(0, 0, 1), Key(0, 0, -1)]

    func finish() throws -> EarthVoxelSurface
    {
        var cells: [EarthVoxelSurface.Cell] = []
        var faces = 0
        for (index, pair) in accumulated.enumerated()
        {
            if index.isMultiple(of: 4096) { try Task.checkCancellation() }
            var mask: UInt8 = 0
            for (side, offset) in Self.directions.enumerated() where accumulated[pair.key &+ offset] == nil { mask |= 1 << side }
            if mask == 0 { continue }
            faces += mask.nonzeroBitCount
            let color = SIMD4<Float>(pair.value / pair.value.w)
            let rgb = SIMD4<UInt8>(EarthBuildingBake.encode(color.x), EarthBuildingBake.encode(color.y), EarthBuildingBake.encode(color.z), 255)
            cells.append(.init(key: pair.key, mask: mask, color: rgb))
        }
        guard !cells.isEmpty else { throw EarthUSDZExportError.requirements(["No captured surfaces intersect this voxel grid."]) }
        cells.sort { ($0.key.z, $0.key.x, $0.key.y) < ($1.key.z, $1.key.x, $1.key.y) }
        return EarthVoxelSurface(cells: cells, faces: faces, axes: axes, extent: extent, settings: settings)
    }
}
