import Foundation

/// An explicit permission for a new optimized delivery; sources are immutable.
public struct EarthUSDZOptimizationProfile: Codable, Equatable, Sendable
{
    /// Fixed untextured profile. Ordinary mesh reduction settings do not apply.
    public static let buildingBoxes = Self(geometry: .buildingBoxesV1)
    /// Six independent UV islands per box, with no image files.
    public static let uvMappedBuildingBoxes = Self(geometry: .uvMappedBuildingBoxesV1)
    /// Project prepared surface colors onto the fitted walls and roof.
    public static let texturedBuildingBoxes = Self(geometry: .texturedBuildingBoxesV1)
    /// Stretch the nearest captured pixel across gaps on the same face.
    public static let extendedBuildingBoxes = Self(geometry: .extendedBuildingBoxesV1)
    /// Cut out all unobserved pixels, including the underside.
    public static let transparentBuildingBoxes = Self(geometry: .transparentBuildingBoxesV1)
    /// Fill small enclosed gaps before cutting out the remaining unobserved pixels.
    public static let transparentBuildingBoxesFillingSmallHoles = Self(geometry: .transparentBuildingBoxesFillingSmallHolesV1)

    /// Retain distinct roof levels as supported tiers within each building group.
    public static let steppedBuildings = Self(geometry: .steppedBuildingsV1)
    public static let uvMappedSteppedBuildings = Self(geometry: .uvMappedSteppedBuildingsV1)
    public static let texturedSteppedBuildings = Self(geometry: .texturedSteppedBuildingsV1)
    public static let extendedSteppedBuildings = Self(geometry: .extendedSteppedBuildingsV1)
    public static let transparentSteppedBuildings = Self(geometry: .transparentSteppedBuildingsV1)
    public static let transparentSteppedBuildingsFillingSmallHoles = Self(geometry: .transparentSteppedBuildingsFillingSmallHolesV1)

    public var usesSteppedBuildings: Bool
    {
        switch geometry
        {
            case .steppedBuildingsV1, .uvMappedSteppedBuildingsV1, .texturedSteppedBuildingsV1,
                 .extendedSteppedBuildingsV1, .transparentSteppedBuildingsV1, .transparentSteppedBuildingsFillingSmallHolesV1: true
            default: false
        }
    }

    /// One vertically extruded outline per connected roof mass.
    public static let extrudedFootprints = Self(geometry: .extrudedFootprintsV1)
    public static let uvMappedExtrudedFootprints = Self(geometry: .uvMappedExtrudedFootprintsV1)
    public static let texturedExtrudedFootprints = Self(geometry: .texturedExtrudedFootprintsV1)
    public static let extendedExtrudedFootprints = Self(geometry: .extendedExtrudedFootprintsV1)
    public static let transparentExtrudedFootprints = Self(geometry: .transparentExtrudedFootprintsV1)
    public static let transparentExtrudedFootprintsFillingSmallHoles = Self(geometry: .transparentExtrudedFootprintsFillingSmallHolesV1)

    public var usesExtrudedFootprints: Bool
    {
        switch geometry
        {
            case .extrudedFootprintsV1, .uvMappedExtrudedFootprintsV1, .texturedExtrudedFootprintsV1,
                 .extendedExtrudedFootprintsV1, .transparentExtrudedFootprintsV1, .transparentExtrudedFootprintsFillingSmallHolesV1: true
            default: false
        }
    }

    public enum BuildingCoverage: Sendable
    {
        case neutral, extendNearest, transparent, fillSmallHoles

        public var usesMask: Bool { self == .transparent || self == .fillSmallHoles }
    }

    var buildingCoverage: BuildingCoverage?
    {
        switch geometry
        {
            case .texturedBuildingBoxesV1, .texturedSteppedBuildingsV1, .texturedExtrudedFootprintsV1: .neutral
            case .extendedBuildingBoxesV1, .extendedSteppedBuildingsV1, .extendedExtrudedFootprintsV1: .extendNearest
            case .transparentBuildingBoxesV1, .transparentSteppedBuildingsV1, .transparentExtrudedFootprintsV1: .transparent
            case .transparentBuildingBoxesFillingSmallHolesV1, .transparentSteppedBuildingsFillingSmallHolesV1, .transparentExtrudedFootprintsFillingSmallHolesV1: .fillSmallHoles
            default: nil
        }
    }

