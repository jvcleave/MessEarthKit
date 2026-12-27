import Foundation
import simd

/// Reduce the same tiled, topmost surface used for roof fitting. A grid node
/// owns the fine samples within half a spacing, including across tile seams.
struct EarthHeightfieldSurface: Sendable
{
    private enum Geometry: Sendable
    {
        case sheet(EarthMesh)
        case terraces(EarthHeightfieldTerraces)
        case grid(EarthHeightfieldWireframe)
        case contours(EarthHeightfieldContours)
    }

    private let geometry: Geometry
    let projection: EarthBuildingAtlas.Face?
    private let settings: EarthHeightfieldSettings

    var wireNodeCount: Int?
    {
        if case let .grid(grid) = geometry { return grid.positions.count }
        return nil
    }

    var contourSegmentCount: Int?
    {
        if case let .contours(lines) = geometry { return lines.count }
        return nil
    }

    var layerCount: Int
    {
        if case let .terraces(terraces) = geometry { return terraces.layerCount }
        if let count = contourSegmentCount { return 1 + (count - 1) / EarthHeightfieldContours.batch }
        return 1 + ((wireNodeCount ?? 1) - 1) / EarthHeightfieldWireframe.batch
    }

    func mesh(layer: Int = 0) throws -> EarthMesh
    {
        switch geometry
        {
            case let .sheet(mesh): mesh
            case let .terraces(terraces): try terraces.mesh(layer: layer)
            case let .grid(grid): try grid.mesh(layer: layer)
            case let .contours(lines): try lines.mesh(layer: layer)
        }
    }

    func estimate() throws -> EarthCaptureGeometryEstimate
    {
        switch geometry
        {
            case let .grid(grid): return try grid.estimate()
            case let .contours(lines): return try lines.estimate()
            case .sheet, .terraces: break
        }
        let width = projection?.width ?? (settings.solidSRGB == nil ? Self.ramp.count : 0)
        let height = projection?.height ?? 1
        var estimate = try EarthCaptureGeometryEstimate(textureBytes: width * height * 4, textureDimension: max(width, height))
        for layer in 0 ..< layerCount
        {
            let mesh = try mesh(layer: layer)
            estimate = try estimate.adding(.init(vertices: mesh.vertices.count, indices: mesh.triangleIndices.count))
        }
        return estimate
    }

