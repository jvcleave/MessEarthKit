internal import MessEarthAssetKit
import Foundation
import simd

/// Group whole stacks before spatial subdivision. Each tile keeps the
/// original six faces and their gutters together, without rotating the image.
enum EarthBuildingPacking
{
    static let sheetsPerLayer = 16
    private static let citySide = 512
    // At the 64 px overview, a filtered sample spans eight source pixels.
    // Reserve six more beyond the baked two-pixel border on each face.
    private static let cityGutter = 6

    struct Box
    {
        let id: Int
        let group: Int
        let mesh: EarthMesh
        let image: EarthTexture?
        let width: Int
        let height: Int

        init(index: Int, buildings: any EarthGeneratedBuildings, mapped: Bool)
        {
            let size = buildings.dimensions(index)
            id = index + 1
            group = buildings.groupID(index) ?? id
            mesh = buildings.mesh(index, mapped: mapped)
            image = nil
            width = size.width
            height = size.height
        }

        init(_ mesh: EarthMesh, material: EarthMaterial, stepped: Bool) throws
        {
            let parts = mesh.name.split(separator: " ")
            guard parts.count == (stepped ? 5 : 3), let last = parts.last, let id = Int(last), id > 0,
                  let group = stepped ? Int(parts[1]) : id,
                  mesh.name == (stepped ? "Building \(group) - Box \(id)" : "Building Box \(id)"),
                  mesh.vertices.count == 24, mesh.triangleIndices.count == 36,
                  material.baseColor == SIMD4(repeating: 1), material.isUnlit, !material.isDoubleSided, material.alphaMode == .opaque,
                  let image = material.baseColorTexture, image.wrapS == .clampToEdge, image.wrapT == .clampToEdge,
                  image.mipmapFilter == .none, !image.usesNearestMinification, !image.usesNearestMagnification,
                  max(image.width, image.height) <= citySide - 2 * cityGutter,
                  mesh.vertices.allSatisfy({ (0 ... 1).contains($0.textureCoordinate.x) && (0 ... 1).contains($0.textureCoordinate.y) })
            else { throw EarthImportError.unsupportedContent("Expected opaque, baked box meshes with the original UV sampler.") }
            self.id = id
            self.group = group
            self.mesh = mesh
            self.image = image
            width = image.width
            height = image.height
        }
    }

    struct Tile
    {
        let box: Box
        let x: Int
        let y: Int
    }

    struct Sheet
    {
        let width: Int
        let height: Int
        let gutter: Int
        let tiles: [Tile]

        func surface(id: Int, materialIndex: Int, bake: (any EarthProjectionBake)?, fallback: EarthMaterial) throws -> (mesh: EarthMesh, material: EarthMaterial)
        {
            let (mesh, pixels) = try render(id: id, materialIndex: materialIndex, bake: bake)
            guard let bake else { return (mesh, fallback) }
            let png = try EarthTextureRaster.png(pixels: pixels, outputWidth: width, outputHeight: height)
            let image = EarthTexture(encodedImage: png, mimeType: "image/png", width: width, height: height, wrapS: .clampToEdge, wrapT: .clampToEdge, usesNearestMagnification: false, usesNearestMinification: false, mipmapFilter: .none)
            let source = bake.material
            let material = EarthMaterial(name: source.name, baseColor: source.baseColor, baseColorTexture: image, metallic: source.metallic, roughness: source.roughness, isUnlit: source.isUnlit, isDoubleSided: source.isDoubleSided, alphaMode: source.alphaMode, alphaCutoff: source.alphaCutoff)
            return (mesh, material)
        }

        func render(id: Int, materialIndex: Int? = nil, bake: (any EarthProjectionBake)? = nil) throws -> (mesh: EarthMesh, pixels: Data)
        {
            var pixels = Data(repeating: 255, count: bake == nil && tiles.first?.box.image == nil ? 0 : width * height * 4)
            var vertices: [EarthVertex] = []
            var indices: [UInt32] = []
            for tile in tiles
            {
                try Task.checkCancellation()
                let mesh = tile.box.mesh
                let offset = UInt32(vertices.count)
                let origin = SIMD2(Float(tile.x), Float(tile.y))
                let dimensions = SIMD2(Float(tile.box.width), Float(tile.box.height))
                let size = SIMD2(Float(width), Float(height))
                for vertex in mesh.vertices
                {
                    let uv = (origin + dimensions * vertex.textureCoordinate) / size
                    vertices.append(EarthVertex(position: vertex.position, normal: vertex.normal, textureCoordinate: uv, color: vertex.color))
                }
                indices.append(contentsOf: mesh.triangleIndices.map { $0 + offset })
                guard let bytes = try tile.box.image?.decodedRGBA8(maximumDecodedBytes: 512 * 512 * 4) ?? bake?.pixels(id: tile.box.id - 1) else { continue }
                guard bytes.count == tile.box.width * tile.box.height * 4 else { throw EarthUSDZExportError.sourceChanged }
                pixels.withUnsafeMutableBytes
                { target in
                    bytes.withUnsafeBytes
                    { source in
                        for y in -gutter ..< tile.box.height + gutter
                        {
                            let start = min(tile.box.height - 1, max(0, y)) * tile.box.width * 4
                            let dest = ((tile.y + y) * width + tile.x) * 4
                            let end = start + tile.box.width * 4
                            target[dest ..< dest + tile.box.width * 4].copyBytes(from: source[start ..< end])
                            for i in 0 ..< gutter
                            {
                                let left = dest - (i + 1) * 4
                                let right = dest + (tile.box.width + i) * 4
                                target[left ..< left + 4].copyBytes(from: source[start ..< start + 4])
                                target[right ..< right + 4].copyBytes(from: source[end - 4 ..< end])
                            }
                        }
                    }
                }
            }
            return (EarthMesh(id: id, name: "Building Batch \(id)", vertices: vertices, triangleIndices: indices, materialIndex: materialIndex ?? (id - 1)), pixels)
        }
    }

