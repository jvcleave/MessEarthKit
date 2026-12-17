internal import MessEarthAssetKit
import Foundation

/// Build one region at a time. Only an explicit optimized overview can reduce both levels.
struct EarthAssetRegion
{
    let overview: Data
    let detail: Data
    let errorMeters: Float
    let detailCounts: EarthAssetPageCounts
    let overviewCounts: EarthAssetPageCounts

    init(
        meshes: [EarthMesh],
        materials: [EarthMaterial],
        indices: [Int],
        modelID: Int,
        id: Int,
        profile: EarthMeshOptimizationProfile,
        textureDimension: Int,
        overviewBudget: Int,
        detailBudget: Int,
        optimizedOverview: EarthAssetOverviewProfile?,
        meshErrors: [Float]
    ) throws
    {
        var full = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: detailBudget)
        var coarse = try EarthAssetPageWriter(regionID: id, level: .overview, maximumBytes: overviewBudget)
        var maximumError: Float = 0
        var fullCounts = EarthAssetPageCounts()
        var coarseCounts = EarthAssetPageCounts()
        for index in indices
        {
            try Task.checkCancellation()
            guard meshes.indices.contains(index) else { throw EarthPreparationError.sourceChanged }
            let mesh = meshes[index]
            guard materials.indices.contains(mesh.materialIndex) else { throw EarthPreparationError.invalidCollection }
            let material = materials[mesh.materialIndex]
            guard material.isUnlit, material.alphaMode == .opaque
            else { throw EarthAssetExportError.unsupportedMaterial(modelID: modelID, meshID: mesh.id) }
            let texture = material.baseColorTexture
            let sampler = texture.map(Self.sampler)
            let width = texture?.width ?? 0
            let height = texture?.height ?? 0
            let pixels = try texture?.decodedRGBA8(maximumDecodedBytes: EarthAssetCatalog.maximumPageBytes) ?? Data()
            let reduced: EarthMesh
            if let optimizedOverview
            {
                let detail = try Self.overviewImage(pixels, width: width, height: height, limit: optimizedOverview.detailTextureDimension)
                try Self.append(mesh, material: material, sampler: sampler, pixels: detail.pixels, width: detail.width, height: detail.height, writer: &full)
                fullCounts.add(mesh, width: detail.width, height: detail.height, mipmaps: sampler.map { $0.mip != .none } ?? false)
                reduced = mesh
                maximumError = max(maximumError, meshErrors[index])
            }
            else
            {
                try Self.append(mesh, material: material, sampler: sampler, pixels: pixels, width: width, height: height, writer: &full)
                fullCounts.add(mesh, width: width, height: height, mipmaps: sampler.map { $0.mip != .none } ?? false)
                let result = try EarthMeshOptimization.optimize(
                    mesh,
                    material: material,
                    options: EarthExportOptions(includeNormals: false),
                    profile: profile
                )
                reduced = result.mesh
                maximumError = max(maximumError, result.error)
            }
            let image = try Self.overviewImage(pixels, width: width, height: height, limit: textureDimension)
            coarseCounts.add(reduced, width: image.width, height: image.height, mipmaps: sampler.map { $0.mip != .none } ?? false)
            try Self.append(
                reduced,
                material: material,
                sampler: sampler,
                pixels: image.pixels,
                width: image.width,
                height: image.height,
                writer: &coarse
            )
        }
        overview = try coarse.finish()
        detail = try full.finish()
        errorMeters = maximumError
        detailCounts = fullCounts
        overviewCounts = coarseCounts
    }

    static func appendLevel(
        _ mesh: EarthMesh,
        id: Int,
        material: EarthMaterial,
        textureLimit: Int,
        writer: inout EarthAssetPageWriter
    ) throws
    {
        try LevelSource(material).append(mesh, id: id, textureLimit: textureLimit, writer: &writer)
    }

    /// Keep the original pixels for just one draw. Every level samples them directly.
    struct LevelSource
    {
        private let material: EarthMaterial
        private let pixels: Data
        private let sampler: EarthAssetPage.Sampler?

        init(_ material: EarthMaterial) throws
        {
            self.material = material
            let texture = material.baseColorTexture
            pixels = try texture?.decodedRGBA8(maximumDecodedBytes: EarthAssetCatalog.maximumPageBytes) ?? Data()
            sampler = texture.map(EarthAssetRegion.sampler)
        }

        func append(_ mesh: EarthMesh, id: Int, textureLimit: Int, writer: inout EarthAssetPageWriter) throws
        {
            let texture = material.baseColorTexture
            let image = try overviewImage(pixels, width: texture?.width ?? 0, height: texture?.height ?? 0, limit: textureLimit)
            try EarthAssetRegion.append(
                mesh,
                id: id,
                material: material,
                sampler: sampler,
                pixels: image.pixels,
                width: image.width,
                height: image.height,
                writer: &writer
            )
        }
    }

    private static func append(
        _ mesh: EarthMesh,
        id: Int? = nil,
        material: EarthMaterial,
        sampler: EarthAssetPage.Sampler?,
        pixels: Data,
        width: Int,
        height: Int,
        writer: inout EarthAssetPageWriter
    ) throws
    {
        try writer.append(
            meshID: id ?? mesh.id,
            baseColor: material.baseColor,
            isDoubleSided: material.isDoubleSided,
            width: width,
            height: height,
            pixels: pixels,
            sampler: sampler,
            indices: mesh.triangleIndices,
            vertexCount: mesh.vertices.count
        )
        { index in
            let vertex = mesh.vertices[index]
            return (vertex.position, vertex.textureCoordinate, vertex.color)
        }
    }

    private static func sampler(_ texture: EarthTexture) -> EarthAssetPage.Sampler
    {
        func wrap(_ mode: EarthTextureWrap) -> EarthAssetPage.Sampler.Wrap
        {
            switch mode
            {
                case .repeatTexture: .repeatTexture
                case .mirroredRepeat: .mirroredRepeat
                case .clampToEdge: .clamp
            }
        }
        let filter: EarthAssetPage.Sampler.Mip = switch texture.mipmapFilter
        {
            case .none: .none
            case .nearest: .nearest
            case .linear: .linear
        }
        return EarthAssetPage.Sampler(
            wrapS: wrap(texture.wrapS),
            wrapT: wrap(texture.wrapT),
            mip: filter,
            nearestMagnification: texture.usesNearestMagnification,
            nearestMinification: texture.usesNearestMinification
        )
    }

    static func imageSize(width: Int, height: Int, limit: Int) -> (Int, Int)
    {
        let side = max(width, height)
        guard side > limit else { return (width, height) }
        return (max(1, (width * limit + side / 2) / side), max(1, (height * limit + side / 2) / side))
    }

    /// Partition source texels into non-overlapping boxes in top-left row order.
    /// The explicit overview profile averages encoded bytes, including odd edges.
    private static func overviewImage(
        _ pixels: Data,
        width: Int,
        height: Int,
        limit: Int
    ) throws -> (pixels: Data, width: Int, height: Int)
    {
        let (columns, rows) = imageSize(width: width, height: height, limit: limit)
        guard columns != width || rows != height else { return (pixels, width, height) }
        var output = Data(count: columns * rows * 4)
        try pixels.withUnsafeBytes
        { (input: UnsafeRawBufferPointer) in
            try output.withUnsafeMutableBytes
            { (result: UnsafeMutableRawBufferPointer) in
                for y in 0 ..< rows
                {
                    let ys = y * height / rows ..< (y + 1) * height / rows
                    for x in 0 ..< columns
                    {
                        if x.isMultiple(of: 64) { try Task.checkCancellation() }
                        let xs = x * width / columns ..< (x + 1) * width / columns
                        let count = xs.count * ys.count
                        var sums = SIMD4<Int>(repeating: count / 2)
                        for sy in ys
                        {
                            if sy.isMultiple(of: 256) { try Task.checkCancellation() }
                            for sx in xs
                            {
                                let offset = (sy * width + sx) * 4
                                for c in 0 ..< 4 { sums[c] += Int(input[offset + c]) }
                            }
                        }
                        for c in 0 ..< 4 { result[(y * columns + x) * 4 + c] = UInt8(sums[c] / count) }
                    }
                }
            }
        }
        return (output, columns, rows)
    }
}