    init(grid: EarthBuildingGrid, width: Int, depth: Int, step: Double, east: SIMD2<Double>, south: SIMD2<Double>, settings: EarthHeightfieldSettings) throws
    {
        try settings.validate()
        self.settings = settings
        let spacing = Double(settings.spacing.rawValue)
        let block = Int(spacing / step)
        let columns = width / block + 1, rows = depth / block + 1
        guard columns >= 2, rows >= 2 else { throw EarthUSDZExportError.requirements(["Choose a Heightfield spacing that fits both sides of the selection."]) }
        if let texture = settings.texture
        {
            // The grid spans whole intervals centered inside the selection.
            // Use those exact edges for the bake and the UVs, including at 0% relief.
            let size = texture.dimensions(columns: columns - 1, rows: rows - 1)
            projection = EarthBuildingAtlas.Face(
                center: .zero,
                normal: SIMD3(0, 1, 0),
                right: SIMD3(Float(east.x), 0, Float(east.y)),
                down: SIMD3(Float(south.x), 0, Float(south.y)),
                meters: SIMD2(Float(Double(columns - 1) * spacing), Float(Double(rows - 1) * spacing)),
                x: 0,
                y: 0,
                width: size.width,
                height: size.height,
                reach: .greatestFiniteMagnitude
            )
        }
        else { projection = nil }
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
        let slice = settings.contours != nil || settings.terraceStepMeters != nil
        let needsConnections = settings.smoothing != nil || settings.wireframe != nil
        var connections = EarthHeightfieldConnections()
        var lookup = [Int: UInt32]()
        var positions = [SIMD3<Float>](), coordinates = [SIMD2<Float>]()
        var indices = [UInt32]()
        func vertex(_ id: Int, _ height: Float) throws -> UInt32
        {
            if let index = lookup[id] { return index }
            guard let index = UInt32(exactly: positions.count) else { throw EarthUSDZExportError.requirements(["Choose a coarser Heightfield spacing for this many vertices."]) }
            let x = Double(id % columns) - Double(columns - 1) / 2
            let z = Double(id / columns) - Double(rows - 1) / 2
            let p = (east * x + south * z) * spacing
            positions.append(SIMD3(Float(p.x), height, Float(p.y)))
            lookup[id] = index
            if needsConnections { connections.addNode() }
            if settings.texture != nil
            {
                coordinates.append(SIMD2(Float(id % columns) / Float(columns - 1), Float(id / columns) / Float(rows - 1)))
            }
            return index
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
            if needsConnections { connections.addCell(a, b, c, d) }
            if settings.wireframe != nil { continue }
            if abs(h0 - h3) < abs(h1 - h2)
            {
                indices.append(contentsOf: [a, c, d, a, d, b])
            }
            else
            {
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        guard !positions.isEmpty else { throw empty }
        // Keep the original topology, elevation datum and projection. Filtering
        // changes only Y. Slice or scale after filtering, never between passes.
        if let smoothing = settings.smoothing
        {
            heights.removeAll()
            lookup.removeAll()
            try connections.smooth(&positions, strength: smoothing)
            if settings.wireframe == nil { connections = .init() }
        }
        if !slice
        {
            let ramp = settings.wireframe == nil && settings.texture == nil
            if ramp { coordinates.reserveCapacity(positions.count) }
            for i in positions.indices
            {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let height = positions[i].y
                if ramp { coordinates.append(Self.rampUV(high > low ? (height - low) / (high - low) : 0)) }
                if settings.heightPercent != 100
                {
                    let y = low + (height - low) * (Float(settings.heightPercent) / 100)
                    guard y.isFinite else { throw EarthUSDZExportError.sourceChanged }
                    positions[i].y = y
                }
            }
        }
        if let wire = settings.wireframe
        {
            geometry = .grid(EarthHeightfieldWireframe(positions: positions, connections: connections, east: east, south: south, widthCentimeters: wire.widthCentimeters))
            return
        }
        if let contours = settings.contours
        {
            geometry = .contours(try EarthHeightfieldContours(positions: positions, indices: indices, minimum: low, heightPercent: settings.heightPercent, style: contours))
            return
        }
        if let step = settings.terraceStepMeters
        {
            geometry = .terraces(try EarthHeightfieldTerraces(
                positions: positions,
                indices: indices,
                coordinates: coordinates,
                minimum: low,
                maximum: high,
                step: step,
                heightPercent: settings.heightPercent
            ))
            return
        }
        var normals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for i in stride(from: 0, to: indices.count, by: 3)
        {
            if i.isMultiple(of: 3072) { try Task.checkCancellation() }
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            normals[a] += n
            normals[b] += n
            normals[c] += n
        }
        var vertices = [EarthVertex]()
        vertices.reserveCapacity(positions.count)
        for i in positions.indices
        {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            let normal = simd_normalize(normals[i])
            let uv = coordinates[i]
            guard normal.y > 0, uv.x.isFinite, uv.y.isFinite else { throw EarthUSDZExportError.sourceChanged }
            vertices.append(EarthVertex(position: positions[i], normal: normal, textureCoordinate: uv, color: SIMD4(repeating: 1)))
        }
        geometry = .sheet(EarthMesh(id: 0, name: "Heightfield", vertices: vertices, triangleIndices: indices, materialIndex: 0))
    }

    func makeBake(staging: URL) -> EarthBuildingBake?
    {
        guard let projection, let texture = settings.texture else { return nil }
        return EarthBuildingBake(layouts: [.init(overhead: projection, surface: .heightfield)], staging: staging, coverage: texture.extendNearest ? .extendNearest : .neutral)
    }

    func contourSampler() throws -> EarthContourColors?
    {
        guard case let .contours(lines) = geometry, let style = settings.contours else { return nil }
        return try lines.sampler(spacing: settings.spacing.rawValue, style: style)
    }

    func material(bake: EarthBuildingBake?) throws -> EarthMaterial
    {
        if let lines = settings.lines { return lines.material }
        var texture: EarthTexture?
        if settings.texture != nil
        {
            guard let bake else { throw EarthUSDZExportError.invalidOptions }
            texture = try bake.texture(id: 0)
            guard bake.hasSamples else { throw EarthUSDZExportError.requirements(["No visible colors projected onto the heightfield. Try Height Gradient or Solid."]) }
        }
        else if settings.solidSRGB == nil
        {
            let png = try EarthTextureRaster.png(pixels: Self.ramp.withUnsafeBytes { Data($0) }, outputWidth: Self.ramp.count, outputHeight: 1)
            texture = EarthTexture(encodedImage: png, mimeType: "image/png", width: Self.ramp.count, height: 1, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
        }
        let name = settings.texture != nil ? "Textured Heightfield" : texture == nil ? "Solid" : "Height Gradient"
        return EarthMaterial(name: name, baseColor: EarthUSDZBuildingSettings.linearColor(settings.solidSRGB ?? 0xFFFFFF), baseColorTexture: texture, metallic: 0, roughness: 0.85, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    }

    static func rampUV(_ fraction: Float) -> SIMD2<Float>
    {
        SIMD2((0.5 + fraction * Float(ramp.count - 1)) / Float(ramp.count), 0.5)
    }

    private static let ramp: [SIMD4<UInt8>] = [
        SIMD4(25, 57, 95, 255), SIMD4(29, 137, 158, 255), SIMD4(103, 201, 166, 255), SIMD4(239, 210, 124, 255), SIMD4(255, 247, 221, 255),
    ]
}
