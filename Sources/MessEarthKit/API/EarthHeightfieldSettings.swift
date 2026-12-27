import Foundation

/// A lit sheet sampled in the rotated capture frame. Empty neighborhoods stay open.
public struct EarthHeightfieldSettings: Codable, Equatable, Sendable
{
    public enum Spacing: Int, CaseIterable, Codable, Sendable
    {
        case four = 4, eight = 8, sixteen = 16
    }

    public var spacing: Spacing
    /// Scale relief above the lowest sampled elevation. 100 preserves sampled heights.
    public var heightPercent: Int
    /// Packed 0xRRGGBB. Nil maps the original sampled elevations to a color ramp.
    public var solidSRGB: UInt32?

    public init(spacing: Spacing = .eight, heightPercent: Int = 100, solidSRGB: UInt32? = nil)
    {
        self.spacing = spacing
        self.heightPercent = heightPercent
        self.solidSRGB = solidSRGB
    }

    public func validate() throws
    {
        guard (0 ... 150).contains(heightPercent), (solidSRGB ?? 0) <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
    }

    public var options: EarthExportOptions
    {
        EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: solidSRGB == nil, includeTextures: solidSRGB == nil)
    }
}
