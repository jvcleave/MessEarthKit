import Foundation

public enum EarthBuildingGround: Sendable
{
    case none
    case solid(sRGB: UInt32)
    case textured(prepared: URL, longEdge: Int, extendNearest: Bool)
}

/// Flat projection in the same rotated east/south frame as the building fitter.
/// Only the source material is sampled. No source geometry enters the output.
struct EarthBuildingGroundPlane: Sendable
{
    struct Record: Encodable
    {
        let style: String
        let sRGB: UInt32?
        let observedPixels: Int?
        let width: Int
        let height: Int
        let usdzMeshOrdinal: Int
        let cityRegionIDs: [Int]
    }

    struct Surface
    {
        let mesh: EarthMesh
        let material: EarthMaterial
    }

    let face: any EarthGroundProjection
    let image: EarthTexture?
    let record: Record

    static func make(
        _ option: EarthBuildingGround,
        generator: (any EarthGeometryGenerator)?,
        metadata: EarthUSDZExportMetadata,
        buildingRegions: Int,
        staging: URL
    ) async throws -> Self?
    {
        guard let elevation = metadata.buildingGroundMeters, let request = metadata.captureIdentity?.request
        else { throw EarthUSDZExportError.sourceChanged }
        let style: String
        let rgb: UInt32?
        let observed: Int?
        let face: any EarthGroundProjection
        let image: EarthTexture?
        switch option
        {
            case .none: return nil
            case let .solid(value):
                guard value <= 0xFFFFFF else { throw EarthImportError.invalidContent("Expected a six-digit sRGB value.") }
                guard let generator else { throw EarthUSDZExportError.invalidOptions }
                style = "solid"
                rgb = value
                face = try generator.ground(request: request, elevation: elevation, longEdge: 1)
                observed = nil
                image = nil
            case let .textured(prepared, side, extend):
                guard (256 ... 4096).contains(side) else { throw EarthImportError.invalidContent("Choose a ground texture long edge between 256 and 4096 pixels.") }
                guard let generator else { throw EarthUSDZExportError.invalidOptions }
                style = extend ? "extendNearest" : "lightGray"
                rgb = nil
                face = try generator.ground(request: request, elevation: elevation, longEdge: side)
                let bake = face.bake(staging: staging, extendNearest: extend)
                let source = try await EarthPreparedCollection.open(directoryURL: prepared)
                guard source.state == .ready, source.coversEntireSource, source.sourceIdentifier == metadata.sourceIdentifier,
                      source.geographicOrigin == metadata.geographicOrigin, source.profile == metadata.sourceProfile,
                      source.modelCount == metadata.selectedModels.count
                else { throw EarthPreparationError.sourceChanged }
                if let saved = try EarthPreparedCaptureInfo.read(files: EarthAcquisitionFiles(directoryURL: prepared)),
                   saved.info.identity.request != request { throw EarthPreparationError.sourceChanged }
                var roots: [(Int, String)] = []
                var credits = Set<String>()
                var triangles = 0
                for id in metadata.selectedModels
                {
                    try Task.checkCancellation()
                    let model = try await source.importModel(id: id)
                    guard model.geographicOrigin == source.geographicOrigin, model.incompleteReason == nil,
                          let root = model.sourceFiles.first(where: { $0.relativePath == model.rootSourcePath })
                    else { throw EarthPreparationError.sourceChanged }
                    roots.append((id, EarthSourceAccess.digest(root.data)))
                    credits.formUnion(model.attributions)
                    triangles = try EarthCaptureGeometryEstimate.sum(triangles, model.triangleCount)
                    for mesh in model.meshes
                    {
                        guard model.materials.indices.contains(mesh.materialIndex) else { throw EarthPreparationError.sourceChanged }
                        try autoreleasepool { try bake.consume(mesh, material: model.materials[mesh.materialIndex]) }
                    }
                }
                guard credits == Set(metadata.attributions), triangles == metadata.sourceTriangleCount
                else { throw EarthPreparationError.sourceChanged }
                let index = try EarthAssetExporter.checkedIndex(source)
                for (id, hash) in roots
                {
                    try Task.checkCancellation()
                    // Release file buffers between models, including on large captures.
                    try autoreleasepool { try EarthAssetExporter.verifyModel(index, id: id, rootHash: hash) }
                }
                image = try bake.texture(id: 0)
                guard bake.hasSamples else { throw EarthImportError.unsupportedContent("No ground samples near street level. Choose a solid color.") }
                observed = bake.observedGroundPixels
        }
        let count = tiles(face.width) * tiles(face.height)
        let record = Record(
            style: style,
            sRGB: rgb,
            observedPixels: observed,
            width: image?.width ?? 0,
            height: image?.height ?? 0,
            usdzMeshOrdinal: buildingRegions,
            cityRegionIDs: (1 ... count).map { buildingRegions + $0 }
        )
        return Self(face: face, image: image, record: record)
    }

    private static func tiles(_ dimension: Int) -> Int { (dimension + 1023) / 1024 }

    func usdzSurface() -> Surface
    {
        Self.surface(face: face, rgb: record.sRGB, texture: image, id: record.usdzMeshOrdinal + 1)
    }

    /// Keep filtering continuous by borrowing texels from neighboring tiles.
    /// Emit one tile at a time so large ground textures stay within page budgets.
    func forEachCitySurface(_ emit: (Int, Surface) throws -> Void) throws
    {
        let columns = Self.tiles(face.width), rows = Self.tiles(face.height)
        if columns * rows == 1
        {
            try emit(record.cityRegionIDs[0], Self.surface(face: face, rgb: record.sRGB, texture: image))
            return
        }
        guard let image else { throw EarthPreparationError.invalidCollection }
        let raster = try EarthTextureRaster(texture: image)
        let border = 16
        for row in 0 ..< rows
        {
            for column in 0 ..< columns
            {
                try Task.checkCancellation()
                try autoreleasepool
                {
                    let x = column * image.width / columns, y = row * image.height / rows
                    let right = (column + 1) * image.width / columns, bottom = (row + 1) * image.height / rows
                    let tile = try raster.crop(x: x, y: y, width: right - x, height: bottom - y, gutter: border, source: image)
                    let region = SIMD4(x, y, right - x, bottom - y)
                    let surface = Self.surface(face: face, rgb: record.sRGB, texture: tile, region: region, border: border)
                    try emit(record.cityRegionIDs[row * columns + column], surface)
                }
            }
        }
    }

    static func surface(face: any EarthGroundProjection, rgb: UInt32?, texture: EarthTexture?, lit: Bool = false, id: Int = 1, region: SIMD4<Int>? = nil, border: Int = 0) -> Surface
    {
        let material = EarthMaterial(
            name: "Ground",
            baseColor: EarthUSDZBuildingSettings.linearColor(rgb ?? 0xFFFFFF),
            baseColorTexture: texture,
            metallic: 0,
            roughness: 1,
            isUnlit: !lit,
            isDoubleSided: false,
            alphaMode: .opaque,
            alphaCutoff: 0.5
        )
        let mesh = face.mesh(id: id, crop: region, border: border)
        return Surface(mesh: mesh, material: material)
    }
}
