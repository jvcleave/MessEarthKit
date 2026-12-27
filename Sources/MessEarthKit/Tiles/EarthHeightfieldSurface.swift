import Foundation
import simd

/// Reduce the same tiled, topmost surface used for roof fitting. A grid node
/// owns the fine samples within half a spacing, including across tile seams.
struct EarthHeightfieldSurface: Sendable
{
    let mesh: EarthMesh
    let material: EarthMaterial

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        let size = material.baseColorTexture?.width ?? 0
        return try EarthCaptureGeometryEstimate(vertices: mesh.vertices.count, indices: mesh.triangleIndices.count, textureBytes: size * 4, textureDimension: size)
    }

    init(grid: EarthBuildingGrid, width: Int, depth: Int, step: Double, east: SIMD2<Double>, south: SIMD2<Double>, settings: EarthHeightfieldSettings) throws
    {
        try settings.validate()
        let spacing = Double(settings.spacing.rawValue)
        let block = Int(spacing / step)
        let columns = width / block + 1, rows = depth / block + 1
        guard columns >= 2, rows >= 2 else { throw EarthUSDZExportError.requirements(["Choose a Heightfield spacing that fits both sides of the selection."]) }
        let xOffset = (block - width % block) / 2, zOffset = (block - depth % block) / 2
        var heights = [Int: Float]()
        var samples = [Float]()
        samples.reserveCapacity(block * block)
        let side = EarthBuildingGrid.side
        // Visit only occupied tiles. Fetch neighboring pieces of the same
        // median window before committing a sample, even with a one-tile cache.
        for key in grid.keys
        {
            try Task.checkCancellation()
            let origin = grid.origin(key)
            let lastX = min(width, origin.x + side) - 1
            let lastZ = min(depth, origin.y + side) - 1
            for row in (origin.y + zOffset) / block ... (lastZ + zOffset) / block
            {
                try Task.checkCancellation()
                let top = row * block - zOffset
                for column in (origin.x + xOffset) / block ... (lastX + xOffset) / block
                {
                    let id = row * columns + column
                    if heights[id] != nil { continue }
                    let left = column * block - xOffset
                    samples.removeAll(keepingCapacity: true)
                    let bottom = min(depth, top + block), right = min(width, left + block)
                    var z = max(0, top)
                    while z < bottom
                    {
                        let nextZ = min(bottom, (z / side + 1) * side)
                        var x = max(0, left)
                        while x < right
                        {
                            let nextX = min(right, (x / side + 1) * side)
                            if let tile = try grid.existing(grid.key(x: x, y: z))
                            {
                                for y in z ..< nextZ
                                {
                                    let first = EarthBuildingGrid.index(x: x, y: y)
                                    for h in tile.heights[first ..< first + (nextX - x)] where h.isFinite { samples.append(h) }
                                }
                            }
                            x = nextX
                        }
                        z = nextZ
                    }
                    guard !samples.isEmpty else { continue }
                    samples.sort()
                    let middle = samples.count / 2
                    heights[id] = samples.count.isMultiple(of: 2) ? samples[middle - 1] * 0.5 + samples[middle] * 0.5 : samples[middle]
                }
            }
        }

        let empty = EarthUSDZExportError.requirements(["No complete Heightfield cells. Try a smaller spacing or a different area."])
        guard let low = heights.values.min(), let high = heights.values.max() else { throw empty }
        var lookup = [Int: UInt32]()
        var positions = [SIMD3<Float>](), normals = [SIMD3<Float>](), coordinates = [Float]()
        var indices = [UInt32]()
        func vertex(_ id: Int, _ height: Float) throws -> UInt32
        {
            if let index = lookup[id] { return index }
            guard let index = UInt32(exactly: positions.count) else { throw EarthUSDZExportError.requirements(["Choose a coarser Heightfield spacing for this many vertices."]) }
            let x = Double(id % columns) - Double(columns - 1) / 2
            let z = Double(id / columns) - Double(rows - 1) / 2
            let p = (east * x + south * z) * spacing
            let y = settings.heightPercent == 100 ? height : low + (height - low) * (Float(settings.heightPercent) / 100)
            guard y.isFinite else { throw EarthUSDZExportError.sourceChanged }
            positions.append(SIMD3(Float(p.x), y, Float(p.y)))
            normals.append(.zero)
            coordinates.append(high > low ? (height - low) / (high - low) : 0)
            lookup[id] = index
            return index
        }
        func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32)
        {
            let p = positions[Int(a)]
            let n = simd_cross(positions[Int(b)] - p, positions[Int(c)] - p)
            normals[Int(a)] += n
            normals[Int(b)] += n
            normals[Int(c)] += n
            indices.append(contentsOf: [a, b, c])
        }
        // Use the gentler diagonal, with consistent upward winding and shared
        // area-weighted normals. Omit whole quads at missing grid nodes.
        for (ordinal, id) in heights.keys.sorted().enumerated()
        {
            if ordinal.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard id % columns < columns - 1,
                  let h0 = heights[id], let h1 = heights[id + 1],
                  let h2 = heights[id + columns], let h3 = heights[id + columns + 1] else { continue }
            let a = try vertex(id, h0), b = try vertex(id + 1, h1)
            let c = try vertex(id + columns, h2), d = try vertex(id + columns + 1, h3)
            if abs(h0 - h3) < abs(h1 - h2)
            {
                triangle(a, c, d)
                triangle(a, d, b)
            }
            else
            {
                triangle(a, c, b)
                triangle(b, c, d)
            }
        }
        guard !indices.isEmpty else { throw empty }
        var vertices = [EarthVertex]()
        vertices.reserveCapacity(positions.count)
        for i in positions.indices
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let normal = simd_normalize(normals[i])
            guard normal.y > 0, coordinates[i].isFinite else { throw EarthUSDZExportError.sourceChanged }
            let uv = SIMD2<Float>((0.5 + coordinates[i] * Float(Self.ramp.count - 1)) / Float(Self.ramp.count), 0.5)
            vertices.append(EarthVertex(position: positions[i], normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
        }
        mesh = EarthMesh(id: 0, name: "Heightfield", vertices: vertices, triangleIndices: indices, materialIndex: 0)
        var texture: EarthTexture?
        if settings.solidSRGB == nil
        {
            let png = try EarthTextureRaster.png(pixels: Self.ramp.withUnsafeBytes { Data($0) }, outputWidth: Self.ramp.count, outputHeight: 1)
            texture = EarthTexture(encodedImage: png, mimeType: "image/png", width: Self.ramp.count, height: 1, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
        }
        material = EarthMaterial(name: texture == nil ? "Solid" : "Height Gradient", baseColor: EarthUSDZBuildingSettings.linearColor(settings.solidSRGB ?? 0xFFFFFF), baseColorTexture: texture, metallic: 0, roughness: 0.85, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    }

    private static let ramp: [SIMD4<UInt8>] = [
        SIMD4(25, 57, 95, 255), SIMD4(29, 137, 158, 255), SIMD4(103, 201, 166, 255), SIMD4(239, 210, 124, 255), SIMD4(255, 247, 221, 255),
    ]
}
