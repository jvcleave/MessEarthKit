internal import MessEarthAssetKit
import Foundation

public enum EarthCityDelivery: Sendable
{
    case multiplePackages
    case unrestricted
}

/// A quick estimate uses prepared model counters only. A measured warning
/// arrives if the actual pages cross a limit the estimate could not predict.
public struct EarthCityAssessment: Sendable
{
    public enum Limit: Sendable
    {
        case models, regions, draws, overview, packs, page, manifest
    }

    public let modelCount: Int
    public let tileCount: Int
    public let overviewBytes: Int
    public let isEstimate: Bool
    public let limit: Limit?
    public static let overviewLimit = EarthAssetCatalog.maximumCityBaseBytes
    public static let drawLimit = 8192
    public static let packLimit = 96

    static func estimate(_ collection: EarthPreparedCollection) throws -> Self
    {
        guard collection.coversEntireSource, collection.modelCount > 0 else { throw EarthPreparationError.incompleteSource }
        let index = try EarthAssetExporter.checkedIndex(collection)
        var tiles = 0
        var geometry = 0
        var textures = 0
        try index.forEachModel
        { model in
            try Task.checkCancellation()
            let estimate = model.estimate
            tiles = try add(tiles, model.tileCount)
            geometry = try add(geometry, estimate.vertexCount, stride: EarthAssetPage.vertexStride)
            geometry = try add(geometry, estimate.indexCount, stride: 4)
            textures = try add(textures, estimate.decodedTextureBytes)
        }
        // Compaction, border locking and material splits are unknown until
        // import. Allow one 64 px image per tile and a third of input geometry.
        let overview = try add(geometry / 3, min(textures, try add(0, tiles, stride: 64 * 64 * 4)))
        let packed = try add(textures, geometry)
        let limit: Limit?
        if collection.modelCount > EarthAssetCatalog.maximumRegions { limit = .models }
        else if overview > overviewLimit { limit = .overview }
        else if tiles > drawLimit { limit = .draws }
        else if packed > packLimit * EarthAssetCatalog.maximumPackBytes { limit = .packs }
        else { limit = nil }
        return Self(modelCount: collection.modelCount, tileCount: tiles, overviewBytes: overview, isEstimate: true, limit: limit)
    }

    private static func add(_ total: Int, _ value: Int, stride: Int = 1) throws -> Int
    {
        guard value >= 0, value <= (Int.max - total) / stride else { throw EarthPreparationError.invalidCollection }
        return total + value * stride
    }
}
