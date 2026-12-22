import Foundation
import simd

package enum EarthBuildingGround: Sendable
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

    let face: EarthBuildingAtlas.Face
    let image: EarthTexture?
    let record: Record

    static func projection(request: EarthDownloadRequest, elevation: Float, side: Int) throws -> EarthBuildingAtlas.Face
    {
        let width = request.widthMeters, depth = request.depthMeters
        guard (1 ... 4096).contains(side), elevation.isFinite,
              width.isFinite, depth.isFinite, min(width, depth) >= 0.5, request.rotationDegrees.isFinite
        else { throw EarthImportError.invalidContent("Invalid ground dimensions, elevation or texture size.") }
        let scale = Double(side) / max(width, depth)
        let angle = request.rotationDegrees * .pi / 180
        let right = SIMD3(Float(cos(angle)), 0, Float(sin(angle)))
        let up = SIMD3<Float>(0, 1, 0)
        return EarthBuildingAtlas.Face(
            center: SIMD3(0, elevation, 0),
            normal: up,
            right: right,
            down: simd_cross(right, up),
            meters: SIMD2(Float(width), Float(depth)),
            x: 0,
            y: 0,
            width: max(1, Int((width * scale).rounded())),
            height: max(1, Int((depth * scale).rounded())),
            reach: 8
        )
    }

    static func make(
        _ option: EarthBuildingGround,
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
        let face: EarthBuildingAtlas.Face
        let image: EarthTexture?
        switch option
        {
            case .none: return nil
            case let .solid(value):
                guard value <= 0xFFFFFF else { throw EarthImportError.invalidContent("Expected a six-digit sRGB value.") }
                style = "solid"
                rgb = value
                face = try projection(request: request, elevation: elevation, side: 1)
                observed = nil
                image = nil
            case let .textured(prepared, side, extend):
                guard (256 ... 4096).contains(side) else { throw EarthImportError.invalidContent("Choose a ground texture long edge between 256 and 4096 pixels.") }
                style = extend ? "extendNearest" : "lightGray"
                rgb = nil
                face = try projection(request: request, elevation: elevation, side: side)
                let bake = EarthBuildingBake(layouts: [.init(ground: face)], staging: staging, coverage: extend ? .extendNearest : .neutral)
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
        surface(id: record.usdzMeshOrdinal + 1, low: .zero, high: SIMD2(repeating: 1), texture: image, border: 0)
    }

    /// Keep filtering continuous by borrowing texels from neighboring tiles.
    /// Emit one tile at a time so large ground textures stay within page budgets.
    func forEachCitySurface(_ emit: (Int, Surface) throws -> Void) throws
    {
        let columns = Self.tiles(face.width), rows = Self.tiles(face.height)
        if columns * rows == 1
        {
            try emit(record.cityRegionIDs[0], surface(id: 1, low: .zero, high: SIMD2(repeating: 1), texture: image, border: 0))
            return
        }
        guard let image else { throw EarthPreparationError.invalidCollection }
        let raster = try EarthTextureRaster(texture: image)
        let dimensions = SIMD2(Float(image.width), Float(image.height))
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
                    let low = SIMD2(Float(x), Float(y)) / dimensions
                    let high = SIMD2(Float(right), Float(bottom)) / dimensions
                    try emit(record.cityRegionIDs[row * columns + column], surface(id: 1, low: low, high: high, texture: tile, border: border))
                }
            }
        }
    }

    private func surface(id: Int, low: SIMD2<Float>, high: SIMD2<Float>, texture: EarthTexture?, border: Int) -> Surface
    {
        Self.surface(face: face, rgb: record.sRGB, texture: texture, id: id, low: low, high: high, border: border)
    }

    static func surface(face: EarthBuildingAtlas.Face, rgb: UInt32?, texture: EarthTexture?, id: Int = 1, low: SIMD2<Float> = .zero, high: SIMD2<Float> = SIMD2(repeating: 1), border: Int = 0) -> Surface
    {
        func linear(_ byte: UInt32) -> Float
        {
            let c = Float(byte & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let rgb = rgb ?? 0xFFFFFF
        let material = EarthMaterial(
            name: "Ground",
            baseColor: SIMD4(linear(rgb >> 16), linear(rgb >> 8), linear(rgb), 1),
            baseColorTexture: texture,
            metallic: 0,
            roughness: 1,
            isUnlit: true,
            isDoubleSided: false,
            alphaMode: .opaque,
            alphaCutoff: 0.5
        )
        let inset = SIMD2(Float(border) / Float(texture?.width ?? 1), Float(border) / Float(texture?.height ?? 1))
        let corners: [SIMD2<Float>] = [.zero, SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0)]
        let vertices = corners.map
        { corner in
            let plane = SIMD2(corner.x == 0 ? low.x : high.x, corner.y == 0 ? low.y : high.y)
            let meters = (plane - 0.5) * face.meters
            let point = face.center + face.right * meters.x + face.down * meters.y
            return EarthVertex(position: point, normal: face.normal, textureCoordinate: inset + corner * (1 - 2 * inset), color: SIMD4(repeating: 1))
        }
        let mesh = EarthMesh(id: id, name: "Ground", vertices: vertices, triangleIndices: [0, 1, 2, 0, 2, 3], materialIndex: id - 1)
        return Surface(mesh: mesh, material: material)
    }
}
