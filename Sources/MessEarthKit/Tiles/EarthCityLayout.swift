internal import MessEarthAssetKit
import Foundation

/// Decisions use actual encoded lengths, including the unused tail of each
/// pack. Region IDs and payloads survive a change of delivery mode.
struct EarthCityLayout
{
    struct Entry
    {
        let region: EarthAssetCatalog.Region
        let draws: Int
        let refinements: [EarthAssetCatalog.File]

        init(region: EarthAssetCatalog.Region, draws: Int, intermediate: EarthAssetCatalog.Intermediate)
        {
            self.region = region
            self.draws = draws
            refinements = [intermediate.distant, intermediate.medium, region.detail]
        }
    }

    struct Part: Encodable
    {
        let folder: String
        let manifestSHA256: String
        let bounds: EarthAssetBounds
        let regionCount: Int
    }

    struct Inventory: Encodable
    {
        let version = 1
        let sourceSHA256: String
        let origin: SIMD3<Double>
        let parts: [Part]
    }

    let sourceSHA256: String
    let origin: SIMD3<Double>
    let credits: [String]
    let coarse: EarthMeshOptimizationProfile
    let entries: [Entry]

    func manifest(_ group: [Entry], expanded: Bool) throws -> Data
    {
        try EarthAssetCatalog.encode(
            sourceSHA256: sourceSHA256,
            coversEntireSource: group.count == entries.count,
            origin: origin,
            attributions: credits,
            overviewTriangleFraction: coarse.triangleFraction,
            maximumErrorMeters: coarse.maximumErrorMeters,
            overviewTextureDimension: 64,
            regions: group.map(\.region),
            expandedCity: expanded
        )
    }

    func standardLimit(_ group: [Entry]) throws -> EarthCityAssessment.Limit?
    {
        if group.count > EarthAssetCatalog.maximumRegions { return .regions }
        var draws = 0
        var overview = 0
        var packs = 1
        var used = 0
        for entry in group
        {
            try Task.checkCancellation()
            draws += entry.draws
            if draws > EarthCityAssessment.drawLimit { return .draws }
            overview += entry.region.overview.byteCount
            if overview > EarthCityAssessment.overviewLimit { return .overview }
            if entry.region.overview.byteCount > EarthAssetCatalog.maximumCityPageBytes { return .page }
            for page in entry.refinements
            {
                if page.byteCount > EarthAssetCatalog.maximumCityPageBytes { return .page }
                if used + page.byteCount > EarthAssetCatalog.maximumPackBytes
                {
                    packs += 1
                    if packs > EarthCityAssessment.packLimit { return .packs }
                    used = 0
                }
                used += page.byteCount
            }
        }
        if try manifest(group, expanded: true).count > EarthAssetCatalog.maximumManifestBytes { return .manifest }
        return nil
    }

    func groups() throws -> [[Entry]]
    {
        let groups = try EarthAssetPartition.divide(entries.map { $0.region.bounds })
        { indices in
            // A single oversized mesh can only travel as one expanded page.
            if indices.count == 1 { return true }
            if indices.count == entries.count { return false }
            return try standardLimit(indices.map { entries[$0] }) == nil
        }
        return groups.map { piece in piece.indices.map { entries[$0] } }
    }
}
