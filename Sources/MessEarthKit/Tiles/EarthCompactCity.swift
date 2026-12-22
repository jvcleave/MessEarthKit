internal import MessEarthAssetKit
import Darwin
import Foundation

/// Page generation and atomic publication belong to the shared city pipeline.
/// This worker owns only the single-package assembly and its read-back.
struct EarthCompactCity
{
    let city: EarthAssetCity

    func export(
        directoryURL: URL,
        expanded: Bool,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void
    ) async throws -> URL
    {
        try Task.checkCancellation()
        guard directoryURL.isFileURL, directoryURL.pathExtension == EarthCompactCatalog.pathExtension
        else { throw EarthPreparationError.invalidDestination }
        let destination = try EarthAssetExporter.checkedDestination(directoryURL, source: city.collection.directoryURL)
        _ = try EarthCityAssessment.estimate(city.collection)
        let limit = expanded ? EarthCompactCatalog.maximumRegions : EarthAssetCatalog.maximumRegions
        return try await city.publish(beside: destination, maximumRegions: limit, progress: progress)
        { layout, pages, staging in
            if !expanded, try layout.standardLimit(layout.entries) != nil { throw EarthAssetExportError.capacityExceeded }
            let manifest = try layout.manifest(layout.entries, expanded: expanded)
            let output = EarthAcquisitionFiles(directoryURL: staging)
            let digest = try Self.assemble(
                manifest: manifest,
                name: destination.deletingPathExtension().lastPathComponent,
                source: pages,
                output: output
            )
            try Self.verify(output, digest: digest)
            return destination
        }
    }

    static func assemble(
        manifest: Data,
        name: String,
        source: EarthAcquisitionFiles,
        output: EarthAcquisitionFiles
    ) throws -> String
    {
        let catalog = try EarthAssetCatalog(manifestData: manifest)
        let preview = EarthAssetPreviewWriter(bounds: catalog.bounds)
        for region in catalog.manifest.regions
        {
            try autoreleasepool
            {
                let file = region.overview
                let data = try EarthAssetCity.read(source, name: file.name, count: file.byteCount)
                try preview.draw(catalog.decode(data, regionID: region.id, level: .overview))
            }
        }
        let pair = try preview.encode(name: name, catalog: catalog)
        try output.write(pair.thumbnail, to: EarthAssetPreview.thumbnailName)

        // Keep one pack open. Consume staging files in manifest order even
        // when the model workers finished out of order.
        var pack: FileHandle?
        defer { try? pack?.close() }
        let index = try EarthCompactWriter.encode(
            cityManifest: manifest,
            previewMetadata: pair.metadata,
            thumbnail: pair.thumbnail,
            read: { id, level in
                // Drain temporary FileHandle buffers before reading the next page.
                try autoreleasepool
                {
                    let file: EarthAssetCatalog.File = switch level
                    {
                        case .overview: try catalog.region(id).overview
                        case .distant: try catalog.slice(id, level: .distant).file
                        case .medium: try catalog.slice(id, level: .medium).file
                        case .native: try catalog.slice(id, level: .native).file
                    }
                    let data = try EarthAssetCity.read(source, name: file.name, count: file.byteCount)
                    try FileManager.default.removeItem(at: source.checked(file.name, regularFile: true))
                    return data
                }
            },
            write: { filename, offset, bytes in
                if offset == 0
                {
                    try pack?.close()
                    let url = try output.checked(filename)
                    let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
                    guard descriptor >= 0 else { throw EarthPreparationError.storage }
                    pack = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                }
                guard let pack, try pack.offset() == UInt64(offset) else { throw EarthAssetExportError.invalidDelivery }
                try pack.write(contentsOf: bytes)
            }
        )
        try pack?.close()
        pack = nil
        try output.write(index, to: EarthCompactCatalog.manifestName)
        return EarthSourceAccess.digest(index)
    }

    static func verify(_ files: EarthAcquisitionFiles, digest: String) throws
    {
        try Task.checkCancellation()
        func bounded(_ name: String, limit: Int) throws -> Data
        {
            let handle = try FileHandle(forReadingFrom: files.checked(name, regularFile: true))
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: limit + 1), data.count <= limit
            else { throw EarthAssetExportError.invalidDelivery }
            return data
        }
        let catalog = try EarthCompactCatalog(
            manifestData: bounded(EarthCompactCatalog.manifestName, limit: EarthCompactCatalog.maximumManifestBytes),
            pathExtension: EarthCompactCatalog.pathExtension,
            record: .init(
                formatIdentifier: EarthCompactCatalog.formatIdentifier,
                version: EarthCompactCatalog.version,
                manifestSHA256: digest
            ),
            thumbnail: bounded(EarthAssetPreview.thumbnailName, limit: EarthAssetPreview.maximumThumbnailBytes)
        )
        var input: FileHandle?
        defer { try? input?.close() }
        var size = 0
        for region in catalog.city.manifest.regions
        {
            for level in EarthCompactCatalog.Level.allCases
            {
                try Task.checkCancellation()
                try autoreleasepool
                {
                    let slice = try catalog.slice(region.id, level: level)
                    let pack = catalog.packs[slice.pack]
                    if slice.range.lowerBound == 0
                    {
                        try input?.close()
                        let handle = try FileHandle(forReadingFrom: files.checked(pack.name, regularFile: true))
                        input = handle
                        let length = try handle.seekToEnd()
                        guard length == UInt64(pack.byteCount) else { throw EarthAssetExportError.invalidDelivery }
                        size = Int(length)
                        try handle.seek(toOffset: 0)
                    }
                    guard let input, let bytes = try input.read(upToCount: slice.range.count)
                    else { throw EarthAssetExportError.invalidDelivery }
                    _ = try catalog.decode(bytes, packByteCount: size, regionID: region.id, level: level)
                }
            }
        }
    }
}
