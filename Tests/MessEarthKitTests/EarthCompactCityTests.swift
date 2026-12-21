import Foundation
import ImageIO
import MessEarthAssetKit
@testable import MessEarthKit
import Testing

/// Compare against the independently published reference including every
/// byte of the logical manifest, its coverage, placement and credits.
@discardableResult
func checkCompactCity(_ folder: URL, reference: URL) throws -> EarthCompactCatalog
{
    let manifest = try Data(contentsOf: reference.appendingPathComponent("manifest.json"))
    let source = try EarthAssetCatalog(manifestData: manifest)
    let thumbnail = try Data(contentsOf: folder.appendingPathComponent("thumbnail.png"))
    let compact = try EarthCompactCatalog(
        manifestData: Data(contentsOf: folder.appendingPathComponent(EarthCompactCatalog.manifestName)),
        pathExtension: folder.pathExtension,
        thumbnail: thumbnail
    )
    #expect(compact.cityManifest == manifest)
    #expect(compact.city.bounds == source.bounds)
    #expect(compact.city.manifest.coversEntireSource == source.manifest.coversEntireSource)
    #expect(compact.previewMetadata == (try Data(contentsOf: reference.appendingPathComponent("metadata.json"))))
    #expect(thumbnail == (try Data(contentsOf: reference.appendingPathComponent("thumbnail.png"))))
    let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(Set(contents) == Set(["compact.bin", "thumbnail.png"] + compact.packs.map(\.name)))
    for region in source.manifest.regions.reversed()
    {
        for level in EarthCompactCatalog.Level.allCases.reversed()
        {
            let slice = try compact.slice(region.id, level: level)
            let pack = try Data(contentsOf: folder.appendingPathComponent(compact.packs[slice.pack].name))
            let page = try compact.decode(pack[slice.range], packByteCount: pack.count, regionID: region.id, level: level)
            if level == .overview
            {
                #expect(page.bytes == (try Data(contentsOf: reference.appendingPathComponent(region.overview.name))))
            }
            else
            {
                let refinement = try #require(EarthAssetCatalog.Refinement(rawValue: level.rawValue - 1))
                let raw = try source.slice(region.id, level: refinement)
                let archive = try Data(contentsOf: reference.appendingPathComponent(source.packs[raw.pack].name))
                #expect(page.bytes == archive[raw.range])
            }
        }
    }
    return compact
}

@Test func compactCityMatchesReferenceAcrossWorkerCounts() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 3)
    let exporter = EarthAssetExporter()
    let root = try await exporter.exportCompactCity(
        collection: collection,
        directoryURL: parent.appendingPathComponent("Blocks 1.5.messearthcompact"),
        maximumJobs: 3
    )
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["Blocks 1.5.messearthcompact", "prepared", "raw"])
    let reference = try await exporter.exportCity(collection: collection, directoryURL: parent.appendingPathComponent("Blocks 1.5.messearth"))
    let catalog = try checkCompactCity(root, reference: reference)
    #expect(catalog.city.manifest.regions.map(\.id) == [1, 4097, 8193])
    #expect(catalog.city.manifest.version == 3)
    #expect(try catalog.slice(8193, level: .native).codec == .lzfse)
    // An interrupted last pack is never eligible for publication.
    let file = root.appendingPathComponent(catalog.packs[0].name)
    let output = try FileHandle(forWritingTo: file)
    try output.truncate(atOffset: UInt64(catalog.packs[0].byteCount - 1))
    try output.close()
    #expect(throws: EarthAssetExportError.invalidDelivery)
    {
        try EarthCompactCity.verify(EarthAcquisitionFiles(directoryURL: root), digest: catalog.sha256)
    }
}

@Test func compactCityHonorsMeasuredCapacityAndExplicitV4() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 1, largeTexture: true)
    let exporter = EarthAssetExporter()
    let destination = parent.appendingPathComponent("Large.messearthcompact")
    await #expect(throws: EarthAssetExportError.capacityExceeded)
    { try await exporter.exportCompactCity(collection: collection, directoryURL: destination) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["prepared", "raw"])
    let root = try await exporter.exportCompactCity(collection: collection, directoryURL: destination, delivery: .unrestricted)
    let reference = try await exporter.exportCity(
        collection: collection,
        directoryURL: parent.appendingPathComponent("Large.messearth"),
        delivery: .unrestricted
    )
    let catalog = try checkCompactCity(root, reference: reference)
    #expect(catalog.city.manifest.version == 4)
    #expect(try catalog.slice(1, level: .native).decodedByteCount > EarthAssetCatalog.maximumCityPageBytes)
}

