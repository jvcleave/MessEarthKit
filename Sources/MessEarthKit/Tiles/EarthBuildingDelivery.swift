import Darwin
import Foundation
import MessUSDZArchiveKit

/// Offline comparison for the integration probe. No capture, refit or
/// replacement of a user's existing delivery is involved.
public actor EarthBuildingDelivery
{
    private let geometry: (any EarthGeometryGenerator)?

    public init(geometry: (any EarthGeometryGenerator)? = nil)
    {
        self.geometry = geometry
    }

    private struct Index: Encodable
    {
        struct Tile: Encodable
        {
            let box: Int
            let group: Int
            let x: Int
            let y: Int

            init(_ tile: EarthBuildingPacking.Tile)
            {
                box = tile.box.id
                group = tile.box.group
                x = tile.x
                y = tile.y
            }
        }

        struct Region: Encodable
        {
            let id: Int
            let usdz: [Tile]
            let city: [[Tile]]
        }

        let version: Int
        let ground: EarthBuildingGroundPlane.Record?
        let trianglesPerBox = 12
        let source: EarthUSDZExportMetadata
        let regions: [Region]
    }

    public func write(source: URL, destination: URL, ground option: EarthBuildingGround = .none) async throws -> Int
    {
        let manager = FileManager.default
        guard destination.isFileURL, !manager.fileExists(atPath: destination.path)
        else { throw EarthPreparationError.invalidDestination }
        let limits = EarthImportLimits(
            maximumSourceBytes: 512 * 1024 * 1024,
            maximumVertices: 2000000,
            maximumDecodedTextureBytes: 1024 * 1024 * 1024,
            maximumNodes: 100000
        )
        let (capture, metadata, _) = try await EarthUSDZExportReader(limits: limits).delivery(fileURL: source)
        guard metadata.buildingSettings == nil, let profile = metadata.optimization, profile.usesBuildingBoxes, profile.buildingCoverage?.usesMask == false
        else { throw EarthImportError.unsupportedContent("Choose Building Boxes or Stepped Buildings baked with Light Gray or Extend Nearest Pixel.") }
        let regions = try EarthBuildingPacking.regions(capture, stepped: profile.usesSteppedBuildings)
        let name = destination.lastPathComponent
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".buildings-\(UUID().uuidString).partial", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let ground = try await EarthBuildingGroundPlane.make(option, generator: geometry, metadata: metadata, buildingRegions: regions.count, staging: staging)
        let index = Index(
            version: ground == nil ? 1 : 2,
            ground: ground?.record,
            source: metadata,
            regions: regions.enumerated().map
            { i, region in
                Index.Region(id: i + 1, usdz: region.atlas.tiles.map(Index.Tile.init), city: region.pages.map { $0.tiles.map(Index.Tile.init) })
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(index)
        let output = staging.appendingPathComponent("output", isDirectory: true)
        try manager.createDirectory(at: output, withIntermediateDirectories: false)
        try data.write(to: output.appendingPathComponent("building-index.json"))
        try writeUSDZ(
            metadata: metadata,
            regions: regions,
            ground: ground,
            index: data,
            staging: staging,
            destination: output.appendingPathComponent(name + ".usdz")
        )
        try EarthBuildingCity(metadata: metadata, regions: regions, ground: ground).write(name: name, staging: staging, output: output)
        try Task.checkCancellation()
        guard renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0
        else { throw errno == EEXIST ? EarthPreparationError.invalidDestination : EarthPreparationError.storage }
        return regions.count
    }

    private func writeUSDZ(
        metadata: EarthUSDZExportMetadata,
        regions: [EarthBuildingPacking.Region],
        ground: EarthBuildingGroundPlane?,
        index: Data,
        staging: URL,
        destination: URL
    ) throws
    {
        var meshes: [EarthMesh] = []
        var materials: [EarthMaterial] = []
        for (ordinal, region) in regions.enumerated()
        {
            try autoreleasepool
            {
                let sheet = region.atlas
                let (mesh, pixels) = try sheet.render(id: ordinal + 1)
                let png = try EarthTextureRaster.png(pixels: pixels, outputWidth: sheet.width, outputHeight: sheet.height)
                let image = EarthTexture(
                    encodedImage: png,
                    mimeType: "image/png",
                    width: sheet.width,
                    height: sheet.height,
                    wrapS: .clampToEdge,
                    wrapT: .clampToEdge,
                    usesNearestMagnification: false,
                    usesNearestMinification: false,
                    mipmapFilter: .none
                )
                meshes.append(mesh)
                materials.append(EarthMaterial(
                    name: mesh.name,
                    baseColor: SIMD4(repeating: 1),
                    baseColorTexture: image,
                    metallic: 0,
                    roughness: 1,
                    isUnlit: true,
                    isDoubleSided: false,
                    alphaMode: .opaque,
                    alphaCutoff: 0.5
                ))
            }
        }

        if let surface = ground?.usdzSurface()
        {
            meshes.append(surface.mesh)
            materials.append(surface.material)
        }
        let geometry = staging.appendingPathComponent("model1.usdc")
        let appearance = staging.appendingPathComponent("model1.usda")
        let root = staging.appendingPathComponent("scene.usda")
        try FileManager.default.createDirectory(at: staging.appendingPathComponent("textures"), withIntermediateDirectories: false)
        var textures: [String: URL] = [:]
        _ = try EarthUSDZGeometry.write(meshes, options: metadata.options, fileURL: geometry)
        try EarthUSDZShading.write(
            meshes: meshes,
            materials: materials,
            geometryName: geometry.lastPathComponent,
            preserveGLBAttributes: true,
            options: metadata.options,
            optimization: nil,
            fileURL: appearance,
            staging: staging,
            textures: &textures
        )
        // A batched mesh has different topology from the individual-box
        // reader contract. Give the prototype its own versioned marker.
        let title = metadata.captureIdentity.map { $0.locationName + " - " + $0.detailName } ?? "Building Batches"
        let layer = """
        #usda 1.0
        (
         defaultPrim = "World"
         metersPerUnit = 1
         upAxis = "Y"
         customLayerData = {
          string title = \(try EarthUSDZShading.quoted(title))
          string author = \(try EarthUSDZShading.quoted(metadata.attributions.joined(separator: " | ")))
          string messEarthBuildingIndex = "\(index.base64EncodedString())"
         }
        )
        def Xform "World"
        {
         def Xform "Model1" (
          prepend references = @model1.usda@
         )
         {
         }
        }

        """
        try Data(layer.utf8).write(to: root)
        let members = [root, geometry, appearance].map { USDZArchiveWriter.Member(name: $0.lastPathComponent, fileURL: $0) }
            + textures.sorted { $0.key < $1.key }.map { .init(name: $0.key, fileURL: $0.value) }
        _ = try USDZArchiveWriter.write(members, to: destination)
    }
}
