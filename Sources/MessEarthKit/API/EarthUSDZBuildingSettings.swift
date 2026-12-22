/// Optional delivery choices for Building Boxes and Stepped Buildings.
public struct EarthUSDZBuildingSettings: Codable, Equatable, Sendable
{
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

    public init(spatialBatches: Bool = false, ground: Ground = .none)
    {
        self.spatialBatches = spatialBatches
        self.ground = ground
    }

    public func validate() throws
    {
        switch ground
        {
            case .none: break
            case let .solid(rgb): guard rgb <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
            case let .textured(side, _): guard Self.textureSizes.contains(side) else { throw EarthUSDZExportError.invalidOptions }
        }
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

/// Order within a batch follows the contiguous 12-triangle runs of boxes.
public struct EarthUSDZBoxReference: Codable, Sendable
{
    public let box: Int
    public let group: Int
}
