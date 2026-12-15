import Foundation
import MessEarthKit

/// Delivery choices share channel settings and keep optimization explicit.
enum EarthExportFormat: String, Codable, CaseIterable, Identifiable, Sendable
{
    case usdz = "USDZ"
    case optimizedUSDZ = "Optimized USDZ"
    case glb = "GLB"
    case optimizedGLB = "Optimized GLB"

    static let defaultOptions = EarthExportOptions(includeNormals: false, includeVertexColors: false)

    var id: Self { self }
    var isGLB: Bool { self == .glb || self == .optimizedGLB }
    var isOptimized: Bool { self == .optimizedGLB || self == .optimizedUSDZ }
    var supportsVertexColors: Bool
    {
        if #available(macOS 26, *) { return true }
        return isGLB
    }

    func deliveryOptions(_ requested: EarthExportOptions) -> EarthExportOptions
    {
        var options = requested
        if !supportsVertexColors { options.includeVertexColors = false }
        return options
    }

    var fileExtension: String { isGLB ? "glb" : "usdz" }
}

struct EarthExportOptimizationSettings: Codable, Equatable, Sendable
{
    var triangleFraction = 0.5
    var maximumErrorMeters = 0.1
    var maximumTextureDimension: Int?

    static func geometryErrorMeters(_ text: String, locale: Locale = .current) -> Double?
    {
        let number = text.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard number.allSatisfy({ "0123456789.+-eE".contains($0) }),
              let value = Double(number), value >= 0, Float(value).isFinite else { return nil }
        return value
    }

    func meshProfile() throws -> EarthMeshOptimizationProfile
    { try EarthMeshOptimizationProfile(triangleFraction: Float(triangleFraction), maximumErrorMeters: Float(maximumErrorMeters)) }

    func profile() throws -> EarthUSDZOptimizationProfile
    {
        try EarthUSDZOptimizationProfile(triangleFraction: Float(triangleFraction), maximumErrorMeters: Float(maximumErrorMeters), maximumTextureDimension: maximumTextureDimension)
    }
}
