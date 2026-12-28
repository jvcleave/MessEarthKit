import Foundation

/// A lit continuous or terraced sheet, grid or set of contour lines sampled in the rotated capture frame. Empty neighborhoods stay open.
public struct EarthHeightfieldSettings: Codable, Equatable, Sendable
{
    public enum Spacing: Int, CaseIterable, Codable, Sendable
    {
        case four = 4, eight = 8, sixteen = 16
    }

    /// Diffuse heights along edges of complete grid cells before generating any appearance.
    public enum Smoothing: String, CaseIterable, Codable, Sendable
    {
        case light, medium, strong

        public var passes: Int
        {
            switch self
            {
                case .light: 1
                case .medium: 4
                case .strong: 16
            }
        }
    }

    /// A color image of the capture, independent of vertical scale.
    public struct Texture: Codable, Equatable, Sendable
    {
        public enum Projection: String, CaseIterable, Codable, Sendable
        {
            /// Use the highest visible surface in each column.
            case overhead
            /// Match nearby surfaces at the smoothed sheet elevation before scaling.
            case surface3D
        }

        public static let sizes = [256, 512, 1024, 2048, 4096]
        public var longEdge: Int
        public var extendNearest: Bool
        public var projection: Projection

        public init(longEdge: Int = 2048, extendNearest: Bool = true, projection: Projection = .overhead)
        {
            self.longEdge = longEdge
            self.extendNearest = extendNearest
            self.projection = projection
        }

        private enum CodingKeys: String, CodingKey { case longEdge, extendNearest, projection }

        public init(from decoder: Decoder) throws
        {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            longEdge = try values.decode(Int.self, forKey: .longEdge)
            extendNearest = try values.decode(Bool.self, forKey: .extendNearest)
            projection = values.contains(.projection) ? try values.decode(Projection.self, forKey: .projection) : .overhead
        }

        public func encode(to encoder: Encoder) throws
        {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(longEdge, forKey: .longEdge)
            try values.encode(extendNearest, forKey: .extendNearest)
            if projection != .overhead { try values.encode(projection, forKey: .projection) }
        }

        public func dimensions(columns: Int, rows: Int) -> (width: Int, height: Int)
        {
            let scale = Double(longEdge) / Double(max(columns, rows))
            return (max(1, Int((Double(columns) * scale).rounded())), max(1, Int((Double(rows) * scale).rounded())))
        }
    }

    /// Sample original capture surfaces at line elevations. The line color
    /// fills uncovered joints when extension is off or a run has no samples.
    public struct SurfaceColors: Codable, Equatable, Sendable
    {
        public var extendNearest: Bool

        public init(extendNearest: Bool = true)
        {
            self.extendNearest = extendNearest
        }
    }

    /// Trace multiples of the interval in original local meters, then scale the relief.
    public struct Contours: Codable, Equatable, Sendable
    {
        public static let intervals = [1, 2, 5, 10, 20, 50]
        public var intervalMeters: Int
        public var line: EarthUSDZWireframeSettings
        public var surfaceColors: SurfaceColors?

        public init(intervalMeters: Int = 10, line: EarthUSDZWireframeSettings = .init(), surfaceColors: SurfaceColors? = nil)
        {
            self.intervalMeters = intervalMeters
            self.line = line
            self.surfaceColors = surfaceColors
        }
    }

    /// Vertical spacing before relief scaling. Omit for a continuous surface.
    public static let terraceSteps = [1, 2, 5, 10, 20, 50]
    public var terraceStepMeters: Int?
    /// Omit to keep the original median samples.
    public var smoothing: Smoothing?
    public var spacing: Spacing
    /// Scale relief above the lowest sampled elevation. 100 preserves sampled heights.
    public var heightPercent: Int
    /// Packed 0xRRGGBB. Omit all appearance settings for the elevation ramp.
    public var solidSRGB: UInt32?
    public var texture: Texture?
    /// Joined rows and columns. Width is measured in plan and thickness vertically.
    public var wireframe: EarthUSDZWireframeSettings?
    /// Optional surface samples on grid beams. The wireframe sRGB color
    /// becomes the fallback when a sample is missing.
    public var wireframeColors: SurfaceColors?
    public var contours: Contours?

    public var lineColors: SurfaceColors? { wireframeColors ?? contours?.surfaceColors }

    public init(spacing: Spacing = .eight, heightPercent: Int = 100, solidSRGB: UInt32? = nil, texture: Texture? = nil, wireframe: EarthUSDZWireframeSettings? = nil, wireframeColors: SurfaceColors? = nil, contours: Contours? = nil, terraceStepMeters: Int? = nil, smoothing: Smoothing? = nil)
    {
        self.spacing = spacing
        self.heightPercent = heightPercent
        self.solidSRGB = solidSRGB
        self.texture = texture
        self.wireframe = wireframe
        self.wireframeColors = wireframeColors
        self.contours = contours
        self.terraceStepMeters = terraceStepMeters
        self.smoothing = smoothing
    }

    public func validate() throws
    {
        guard wireframeColors == nil || wireframe != nil else { throw EarthUSDZExportError.invalidOptions }
        if let terraceStepMeters
        {
            guard lines == nil, Self.terraceSteps.contains(terraceStepMeters) else { throw EarthUSDZExportError.invalidOptions }
        }
        if let contours
        {
            guard solidSRGB == nil, texture == nil, wireframe == nil, Contours.intervals.contains(contours.intervalMeters)
            else { throw EarthUSDZExportError.invalidOptions }
            try contours.line.validate()
        }
        if let wireframe
        {
            guard solidSRGB == nil, texture == nil else { throw EarthUSDZExportError.invalidOptions }
            try wireframe.validate()
        }
        if let texture
        {
            guard solidSRGB == nil, Texture.sizes.contains(texture.longEdge),
                  terraceStepMeters == nil || texture.projection == .overhead else { throw EarthUSDZExportError.invalidOptions }
        }
        guard (0 ... 150).contains(heightPercent), (solidSRGB ?? 0) <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
    }

    var formatVersion: Int
    {
        if texture?.projection == .surface3D { return 18 }
        if wireframeColors != nil { return 17 }
        if contours?.surfaceColors != nil { return 15 }
        if smoothing != nil { return 13 }
        if terraceStepMeters != nil { return 12 }
        if contours != nil { return 11 }
        if wireframe != nil { return 10 }
        return texture == nil ? 8 : 9
    }

    public var lines: EarthUSDZWireframeSettings? { contours?.line ?? wireframe }

    public var options: EarthExportOptions
    {
        let mapped = lineColors != nil || (solidSRGB == nil && lines == nil)
        return EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: mapped, includeTextures: mapped)
    }
}
