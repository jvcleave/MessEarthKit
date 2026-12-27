import Foundation
import simd

public struct EarthVertex: Sendable
{
    public let position: SIMD3<Float>
    public let normal: SIMD3<Float>
    /// glTF coordinates: (0, 0) addresses the top-left of the image.
    public let textureCoordinate: SIMD2<Float>
    public let color: SIMD4<Float>

    public init(position: SIMD3<Float>, normal: SIMD3<Float>, textureCoordinate: SIMD2<Float>, color: SIMD4<Float>)
    {
        self.position = position
        self.normal = normal
        self.textureCoordinate = textureCoordinate
        self.color = color
    }
}

public struct EarthMesh: Sendable, Identifiable
{
    public let id: Int
    public let name: String
    public let vertices: [EarthVertex]
    public let triangleIndices: [UInt32]
    public let materialIndex: Int

    public init(id: Int, name: String, vertices: [EarthVertex], triangleIndices: [UInt32], materialIndex: Int)
    {
        self.id = id
        self.name = name
        self.vertices = vertices
        self.triangleIndices = triangleIndices
        self.materialIndex = materialIndex
    }
}

public enum EarthTextureWrap: Sendable
{
    case repeatTexture, mirroredRepeat, clampToEdge
}

public enum EarthMipmapFilter: Sendable
{
    case none, nearest, linear
}

public struct EarthTexture: Sendable
{
    public let encodedImage: Data
    public let mimeType: String
    public let width: Int
    public let height: Int
    public let wrapS: EarthTextureWrap
    public let wrapT: EarthTextureWrap
    public let usesNearestMagnification: Bool
    public let usesNearestMinification: Bool
    public let mipmapFilter: EarthMipmapFilter

    public init(encodedImage: Data, mimeType: String, width: Int, height: Int, wrapS: EarthTextureWrap, wrapT: EarthTextureWrap, usesNearestMagnification: Bool, usesNearestMinification: Bool, mipmapFilter: EarthMipmapFilter)
    {
        self.encodedImage = encodedImage
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.wrapS = wrapS
        self.wrapT = wrapT
        self.usesNearestMagnification = usesNearestMagnification
        self.usesNearestMinification = usesNearestMinification
        self.mipmapFilter = mipmapFilter
    }

    /// Encodes top-left, straight-alpha RGBA8 pixels on the calling worker.
    public static func encodePNG(pixels: Data, outputWidth: Int, outputHeight: Int) throws -> Data
    {
        guard outputWidth > 0, outputHeight > 0,
              outputWidth <= EarthTextureRaster.maximumDimension, outputHeight <= EarthTextureRaster.maximumDimension,
              pixels.count == outputWidth * outputHeight * 4, pixels.count <= EarthTextureRaster.maximumBytes
        else { throw EarthPreparationError.texturePixelFormatUnsupported }
        return try EarthTextureRaster.png(pixels: pixels, outputWidth: outputWidth, outputHeight: outputHeight)
    }

    /// Decodes top-left, straight-alpha RGBA8 samples without color conversion,
    /// resizing or alpha premultiplication. Call on a worker; unsupported pixel
    /// layouts fail explicitly. The byte budget covers the returned pixels.
    public func decodedRGBA8(maximumDecodedBytes: Int = 256 * 1024 * 1024) throws -> Data
    {
        do { return try EarthTextureRaster(texture: self, maximumBytes: maximumDecodedBytes).rgba8Data }
        catch EarthPreparationError.textureSubdivisionWorkingSet
        { throw EarthImportError.limitExceeded("Decoded texture bytes or dimensions.") }
        catch EarthPreparationError.texturePixelFormatUnsupported
        { throw EarthImportError.unsupportedContent("Texture pixels cannot be represented as unchanged straight-alpha RGBA8.") }
    }
}

public enum EarthAlphaMode: Sendable
{
    case opaque, mask, blend
}

