internal import MessEarthAssetKit
import Darwin
import Foundation

/// Partition exactly once, before simplification. Each reduced surface
/// starts from the same compact native vertices, indices and material.
struct EarthAssetCity
{
    let collection: EarthPreparedCollection
    let maximumJobs: Int
    var voxels: EarthVoxelCity? = nil

    func export(
        directoryURL: URL,
        delivery requested: EarthCityDelivery?,
        chooseLargeCity: (@Sendable (EarthCityAssessment) async throws -> EarthCityDelivery)?,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void
    ) async throws -> URL
    {
        try Task.checkCancellation()
        let estimate = try EarthCityAssessment.estimate(collection)
        var delivery = requested
        if delivery == nil, estimate.limit != nil, let chooseLargeCity
        { delivery = try await chooseLargeCity(estimate) }
        try Task.checkCancellation()

        func destination(_ delivery: EarthCityDelivery?) throws -> URL
        {
            let split = delivery == .multiplePackages
            guard directoryURL.isFileURL, directoryURL.pathExtension.lowercased() == "messearth" else { throw EarthPreparationError.invalidDestination }
            guard split else { return try EarthAssetExporter.destination(directoryURL, source: collection.directoryURL, partitioned: false) }
            let stem = directoryURL.deletingPathExtension().lastPathComponent
            // Auto names can contain decimal coordinates. The fixed suffix
            // identifies a folder even if Foundation sees a path extension.
            let folder = directoryURL.deletingLastPathComponent().appendingPathComponent(stem + " Parts", isDirectory: true)
            return try EarthAssetExporter.checkedDestination(folder, source: collection.directoryURL)
        }
        var destinationURL = try destination(delivery)
        return try await publish(beside: destinationURL, progress: progress)
        { layout, files, staging in
            let entries = layout.entries
            if delivery == nil, let reason = try layout.standardLimit(entries)
            {
                guard let chooseLargeCity else { throw EarthAssetExportError.capacityExceeded }
                delivery = try await chooseLargeCity(EarthCityAssessment(
                    modelCount: collection.modelCount,
                    tileCount: estimate.tileCount,
                    overviewBytes: entries.reduce(0) { $0 + $1.region.overview.byteCount },
                    isEstimate: false,
                    limit: reason
                ))
                try Task.checkCancellation()
                destinationURL = try destination(delivery)
            }
            let split = delivery == .multiplePackages
            let groups = try split ? layout.groups() : [entries]
            var parts: [EarthCityLayout.Part] = []
            for (index, group) in groups.enumerated()
            {
                try Task.checkCancellation()
                let name = split ? String(format: "Area-%04d.messearth", index + 1) : destinationURL.lastPathComponent
                let folder = split ? staging.appendingPathComponent(name, isDirectory: true) : staging
                if split { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
                let manifest = try layout.manifest(group, expanded: delivery != nil)
                let catalog = try EarthAssetCatalog(manifestData: manifest)
                try Self.assemble(catalog, manifest: manifest, name: name, source: files, output: EarthAcquisitionFiles(directoryURL: folder))
                parts.append(.init(folder: name, manifestSHA256: catalog.sha256, bounds: catalog.bounds, regionCount: group.count))
            }
            if split
            {
                let inventory = EarthCityLayout.Inventory(sourceSHA256: layout.sourceSHA256, origin: layout.origin, parts: parts)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                try EarthAcquisitionFiles(directoryURL: staging).write(encoder.encode(inventory), to: "collection.json")
            }
            return destinationURL
        }
    }

    /// Both city formats use identical model jobs, source checks and atomic
    /// publication. A late layout decision may change the final filename.
    func publish(
        beside destination: URL,
        maximumRegions: Int = Int.max,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void,
        assemblePages: (EarthCityLayout, EarthAcquisitionFiles, URL) async throws -> URL
    ) async throws -> URL
    {
        guard voxels != nil || collection.modelCount <= maximumRegions else { throw EarthAssetExportError.capacityExceeded }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".earth-\(UUID().uuidString).partial")
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var published = false
        defer { if !published { try? manager.removeItem(at: staging) } }
        let scratch = staging.appendingPathComponent(".pages", isDirectory: true)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: false)
        let files = EarthAcquisitionFiles(directoryURL: scratch)
        let (layout, sources) = try await makePages(files, maximumRegions: maximumRegions, progress: progress)
        let destinationURL = try await assemblePages(layout, files, staging)
        try manager.removeItem(at: scratch)
        let current = try EarthAssetExporter.checkedIndex(collection)
        for model in sources
        {
            try Task.checkCancellation()
            try EarthAssetExporter.verifyModel(current, id: model.id, rootHash: model.rootHash)
        }
        try Task.checkCancellation()
        guard renamex_np(staging.path, destinationURL.path, UInt32(RENAME_EXCL)) == 0
        else { throw errno == EEXIST ? EarthPreparationError.invalidDestination : EarthPreparationError.storage }
        published = true
        return destinationURL
    }

    typealias Source = (id: Int, rootHash: String)

    private func makePages(
        _ files: EarthAcquisitionFiles,
        maximumRegions: Int,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void
    ) async throws -> (EarthCityLayout, [Source])
    {
        if let voxels
        {
            return try await voxels.write(collection: collection, files: files, maximumRegions: maximumRegions, progress: progress)
        }
        let profiles = try EarthCityModel.Profiles()
        let models = try await EarthCityJobs(collection: collection, maximumJobs: maximumJobs).run(
            maximumRegions: maximumRegions,
            prepare: { id in try await EarthCityModel(collection: collection, id: id, spatial: profiles.spatial) },
            write: { model, firstID in try model.write(firstID: firstID, profiles: profiles, files: files) },
            progress: progress
        )
        let entries = models.flatMap(\.entries)
        let credits = Set(models.flatMap(\.credits))
        let origin = collection.geographicOrigin
        let layout = EarthCityLayout(
            sourceSHA256: collection.sourceIdentifier,
            origin: SIMD3(origin.latitude, origin.longitude, origin.ellipsoidHeight),
            credits: credits.sorted(),
            coarse: profiles.coarse,
            entries: entries
        )
        return (layout, models.map { ($0.id, $0.rootHash) })
    }

    static func assemble(
        _ catalog: EarthAssetCatalog,
        manifest: Data,
        name: String,
        source: EarthAcquisitionFiles,
        output: EarthAcquisitionFiles
    ) throws
    {
        let preview = EarthAssetPreviewWriter(bounds: catalog.bounds)
        for region in catalog.manifest.regions
        {
            let file = region.overview
            try FileManager.default.moveItem(at: source.checked(file.name, regularFile: true), to: output.checked(file.name))
            let bytes = try Self.read(output, name: file.name, count: file.byteCount)
            try preview.draw(catalog.decode(bytes, regionID: region.id, level: .overview))
        }
        for archive in catalog.packs
        {
            try autoreleasepool
            {
                var pack = Data()
                pack.reserveCapacity(archive.byteCount)
                for part in archive.pages
                {
                    pack.append(try Self.read(source, name: part.file.name, count: part.file.byteCount))
                    try FileManager.default.removeItem(at: source.checked(part.file.name, regularFile: true))
                }
                try output.write(pack, to: archive.name)
                let bytes = try Self.read(output, name: archive.name, count: archive.byteCount)
                for part in archive.pages
                {
                    _ = try catalog.decode(bytes[part.range], regionID: part.regionID, refinement: part.level)
                }
            }
        }
        try output.write(manifest, to: EarthAssetCatalog.manifestName)
        try preview.write(name: String(name.dropLast(".messearth".count)), catalog: catalog, files: output)
    }

    static func read(_ files: EarthAcquisitionFiles, name: String, count: Int) throws -> Data
    {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: files.checked(name, regularFile: true))
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: count + 1), bytes.count == count else { throw EarthAssetExportError.invalidDelivery }
        return bytes
    }
}
