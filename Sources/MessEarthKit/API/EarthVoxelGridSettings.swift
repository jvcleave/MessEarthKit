import Foundation

/// An opaque surface approximation. The grid follows the requested horizontal axes.
public struct EarthVoxelGridSettings: Codable, Equatable, Sendable
{
    public enum Size: Int, CaseIterable, Codable, Sendable
    {
        case one = 1, two = 2, four = 4, eight = 8, sixteen = 16
    }

    public enum Appearance: String, Codable, Sendable
    {
        case sampledColors, clay
    }

    public let size: Size
    public let appearance: Appearance

    public init(size: Size = .four, appearance: Appearance = .sampledColors)
    {
        self.size = size
        self.appearance = appearance
    }

    public var options: EarthExportOptions
    {
        let sampled = appearance == .sampledColors
        return EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: sampled, includeTextures: sampled)
    }
}