@Test func compactCityRejectsSplitIncompleteAndUnsafeDestinations() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let exporter = EarthAssetExporter()
    let destination = parent.appendingPathComponent("City.messearthcompact")
    await #expect(throws: EarthAssetExportError.unsupportedCompactSplit)
    { try await exporter.exportCompactCity(collection: collection, directoryURL: destination, delivery: .multiplePackages) }
    for jobs in [0, 5]
    {
        await #expect(throws: EarthAssetExportError.invalidMaximumJobs)
        { try await exporter.exportCompactCity(collection: collection, directoryURL: destination, maximumJobs: jobs) }
    }
    for path in ["Wrong.messearth", "prepared/Nested.messearthcompact", "raw/Nested.messearthcompact"]
    {
        await #expect(throws: EarthPreparationError.invalidDestination)
        { try await exporter.exportCompactCity(collection: collection, directoryURL: parent.appendingPathComponent(path)) }
    }
    let saved = try await EarthCaptureStore().save(
        collection: collection,
        selection: .only([1]),
        directoryURL: parent.appendingPathComponent("subset")
    )
    let subset = try await EarthPreparedCollection.open(directoryURL: saved.deletingLastPathComponent())
    await #expect(throws: EarthPreparationError.incompleteSource)
    { try await exporter.exportCompactCity(collection: subset, directoryURL: destination) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["prepared", "raw", "subset"])
}

@Test func compactCityCancellationAndPublicationRacePreserveOtherFiles() async throws
{
    let parent = try preparationParent()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 4)
    let destination = parent.appendingPathComponent("Blocks.messearthcompact")
    let exporter = EarthAssetExporter()
    let marker = Data("unrelated".utf8)
    let other = parent.appendingPathComponent(".earth-unrelated.partial")
    try marker.write(to: other)
    let task = Task
    {
        try await exporter.exportCompactCity(collection: collection, directoryURL: destination, maximumJobs: 4)
        { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!manager.fileExists(atPath: destination.path))
    await #expect(throws: EarthPreparationError.invalidDestination)
    {
        try await exporter.exportCompactCity(collection: collection, directoryURL: destination, progress: { progress in
            guard progress.completedModels == 1 else { return }
            do { try marker.write(to: destination, options: .withoutOverwriting) }
            catch { Issue.record(error) }
        })
    }
    #expect(try Data(contentsOf: destination) == marker)
    #expect(try Data(contentsOf: other) == marker)
    #expect(try manager.contentsOfDirectory(atPath: parent.path).sorted() == [other.lastPathComponent, destination.lastPathComponent, "prepared", "raw"])
}

@Test func compactCityRejectsInterruptedPageAndChangedPreparation() async throws
{
    let parent = try preparationParent()
    let manager = FileManager.default
    defer { try? manager.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent)
    let model = try #require(try await collection.models().first)
    let exporter = EarthAssetExporter()
    let destination = parent.appendingPathComponent("Blocks.messearthcompact")
    await #expect(throws: EarthAssetExportError.invalidDelivery)
    {
        try await exporter.exportCompactCity(collection: collection, directoryURL: destination, progress: { progress in
            guard progress.completedModels == progress.totalModels else { return }
            do
            {
                let entries = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
                let staging = try #require(entries.first { $0.pathExtension == "partial" })
                try Data([0]).write(to: staging.appendingPathComponent(".pages/detail-4097.bin"))
            }
            catch { Issue.record(error) }
        })
    }
    // Simulate an interrupted writer that left a partial pack in this
    // attempt. Assembly must never append to or overwrite that file.
    await #expect(throws: EarthPreparationError.storage)
    {
        try await exporter.exportCompactCity(collection: collection, directoryURL: destination, progress: { progress in
            guard progress.completedModels == progress.totalModels else { return }
            do
            {
                let entries = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
                let staging = try #require(entries.first { $0.pathExtension == "partial" })
                try Data([0]).write(to: staging.appendingPathComponent("compact-0.bin"), options: .withoutOverwriting)
            }
            catch { Issue.record(error) }
        })
    }
    await #expect(throws: EarthPreparationError.sourceChanged)
    {
        try await exporter.exportCompactCity(collection: collection, directoryURL: destination, progress: { progress in
            guard progress.completedModels == progress.totalModels else { return }
            do { try (Data(contentsOf: model.rootSourceURL) + Data([32])).write(to: model.rootSourceURL) }
            catch { Issue.record(error) }
        })
    }
    #expect(try manager.contentsOfDirectory(atPath: parent.path).sorted() == ["prepared", "raw"])
}

@Test func compactCityKeepsIncompressibleNativePixels() async throws
{
    // Deterministic straight-alpha RGBA8 noise in the authored fixture.
    var state: UInt32 = 1234567
    var samples = Data(count: 512 * 512 * 4)
    samples.withUnsafeMutableBytes
    { (bytes: UnsafeMutableRawBufferPointer) in
        for offset in stride(from: 0, to: bytes.count, by: 4)
        {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            bytes.storeBytes(of: state.littleEndian, toByteOffset: offset, as: UInt32.self)
        }
    }
    let provider = try #require(CGDataProvider(data: samples as CFData))
    let image = try #require(CGImage(
        width: 512,
        height: 512,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: 2048,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
    ))
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))

    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 1, texturePNG: png as Data)
    let exporter = EarthAssetExporter()
    let compact = try await exporter.exportCompactCity(collection: collection, directoryURL: parent.appendingPathComponent("Noise.messearthcompact"))
    let reference = try await exporter.exportCity(collection: collection, directoryURL: parent.appendingPathComponent("Noise.messearth"))
    let catalog = try checkCompactCity(compact, reference: reference)
    #expect(try catalog.slice(1, level: .native).codec == .verbatim)
}
