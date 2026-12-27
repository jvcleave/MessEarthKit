import Foundation
import simd

/// Keep a representative on the captured surface. Averaging positions across
/// intersecting walls or opposite sides of a bridge would put points in air.
final class EarthPointCloud
{
    private struct Candidate
    {
        let position: SIMD3<Double>
        let distance: Double
        let rgb: SIMD3<Float>
    }

    private let grid: EarthSurfaceGrid
    private let settings: EarthPointCloudSettings
    private var cells: [EarthSurfaceGrid.Key: Candidate] = [:]
    private let capacity = Int(ProcessInfo.processInfo.physicalMemory / 8 / 384)

    init(request: EarthDownloadRequest, settings: EarthPointCloudSettings) throws
    {
        try settings.validate()
        self.settings = settings
        grid = EarthSurfaceGrid(request: request, size: settings.spacing.rawValue, wholeCells: false)
    }

    func consume(_ mesh: EarthMesh, material: EarthMaterial) throws
    {
        try grid.consume(mesh, material: material, sampled: settings.solidSRGB == nil)
        { key, position, rgb, _ in
            let center = SIMD3<Double>(key) + 0.5
            let distance = simd_distance_squared(position, center)
            let color = SIMD3<Float>(rgb)
            if let old = cells[key]
            {
                if old.distance < distance { return }
                if distance == old.distance
                {
                    let p = old.position, c = old.rgb
                    if (p.x, p.y, p.z, c.x, c.y, c.z) <= (position.x, position.y, position.z, color.x, color.y, color.z) { return }
                }
            }
            cells[key] = Candidate(position: position, distance: distance, rgb: color)
            guard cells.count <= capacity
            else
            { throw EarthUSDZExportError.requirements(["Point Cloud exceeds available working memory. Increase sample spacing or select a smaller area."]) }
        }
    }

    func finish() throws -> EarthPointSurface
    {
        guard !cells.isEmpty else { throw EarthUSDZExportError.requirements(["No captured surfaces intersect this point cloud."]) }
        var points: [EarthPointSurface.Point] = []
        points.reserveCapacity(cells.count)
        try Task.checkCancellation()
        let keys = cells.keys.sorted { ($0.z, $0.x, $0.y) < ($1.z, $1.x, $1.y) }
        for (i, key) in keys.enumerated()
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard let value = cells[key] else { throw EarthUSDZExportError.sourceChanged }
            let p = grid.axes * ((value.position - grid.extent / 2) * grid.size)
            let rgb = value.rgb
            let color = SIMD4<UInt8>(EarthBuildingBake.encode(rgb.x), EarthBuildingBake.encode(rgb.y), EarthBuildingBake.encode(rgb.z), 255)
            points.append(.init(center: SIMD3<Float>(p), color: color))
        }
        return EarthPointSurface(points: points, axes: grid.axes, settings: settings)
    }
}
