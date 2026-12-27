import Foundation

/// A lit sheet sampled in the rotated capture frame. Empty neighborhoods stay open.
public struct EarthHeightfieldSettings: Codable, Equatable, Sendable
{
    public enum Spacing: Int, CaseIterable, Codable, Sendable
    {
        case four = 4, eight = 8, sixteen = 16
    }

    /// An overhead image of the visible capture, independent of vertical scale.
    public struct Texture: Codable, Equatable, Sendable
    {
        public static let sizes = [256, 512, 1024, 2048, 4096]
        public var longEdge: Int
        public var extendNearest: Bool

        public init(longEdge: Int = 2048, extendNearest: Bool = true)
        {
            self.longEdge = longEdge
            self.extendNearest = extendNearest
        }

        func dimensions(columns: Int, rows: Int) -> (width: Int, height: Int)
        {
            let scale = Double(longEdge) / Double(max(columns, rows))
            return (max(1, Int((Double(columns) * scale).rounded())), max(1, Int((Double(rows) * scale).rounded())))
        }
    }

    public var spacing: Spacing
    /// Scale relief above the lowest sampled elevation. 100 preserves sampled heights.
    public var heightPercent: Int
    /// Packed 0xRRGGBB. Omit both color and texture for the elevation ramp.
    public var solidSRGB: UInt32?
    public var texture: Texture?

    public init(spacing: Spacing = .eight, heightPercent: Int = 100, solidSRGB: UInt32? = nil, texture: Texture? = nil)
    {
        self.spacing = spacing
        self.heightPercent = heightPercent
        self.solidSRGB = solidSRGB
        self.texture = texture
    }

    public func validate() throws
    {
        if let texture
        {
            guard solidSRGB == nil, Texture.sizes.contains(texture.longEdge) else { throw EarthUSDZExportError.invalidOptions }
        }
        guard (0 ... 150).contains(heightPercent), (solidSRGB ?? 0) <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
    }

    public var options: EarthExportOptions
    {
        EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: solidSRGB == nil, includeTextures: solidSRGB == nil)
    }
}