    struct Region
    {
        let bounds: EarthAssetBounds
        let atlas: Sheet
        let pages: [Sheet]
    }

    static func regions(_ capture: EarthCapture, stepped: Bool) throws -> [Region]
    {
        let boxes = try capture.meshes.map { try Box($0, material: capture.materials[$0.materialIndex], stepped: stepped) }
        return try regions(boxes: boxes, cityPages: true)
    }

    static func regions(boxes: [Box], cityPages: Bool) throws -> [Region]
    {
        guard !boxes.isEmpty, boxes.map(\.id).sorted() == Array(1 ... boxes.count) else { throw EarthUSDZExportError.sourceChanged }
        let stacks = Dictionary(grouping: boxes, by: \.group).sorted { $0.key < $1.key }.map(\.value)
        let bounds = stacks.map
        { stack in
            var low = SIMD3<Float>(repeating: .infinity)
            var high = -low
            for box in stack
            {
                for vertex in box.mesh.vertices
                {
                    low = simd_min(low, vertex.position)
                    high = simd_max(high, vertex.position)
                }
            }
            return EarthAssetBounds(minimum: low, maximum: high)
        }

        func layout(_ indices: [Int]) throws -> (Sheet, [Sheet])?
        {
            let members = indices.flatMap { stacks[$0] }
            guard members.reduce(0, { $0 + $1.width * $1.height }) <= 2048 * 2048 else { return nil }
            let sorted = members.sorted
            { a, b in
                if a.height != b.height { return a.height > b.height }
                if a.width != b.width { return a.width > b.width }
                return a.id < b.id
            }
            guard let atlas = try sheets(sorted, side: 2048, limit: 1, gutter: 0).first else { return nil }
            if !cityPages { return (atlas, []) }
            let pages = try sheets(sorted, side: citySide, limit: 48, gutter: cityGutter)
            return pages.isEmpty ? nil : (atlas, pages)
        }

        let pieces = try EarthAssetPartition.divide(bounds) { try layout($0) != nil }
        return try pieces.map
        { piece in
            guard let (atlas, pages) = try layout(piece.indices) else { throw EarthAssetExportError.capacityExceeded }
            return Region(bounds: piece.bounds, atlas: atlas, pages: pages)
        }
    }

    /// First-fit decreasing height. Trim USDZ at the populated edges.
    /// Equal-size city slices allow the renderer to use texture arrays.
    private static func sheets(_ boxes: [Box], side: Int, limit: Int, gutter: Int) throws -> [Sheet]
    {
        struct Row
        {
            let page: Int
            let y: Int
            let height: Int
            var x: Int
        }
        var rows: [Row] = []
        var used: [Int] = []
        var pages: [[Tile]] = []
        for box in boxes
        {
            try Task.checkCancellation()
            let w = box.width + 2 * gutter
            let h = box.height + 2 * gutter
            let row: Int
            if let available = rows.firstIndex(where: { $0.height >= h && $0.x + w <= side })
            { row = available }
            else
            {
                let page = used.firstIndex(where: { $0 + h <= side }) ?? used.count
                if page == used.count
                {
                    guard pages.count < limit else { return [] }
                    pages.append([])
                    used.append(0)
                }
                row = rows.count
                rows.append(Row(page: page, y: used[page], height: h, x: 0))
                used[page] += h
            }
            let pos = rows[row]
            pages[pos.page].append(Tile(box: box, x: pos.x + gutter, y: pos.y + gutter))
            rows[row].x += w
        }
        return pages.enumerated().map
        { index, tiles in
            let width = limit == 1 ? rows.map(\.x).max() ?? side : side
            return Sheet(width: width, height: limit == 1 ? used[index] : side, gutter: gutter, tiles: tiles)
        }
    }
}