    public var usesBuildingBoxes: Bool { geometry != nil && !usesExtrudedFootprints }
    var usesBuildingGeometry: Bool { geometry != nil }
    public var buildingOptions: EarthExportOptions?
    {
        guard let geometry else { return nil }
        return EarthExportOptions(includeVertexColors: false, includeTextureCoordinates: geometry != .buildingBoxesV1 && geometry != .steppedBuildingsV1 && geometry != .extrudedFootprintsV1, includeTextures: buildingCoverage != nil)
    }

    private enum Geometry: String, Codable
    {
        case steppedBuildingsV1, uvMappedSteppedBuildingsV1, texturedSteppedBuildingsV1
        case extrudedFootprintsV1, uvMappedExtrudedFootprintsV1, texturedExtrudedFootprintsV1
        case extendedSteppedBuildingsV1, transparentSteppedBuildingsV1, transparentSteppedBuildingsFillingSmallHolesV1
        case extendedExtrudedFootprintsV1, transparentExtrudedFootprintsV1, transparentExtrudedFootprintsFillingSmallHolesV1
        case buildingBoxesV1, uvMappedBuildingBoxesV1, texturedBuildingBoxesV1
        case extendedBuildingBoxesV1, transparentBuildingBoxesV1, transparentBuildingBoxesFillingSmallHolesV1
    }

    public let voxelGrid: EarthVoxelGridSettings?
    public let heightfield: EarthHeightfieldSettings?
    public let pointCloud: EarthPointCloudSettings?

    public init(pointCloud: EarthPointCloudSettings)
    {
        self.pointCloud = pointCloud
        heightfield = nil
        voxelGrid = nil
        geometry = nil
        triangleFraction = 1
        maximumErrorMeters = 0
        maximumTextureDimension = nil
    }

    public init(heightfield: EarthHeightfieldSettings)
    {
        pointCloud = nil
        self.heightfield = heightfield
        voxelGrid = nil
        geometry = nil
        triangleFraction = 1
        maximumErrorMeters = 0
        maximumTextureDimension = nil
    }

    public init(voxelGrid: EarthVoxelGridSettings)
    {
        pointCloud = nil
        heightfield = nil
        self.voxelGrid = voxelGrid
        geometry = nil
        triangleFraction = 1
        maximumErrorMeters = 0
        maximumTextureDimension = nil
    }

    /// Generated surfaces that can share identical corners without changing any face.
    public func supportsCompactGeometry(buildingSettings: EarthUSDZBuildingSettings? = nil) -> Bool
    {
        if let buildingSettings
        { return buildingSettings.wireframe != nil && buildingSettings.supports(self) }
        if let heightfield
        {
            if let contours = heightfield.contours { return contours.surfaceColors == nil }
            return heightfield.terraceStepMeters != nil
        }
        if case .solid = voxelGrid?.appearance { return true }
        return false
    }

    private let geometry: Geometry?
    public let triangleFraction: Float
    public let maximumErrorMeters: Float
    public let maximumTextureDimension: Int?

    private init(geometry: Geometry)
    {
        pointCloud = nil
        heightfield = nil
        voxelGrid = nil
        self.geometry = geometry
        triangleFraction = 1
        maximumErrorMeters = 0
        maximumTextureDimension = nil
    }

    public init(triangleFraction: Float = 0.5, maximumErrorMeters: Float = 0.1, maximumTextureDimension: Int? = nil) throws
    {
        guard triangleFraction.isFinite, triangleFraction > 0, triangleFraction <= 1,
              maximumErrorMeters.isFinite, maximumErrorMeters >= 0,
              maximumTextureDimension == nil || (1 ... 16384).contains(maximumTextureDimension!)
        else { throw EarthUSDZExportError.invalidOptions }
        pointCloud = nil
        heightfield = nil
        voxelGrid = nil
        geometry = nil
        self.triangleFraction = triangleFraction
        self.maximumErrorMeters = maximumErrorMeters
        self.maximumTextureDimension = maximumTextureDimension
    }

