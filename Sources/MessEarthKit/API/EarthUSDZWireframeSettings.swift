import Foundation

/// Opaque, lit beams for building outlines and heightfield grids.
public struct EarthUSDZWireframeSettings: Codable, Equatable, Sendable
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

    func validate() throws
    {
        guard Self.widths.contains(widthCentimeters), sRGB <= 0xFFFFFF else { throw EarthUSDZExportError.invalidOptions }
    }

    public var material: EarthMaterial
    {
        EarthMaterial(name: "Wireframe", baseColor: EarthUSDZBuildingSettings.linearColor(sRGB), baseColorTexture: nil, metallic: 0, roughness: 0.45, isUnlit: false, isDoubleSided: false, alphaMode: .opaque, alphaCutoff: 0.5)
    }
}