public struct EarthMaterial: Sendable
{
    public let name: String
    public let baseColor: SIMD4<Float>
    public let baseColorTexture: EarthTexture?
    public let metallic: Float
    public let roughness: Float
    public let isUnlit: Bool
    public let isDoubleSided: Bool
    public let alphaMode: EarthAlphaMode
    public let alphaCutoff: Float

    public init(name: String, baseColor: SIMD4<Float>, baseColorTexture: EarthTexture?, metallic: Float, roughness: Float, isUnlit: Bool, isDoubleSided: Bool, alphaMode: EarthAlphaMode, alphaCutoff: Float)
    {
        self.name = name
        self.baseColor = baseColor
        self.baseColorTexture = baseColorTexture
        self.metallic = metallic
        self.roughness = roughness
        self.isUnlit = isUnlit
        self.isDoubleSided = isDoubleSided
        self.alphaMode = alphaMode
        self.alphaCutoff = alphaCutoff
    }
}

public struct EarthBounds: Sendable
{
    public let minimum: SIMD3<Float>
    public let maximum: SIMD3<Float>

    public var center: SIMD3<Float> { (minimum + maximum) * 0.5 }
    public var dimensions: SIMD3<Float> { maximum - minimum }
}

/// An original local source file, retained without conversion for later delivery decisions.
public struct EarthSourceFile: Sendable
{
    public let relativePath: String
    public let data: Data

    public init(relativePath: String, data: Data)
    {
        self.relativePath = relativePath
        self.data = data
    }
}

public struct EarthCapture: Sendable
{
    public let name: String
    public let meshes: [EarthMesh]
    public let materials: [EarthMaterial]
    public let bounds: EarthBounds
    public let geographicOrigin: EarthGeographicOrigin?
    public let sourceFiles: [EarthSourceFile]
    public let rootSourcePath: String
    public let attributions: [String]
    /// Non-nil for an interrupted capture. The selected source files remain
    /// usable, but do not represent the complete requested region.
    public let incompleteReason: String?
    /// Recorded preparation permission, when the artifact includes it. An
    /// optimized-copy policy permits appearance changes on subdivided textures.
    public let preparationProfile: EarthPreparationProfile?
    /// Zero-area source triangles omitted during flat-normal generation, including
    /// recorded omissions in prepared derivatives. Placements count independently.
    public let omittedDegenerateTriangleCount: Int
    /// Authored identity recorded by an explicitly named standalone export.
    public let identity: EarthCaptureIdentity?

    public var vertexCount: Int { meshes.reduce(0) { $0 + $1.vertices.count } }
    public var triangleCount: Int { meshes.reduce(0) { $0 + $1.triangleIndices.count / 3 } }
    public var sourceByteCount: Int { sourceFiles.reduce(0) { $0 + $1.data.count } }
}

public struct EarthImportLimits: Sendable
{
    public let maximumSourceBytes: Int
    public let maximumVertices: Int
    public let maximumTextureDimension: Int
    public let maximumDecodedTextureBytes: Int
    public let maximumNodes: Int

    public init(
        maximumSourceBytes: Int = 128 * 1024 * 1024,
        maximumVertices: Int = 2000000,
        maximumTextureDimension: Int = 8192,
        maximumDecodedTextureBytes: Int = 256 * 1024 * 1024,
        maximumNodes: Int = 4096
    )
    {
        self.maximumSourceBytes = maximumSourceBytes
        self.maximumVertices = maximumVertices
        self.maximumTextureDimension = maximumTextureDimension
        self.maximumDecodedTextureBytes = maximumDecodedTextureBytes
        self.maximumNodes = maximumNodes
    }
}

public enum EarthImportError: Error, LocalizedError, Sendable
{
    case invalidContent(String)
    case unsupportedContent(String)
    case limitExceeded(String)
    case inaccessibleSource(String)

    public var errorDescription: String?
    {
        switch self
        {
            case let .invalidContent(reason): "Invalid 3D content: \(reason)"
            case let .unsupportedContent(reason): "Unsupported 3D content: \(reason)"
            case let .limitExceeded(reason): "Capture limit exceeded: \(reason)"
            case let .inaccessibleSource(reason): "Cannot read source: \(reason)"
        }
    }
}