    private enum CodingKeys: String, CodingKey { case triangleFraction, maximumErrorMeters, maximumTextureDimension, geometry, voxelGrid, heightfield, pointCloud }

    public func encode(to encoder: any Encoder) throws
    {
        var value = encoder.container(keyedBy: CodingKeys.self)
        if let pointCloud
        {
            try pointCloud.validate()
            try value.encode(pointCloud, forKey: .pointCloud)
            return
        }
        if let heightfield
        {
            try heightfield.validate()
            try value.encode(heightfield, forKey: .heightfield)
            return
        }
        if let voxelGrid
        {
            try value.encode(voxelGrid, forKey: .voxelGrid)
            return
        }
        if let geometry
        {
            try value.encode(geometry, forKey: .geometry)
            return
        }
        try value.encode(triangleFraction, forKey: .triangleFraction)
        try value.encode(maximumErrorMeters, forKey: .maximumErrorMeters)
        try value.encodeIfPresent(maximumTextureDimension, forKey: .maximumTextureDimension)
    }

    public init(from decoder: any Decoder) throws
    {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        if value.contains(.pointCloud)
        {
            guard value.allKeys.count == 1 else { throw EarthUSDZExportError.invalidOptions }
            let cloud = try value.decode(EarthPointCloudSettings.self, forKey: .pointCloud)
            try cloud.validate()
            self.init(pointCloud: cloud)
            return
        }
        if value.contains(.heightfield)
        {
            guard value.allKeys.count == 1 else { throw EarthUSDZExportError.invalidOptions }
            let field = try value.decode(EarthHeightfieldSettings.self, forKey: .heightfield)
            try field.validate()
            self.init(heightfield: field)
            return
        }
        if value.contains(.voxelGrid)
        {
            guard value.allKeys.count == 1 else { throw EarthUSDZExportError.invalidOptions }
            self.init(voxelGrid: try value.decode(EarthVoxelGridSettings.self, forKey: .voxelGrid))
            return
        }
        if value.contains(.geometry)
        {
            guard value.allKeys.count == 1 else { throw EarthUSDZExportError.invalidOptions }
            self.init(geometry: try value.decode(Geometry.self, forKey: .geometry))
            return
        }
        try self.init(triangleFraction: value.decode(Float.self, forKey: .triangleFraction), maximumErrorMeters: value.decode(Float.self, forKey: .maximumErrorMeters), maximumTextureDimension: value.decodeIfPresent(Int.self, forKey: .maximumTextureDimension))
    }
}

public enum EarthUSDZExportError: Error, Equatable, LocalizedError, Sendable
{
    case invalidOptions, invalidDestination, sourceChanged, storage, optimization
    case unsupportedAppearance(String)
    case requirements([String])

    public var errorDescription: String?
    {
        switch self
        {
            case .invalidOptions: "Choose valid USDZ channel and optimization settings."
            case .invalidDestination: "Choose a new .usdz file outside the prepared collection. Existing files are retained."
            case .sourceChanged: "The prepared selection changed. Check the export again."
            case .storage: "The USDZ could not be written. Source models are retained."
            case .optimization: EarthMeshOptimizationError.failed.errorDescription
            case let .unsupportedAppearance(reason): "USDZ cannot preserve this appearance: " + reason
            case let .requirements(issues): "USDZ export requirements: " + issues.joined(separator: " ")
        }
    }
}

public struct EarthUSDZExportResult: Sendable
{
    public let fileURL: URL
    public let byteCount: Int
    public let sourceVertexCount: Int
    public let sourceTriangleCount: Int
    public let vertexCount: Int
    public let triangleCount: Int
    public let textureCount: Int
    public let compactGeometry: Bool
    public let maximumErrorMeters: Float
    public let optimization: EarthUSDZOptimizationProfile?
}
