internal import MessEarthAssetKit
import Foundation
import simd

/// Deliver the same fitted geometry at every city level. Only image
/// resolution varies. Both package writers verify the same page hashes.
struct EarthBuildingCity
{
    let metadata: EarthUSDZExportMetadata
    let regions: [EarthBuildingPacking.Region]
    let ground: EarthBuildingGroundPlane?

    private enum Content
    {
        case buildings(EarthBuildingPacking.Region)
        case ground(EarthBuildingGroundPlane.Surface)
    }

    /// Reuse the city catalog's page digests and the compact wrapper's
    /// embedded manifest. Only the ordered tile identities travel with it.
    private struct IndexedCity: Encodable
    {
        struct Layout: Encodable
        {
            struct Reference: Encodable
            {
                let box: Int
                let group: Int
            }

            struct Region: Encodable
            {
                let id: Int
                let city: [[Reference]]
            }

            let version = 1
            let regions: [Region]
            let groundRegionIDs: [Int]
        }

        private enum Keys: String, CodingKey { case buildingLayout }
        let manifest: EarthAssetCatalog.Manifest
        let layout: Layout

        func encode(to encoder: any Encoder) throws
        {
            try manifest.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(layout, forKey: .buildingLayout)
        }
    }

    func write(name: String, staging: URL, output: URL) throws
    {
        let manager = FileManager.default
        func folder(_ parent: URL, _ component: String) throws -> EarthAcquisitionFiles
        {
            let url = parent.appendingPathComponent(component, isDirectory: true)
            try manager.createDirectory(at: url, withIntermediateDirectories: false)
            return EarthAcquisitionFiles(directoryURL: url)
        }
        let pages = try folder(staging, "pages")
        let compactPages = try folder(staging, "compact-pages")
        var entries: [EarthAssetCatalog.Region] = []
        for (index, region) in regions.enumerated()
        {
            try Task.checkCancellation()
            try autoreleasepool
            {
                let entry = try makeRegion(id: index + 1, content: .buildings(region), pages: pages, compactPages: compactPages)
                entries.append(entry)
            }
        }
        try ground?.forEachCitySurface
        { id, surface in
            entries.append(try makeRegion(id: id, content: .ground(surface), pages: pages, compactPages: compactPages))
        }
        let origin = metadata.geographicOrigin
        let base = try EarthAssetCatalog.encode(
            sourceSHA256: metadata.sourceIdentifier,
            coversEntireSource: true,
            origin: SIMD3(origin.latitude, origin.longitude, origin.ellipsoidHeight),
            attributions: metadata.attributions,
            overviewTriangleFraction: 1,
            maximumErrorMeters: 0,
            overviewTextureDimension: 64,
            regions: entries,
            expandedCity: true
        )
        let mapped = try regions.enumerated().map
        { index, region in
            try Task.checkCancellation()
            let sheets = region.pages.map
            { sheet in
                sheet.tiles.map { IndexedCity.Layout.Reference(box: $0.box.id, group: $0.box.group) }
            }
            return IndexedCity.Layout.Region(id: index + 1, city: sheets)
        }
        let layout = IndexedCity.Layout(regions: mapped, groundRegionIDs: ground?.record.cityRegionIDs ?? [])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let manifest = try encoder.encode(IndexedCity(manifest: EarthAssetCatalog(manifestData: base).manifest, layout: layout))
        let catalog = try EarthAssetCatalog(manifestData: manifest)
        let filename = name + ".messearth"
        try EarthAssetCity.assemble(catalog, manifest: manifest, name: filename, source: pages, output: folder(output, filename))
        let compact = try folder(output, name + ".messearthcompact")
        let digest = try EarthCompactCity.assemble(manifest: manifest, name: name, source: compactPages, output: compact)
        try EarthCompactCity.verify(compact, digest: digest)
    }

    private func makeRegion(
        id: Int,
        content: Content,
        pages: EarthAcquisitionFiles,
        compactPages: EarthAcquisitionFiles
    ) throws -> EarthAssetCatalog.Region
    {
        let limit = EarthAssetCatalog.maximumPackBytes
        var overview = try EarthAssetPageWriter(regionID: id, level: .overview, maximumBytes: limit)
        var distant = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
        var medium = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
        var native = try EarthAssetPageWriter(regionID: id, level: .detail, maximumBytes: limit)
        let bounds: EarthAssetBounds
        switch content
        {
            case let .ground(surface):
                let mesh = surface.mesh
                let positions = mesh.vertices.map(\.position)
                bounds = EarthAssetBounds(minimum: positions.reduce(SIMD3(repeating: .infinity), simd_min), maximum: positions.reduce(SIMD3(repeating: -.infinity), simd_max))
                let source = try EarthAssetRegion.LevelSource(surface.material)
                try source.append(mesh, id: mesh.id, textureLimit: 64, writer: &overview)
                try source.append(mesh, id: mesh.id, textureLimit: EarthAssetCatalog.Refinement.distant.textureLimit, writer: &distant)
                try source.append(mesh, id: mesh.id, textureLimit: EarthAssetCatalog.Refinement.medium.textureLimit, writer: &medium)
                try source.append(mesh, id: mesh.id, textureLimit: EarthAssetCatalog.Refinement.native.textureLimit, writer: &native)
            case let .buildings(region):
                bounds = region.bounds
                let sampler = EarthAssetPage.Sampler(wrapS: .clamp, wrapT: .clamp, mip: .none, nearestMagnification: false, nearestMinification: false)
                for (offset, sheet) in region.pages.enumerated()
                {
                    try autoreleasepool
                    {
                        let (mesh, pixels) = try sheet.render(id: offset + 1)
                        func append(_ side: Int, to writer: inout EarthAssetPageWriter) throws
                        {
                            let image = try EarthAssetRegion.overviewImage(pixels, width: sheet.width, height: sheet.height, limit: side)
                            try writer.append(
                                meshID: mesh.id,
                                baseColor: SIMD4(repeating: 1),
                                isDoubleSided: false,
                                width: image.width,
                                height: image.height,
                                pixels: image.pixels,
                                sampler: sampler,
                                indices: mesh.triangleIndices,
                                vertexCount: mesh.vertices.count
                            )
                            { index in
                                let v = mesh.vertices[index]
                                return (v.position, v.textureCoordinate, v.color)
                            }
                        }
                        try append(64, to: &overview)
                        try append(EarthAssetCatalog.Refinement.distant.textureLimit, to: &distant)
                        try append(EarthAssetCatalog.Refinement.medium.textureLimit, to: &medium)
                        try append(EarthAssetCatalog.Refinement.native.textureLimit, to: &native)
                    }
                }
        }
        let base = try overview.finish()
        let far = try distant.finish()
        let near = try medium.finish()
        let full = try native.finish()
        let middle = EarthAssetCatalog.Intermediate(id: id, distant: far, medium: near)
        let entry = EarthAssetCatalog.Region(
            id: id,
            bounds: bounds,
            sourceSHA256: metadata.sourceIdentifier,
            overviewErrorMeters: 0,
            overview: base,
            detail: full,
            intermediate: middle
        )
        for (data, file) in [(base, entry.overview), (far, middle.distant), (near, middle.medium), (full, entry.detail)]
        {
            try Task.checkCancellation()
            try pages.write(data, to: file.name)
            // Assembly consumes each staging name. The underlying pages are immutable.
            try FileManager.default.linkItem(at: pages.checked(file.name, regularFile: true), to: compactPages.checked(file.name))
        }
        return entry
    }
}
