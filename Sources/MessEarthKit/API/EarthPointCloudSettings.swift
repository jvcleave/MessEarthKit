import Foundation

/// One visible, lit mesh marker per occupied 3D sampling cell.
public struct EarthPointCloudSettings: Codable, Equatable, Sendable
{
    public enum Spacing: Int, CaseIterable, Codable, Sendable
    {
        case one = 1, two = 2, four = 4, eight = 8, sixteen = 16
    }

    public enum Shape: String, CaseIterable, Codable, Sendable
    {
        case diamond, round, cube

        // Fixed topology in the version 14 point-cloud format.
        public var vertices: Int
        {
            switch self
            {
                case .diamond: 6
                case .round: 12
                case .cube: 24
            }
        }

        public var triangles: Int
        {
            switch self
            {
                case .diamond: 8
                case .round: 20
                case .cube: 12
            }
        }
    }

    public var spacing: Spacing
    /// Width along each capture axis, independent of the sampling interval.
    public var sizeCentimeters: Int
    public var shape: Shape
    /// Omit for sampled surface colors. Otherwise use packed 0xRRGGBB.
    public var solidSRGB: UInt32?

    public init(spacing: Spacing = .four, sizeCentimeters: Int = 150, shape: Shape = .diamond, solidSRGB: UInt32? = nil)
    {
        self.spacing = spacing
        self.sizeCentimeters = sizeCentimeters
        self.shape = shape
        self.solidSRGB = solidSRGB
    }

    public func validate() throws
    {
        guard (5 ... 800).contains(sizeCentimeters), (solidSRGB ?? 0) <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
    }

    public var options: EarthExportOptions
    {
        EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: solidSRGB == nil, includeTextures: solidSRGB == nil)
    }
}
