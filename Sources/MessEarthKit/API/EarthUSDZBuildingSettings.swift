import Foundation

/// Optional delivery choices for Building Boxes and Stepped Buildings.
public struct EarthUSDZBuildingSettings: Codable, Equatable, Sendable
{
    /// Lit square beams inset from the fitted bounds. Narrow tiers limit width to one third of the shortest side.
    public struct Wireframe: Codable, Equatable, Sendable
    {
        public static let widths = 5 ... 200
        public var widthCentimeters: Int
        /// Packed 0xRRGGBB in sRGB.
        public var sRGB: UInt32

        public init(widthCentimeters: Int = 25, sRGB: UInt32 = 0xFFFFFF)
        {
            self.widthCentimeters = widthCentimeters
            self.sRGB = sRGB
        }

        var material: EarthMaterial
        {
            EarthMaterial(name: "Wireframe", baseColor: EarthUSDZBuildingSettings.linearColor(sRGB), baseColorTexture: nil, metallic: 0, roughness: 0.45, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
        }
    }

    public enum Ground: Codable, Equatable, Sendable
    {
        case none
        /// Packed 0xRRGGBB in sRGB.
        case solid(sRGB: UInt32)
        case textured(longEdge: Int, extendNearest: Bool)
    }

    public static let textureSizes = [256, 512, 1024, 2048, 4096]
    public var spatialBatches: Bool
    public var ground: Ground
    public var wireframe: Wireframe?

    public init(spatialBatches: Bool = false, ground: Ground = .none, wireframe: Wireframe? = nil)
    {
        self.spatialBatches = spatialBatches
        self.ground = ground
        self.wireframe = wireframe
    }

    public func validate() throws
    {
        if let wireframe
        {
            guard Wireframe.widths.contains(wireframe.widthCentimeters), wireframe.sRGB <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
        }
        switch ground
        {
            case .none: break
            case let .solid(rgb): guard rgb <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
            case let .textured(side, _): guard Self.textureSizes.contains(side) else { throw EarthUSDZExportError.invalidOptions }
        }
    }

    func supports(_ profile: EarthUSDZOptimizationProfile?) -> Bool
    {
        profile?.usesBuildingBoxes == true && (wireframe == nil || profile == .buildingBoxes || profile == .steppedBuildings)
    }

    static func linearColor(_ rgb: UInt32) -> SIMD4<Float>
    {
        func linear(_ byte: UInt32) -> Float
        {
            let c = Float(byte & 255) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return SIMD4(linear(rgb >> 16), linear(rgb >> 8), linear(rgb), 1)
    }

    var textureSize: Int?
    {
        if case let .textured(side, _) = ground { return side }
        return nil
    }

    var groundOptions: EarthExportOptions
    {
        EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: textureSize != nil, includeTextures: textureSize != nil)
    }
}

/// Order within a batch follows the contiguous triangle runs of boxes (12 solid, 144 wireframe).
public struct EarthUSDZBoxReference: Codable, Sendable
{
    public let box: Int
    public let group: Int
}
