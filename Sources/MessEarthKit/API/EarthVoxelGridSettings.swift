import Foundation

/// An opaque surface approximation. The grid follows the requested horizontal axes.
public struct EarthVoxelGridSettings: Codable, Equatable, Sendable
{
    public enum Size: Int, CaseIterable, Codable, Sendable
    {
        case one = 1, two = 2, four = 4, eight = 8, sixteen = 16
    }

    public enum Appearance: RawRepresentable, Codable, Equatable, Sendable
    {
        case sampledColors
        /// Opaque, packed 0xRRGGBB in sRGB.
        case solid(sRGB: UInt32)
        /// Preserve the original linear base color in existing files and jobs.
        case clay

        public init?(rawValue: String)
        {
            switch rawValue
            {
                case "sampledColors": self = .sampledColors
                case "clay": self = .clay
                default:
                    let digits = rawValue.dropFirst(6)
                    guard rawValue.hasPrefix("solid_"), digits.utf8.count == 6,
                          digits.allSatisfy(\.isHexDigit), let rgb = UInt32(digits, radix: 16) else { return nil }
                    self = .solid(sRGB: rgb)
            }
        }

        public var rawValue: String
        {
            switch self
            {
                case .sampledColors: "sampledColors"
                case .clay: "clay"
                case let .solid(rgb): String(format: "solid_%06X", rgb)
            }
        }

        public var baseColor: SIMD4<Float>
        {
            switch self
            {
                case .sampledColors: SIMD4(repeating: 1)
                case .clay: SIMD4(0.78, 0.71, 0.62, 1)
                case let .solid(rgb): EarthUSDZBuildingSettings.linearColor(rgb)
            }
        }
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
