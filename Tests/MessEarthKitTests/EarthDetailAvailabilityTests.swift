import Foundation
import MessEarthAssetKit
@testable import MessEarthKit
import Synchronization
import Testing

private actor AvailabilityFixture
{
    var paths: [String] = []

    func load(_ url: URL) throws -> Data
    {
        paths.append(url.path)
        switch url.lastPathComponent
        {
            case "root.json":
                return Data(#"""
                {"asset":{"version":"1.0"},"root":{"boundingVolume":{"sphere":[6378137,0,0,500]},"geometricError":50,
                "refine":"ADD","content":{"uri":"base.glb"},"children":[
                {"boundingVolume":{"sphere":[6378137,0,0,200]},"geometricError":10,"content":{"uri":"nested.json"}}]}}
                """#.utf8)
            case "nested.json":
                return Data(#"""
                {"asset":{"version":"1.0"},"root":{"boundingVolume":{"sphere":[6378137,0,0,200]},"geometricError":10,"refine":"REPLACE","children":[
                {"boundingVolume":{"sphere":[6378137,40,0,5]},"geometricError":8,"content":{"uri":"east.glb"}},
                {"boundingVolume":{"box":[6378137,-40,0,1,0,0,0,5,0,0,0,5]},"geometricError":6,"content":{"uri":"west.glb"}},
                {"boundingVolume":{"region":[-0.000001,-0.000001,0.000001,0.000001,0,10]},"geometricError":1,"content":{"uri":"center.glb"}},
                {"boundingVolume":{"sphere":[6378137,0,80,5]},"geometricError":9,"content":{"uri":"north.glb"}}]}}
                """#.utf8)
            default: throw EarthCaptureError.requestFailed(404)
        }
    }

    func recorded() -> [String] { paths }
}

private func availabilityRequest(width: Double = 100, angle: Double = 0, error: Double = 4) throws -> EarthDownloadRequest
{
    try EarthDownloadRequest(center: EarthGeographicOrigin(latitude: 0, longitude: 0), widthMeters: width, depthMeters: 20, rotationDegrees: angle, maximumGeometricErrorMeters: error)
}

@Test func detailAvailabilityCollectsBlockersAndChecksCrops() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in
        Issue.record("Unexpected model request")
        return 0
    })
    let result = try await service.checkAvailability(request: availabilityRequest())
    #expect(result.status == .detailUnavailable)
    #expect(result.regions.count == 4)
    let blockers = result.regions.filter(\.blocksDetail)
    #expect(blockers.map(\.geometricErrorMeters) == [8, 6])
    #expect(blockers.first.map { $0.west > 0 } == true)
    #expect(blockers.last.map { $0.east < 0 } == true)
    #expect(try result.status(for: availabilityRequest(width: 70)) == .detailUnavailable)
    #expect(try result.status(for: availabilityRequest(width: 69)) == .available)
    #expect(try result.status(for: availabilityRequest(angle: 90)) == .available)
    #expect(try result.status(for: availabilityRequest(width: 180, angle: 90)) == .incomplete)
    #expect(try result.status(for: availabilityRequest(error: 16)) == .incomplete)
    #expect(result.metadataRequests == 2)
    #expect(await fixture.recorded() == ["/v1/3dtiles/root.json", "/v1/3dtiles/nested.json"])
    let rotated = try await service.checkAvailability(request: availabilityRequest(width: 180, angle: 90))
    #expect(rotated.regions.filter(\.blocksDetail).map(\.geometricErrorMeters) == [9])
}

@Test func detailAvailabilityBudgetNeverReportsPartialSuccess() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw EarthCaptureError.requestFailed(404) })
    let partial = try await service.checkAvailability(request: availabilityRequest(), maximumMetadataRequests: 1)
    #expect(partial.status == .incomplete)
    #expect(partial.metadataRequests == 1)
    #expect(try partial.status(for: availabilityRequest(width: 20)) == .incomplete)
    let distant = try EarthDownloadRequest(center: EarthGeographicOrigin(latitude: 1, longitude: 1))
    let empty = try await service.checkAvailability(request: distant)
    #expect(empty.status == .noCoverage)
    #expect(try empty.status(for: availabilityRequest()) == .incomplete)
}

@Test func detailAvailabilityFitsBothEdgesAndKeepsDetail() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw EarthCaptureError.requestFailed(404) })
    let result = try await service.checkAvailability(request: availabilityRequest())
    let crop = try #require(try result.suggestedCrop())
    #expect((60 ..< 70).contains(crop.widthMeters))
    #expect(crop.depthMeters == 20)
    #expect(try result.status(for: crop) == .available)
    let rotated = try await service.checkAvailability(request: availabilityRequest(width: 180, angle: 90))
    let fit = try #require(try rotated.suggestedCrop())
    #expect(fit.rotationDegrees == 90)
    #expect(fit.center.latitude < 0)
    #expect(fit.widthMeters > 160)
    #expect(try rotated.status(for: fit) == .available)
    #expect(await fixture.recorded().count == 4)
}

@Test func detailAvailabilityRechecksWithoutRequestsAndMatchesAcquisition() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, output in
        let data = try precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"]!
        try data.write(to: output)
        return data.count
    })
    let result = try await service.checkAvailability(request: availabilityRequest())
    let crop = try #require(try result.suggestedCrop())
    let updated = try result.rechecking(crop)
    #expect(updated.metadataRequests == 0)
    #expect(updated.status == .available)
    #expect(updated.regions.count == 2)
    #expect(try updated.rechecking(result.request).status == .detailUnavailable)
    #expect(await fixture.recorded().count == 2)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let archive = try await service.download(request: crop, directoryURL: folder)
    #expect(archive.completedPayloadCount == updated.regions.count)
    #expect(await fixture.recorded() == ["/v1/3dtiles/root.json", "/v1/3dtiles/nested.json", "/v1/3dtiles/nested.json"])
    #expect(archive.sourceRequests == 1 + updated.regions.count)
}

@Test(arguments: [EarthDetailPolicy.allowGaps, .bestAvailable])
func partialSourceKeepsPolicyThroughReopenAndExtraction(_ policy: EarthDetailPolicy) async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let fixture = AvailabilityFixture()
    let payload = try #require(precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"])
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { url, output in
        if policy == .allowGaps { #expect(["center.glb", "base.glb"].contains(url.lastPathComponent)) }
        try payload.write(to: output)
        return payload.count
    })
    let strict = try availabilityRequest()
    let report = try await service.checkAvailability(request: strict)
    #expect(!report.supports(.strict) && report.supports(policy))
    let request = try EarthDownloadRequest(center: strict.center, widthMeters: 100, depthMeters: 20, detailPolicy: policy)
    let folder = parent.appendingPathComponent("source")
    _ = try await EarthSourceArchive.create(request: request, directoryURL: folder)
    await #expect(throws: EarthAcquisitionError.invalidArchive)
    { try await service.download(request: strict, directoryURL: folder, resuming: true) }
    _ = try await service.download(request: request, directoryURL: folder, resuming: true)
    let source = try await EarthSourceArchive.open(directoryURL: folder)
    let count = policy == .bestAvailable ? 4 : 2
    #expect(source.state == .downloaded && source.request == request && source.detailExceptionCount == 2)
    #expect(source.selectedTileCount == count && source.completedPayloadCount == count)
    #expect(await fixture.recorded().count(where: { $0.hasSuffix("root.json") }) == 1)
    #expect(try await !source.canExtract(strict))
    let crop = try EarthDownloadRequest(center: request.center, widthMeters: 60, depthMeters: 20, detailPolicy: policy)
    let copy = try await source.extract(crop, directoryURL: parent.appendingPathComponent("copy"))
    #expect(copy.detailExceptionCount == 0 && copy.selectedTileCount == 2)
    let profile = try EarthPreparationProfile(maximumPlacementsPerModel: 1)
    let prepared = try await EarthModelPreparer().prepare(archive: source, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
    #expect(prepared.modelCount == count && prepared.coversEntireSource)
    let identity = try EarthCaptureIdentity(locationName: "Partial", request: request, detailName: "standard")
    let glb = EarthGLBExporter()
    let plan = try await glb.preflight(collection: prepared, destination: EarthPreparationProfile(), identity: identity)
    let result = try await glb.export(plan: plan, fileURL: parent.appendingPathComponent("model.glb"))
    let imported = try await EarthCaptureImporter(limits: profile.importLimits).importFile(fileURL: result)
    #expect(imported.triangleCount == count * 14 && imported.geographicOrigin == request.center)
    let usdz = EarthUSDZExporter()
    let usdzPlan = try await usdz.preflight(collection: prepared, destination: EarthPreparationProfile(), options: nativeUSDZTestOptions(.untextured), identity: identity)
    let package = try await usdz.export(plan: usdzPlan, fileURL: parent.appendingPathComponent("model.usdz"))
    #expect(try await usdz.metadata(fileURL: package.fileURL)?.captureIdentity == identity)
    let city = try await EarthAssetExporter().exportCity(collection: prepared, directoryURL: parent.appendingPathComponent("Area.messearth"))
    let manifest = try Data(contentsOf: city.appendingPathComponent("manifest.json"))
    let catalog = try EarthAssetCatalog(manifestData: manifest)
    #expect(catalog.manifest.regions.count == count)
    let compact = try await EarthAssetExporter().exportCompactCity(
        collection: prepared,
        directoryURL: parent.appendingPathComponent("Area.messearthcompact")
    )
    try checkCompactCity(compact, reference: city)
}

@Test(arguments: [EarthDetailPolicy.allowGaps, .bestAvailable])
func partialSourceNeverTreatsTransportFailureAsAGap(_ policy: EarthDetailPolicy) async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let fixture = AvailabilityFixture()
    let payload = try #require(precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"])
    let request = try EarthDownloadRequest(center: availabilityRequest().center, widthMeters: 100, depthMeters: 20, detailPolicy: policy)
    let folder = parent.appendingPathComponent("source")
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { url, output in
        if url.lastPathComponent == "center.glb" { throw EarthCaptureError.requestFailed(403) }
        try payload.write(to: output)
        return payload.count
    })
    await #expect(throws: EarthCaptureError.self) { try await service.download(request: request, directoryURL: folder) }
    let paused = try await EarthSourceArchive.open(directoryURL: folder)
    #expect(paused.state == .paused && paused.rootSourceURL == nil)
    let retry = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { url, output in
        #expect(url.lastPathComponent == "center.glb")
        try payload.write(to: output)
        return payload.count
    })
    let archive = try await retry.download(request: request, directoryURL: folder, resuming: true)
    #expect(archive.state == .downloaded && archive.detailExceptionCount == 2)
}

@Test func partialPoliciesRejectIncompleteAndEmptySelections() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in
        Issue.record("Unexpected model")
        return 0
    })
    let incomplete = try await service.checkAvailability(request: availabilityRequest(), maximumMetadataRequests: 1)
    let coarse = try await service.checkAvailability(request: availabilityRequest(error: 0.5))
    #expect(!incomplete.supports(.allowGaps) && !incomplete.supports(.bestAvailable))
    #expect(!coarse.supports(.allowGaps) && coarse.supports(.bestAvailable))
    let directory = try preparationParent()
    defer { try? FileManager.default.removeItem(at: directory) }
    let request = try EarthDownloadRequest(
        center: coarse.request.center,
        widthMeters: 100,
        depthMeters: 20,
        maximumGeometricErrorMeters: 0.5,
        detailPolicy: .allowGaps
    )
    let data = try #require(precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"])
    let acquisition = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { url, output in
        #expect(url.lastPathComponent == "base.glb")
        try data.write(to: output)
        return data.count
    })
    await #expect(throws: EarthCaptureError.self)
    { try await acquisition.download(request: request, directoryURL: directory.appendingPathComponent("all-coarse")) }
}

@Test func detailAvailabilityCancellationReleasesSession() async throws
{
    let fixture = AvailabilityFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in
        if await fixture.recorded().isEmpty
        {
            _ = try await fixture.load(url)
            throw CancellationError()
        }
        return try await fixture.load(url)
    }, downloader: { _, _ in throw EarthCaptureError.requestFailed(404) })
    await #expect(throws: CancellationError.self) { try await service.checkAvailability(request: availabilityRequest()) }
    let result = try await service.checkAvailability(request: availabilityRequest())
    #expect(result.status == .detailUnavailable)
}

private actor AvailabilityTraversalFixture
{
    var loads = 0
    var received = 0
    var firstRegionAt: Int?
    var lastCount = 0

    func load(_ url: URL) throws -> Data
    {
        loads += 1
        let bounds = #""boundingVolume":{"sphere":[6378137,0,0,100]},"geometricError":0"#
        if url.lastPathComponent == "root.json"
        {
            // Reuse one document under a different translation after 128
            // unique children. Both placements must survive deduplication.
            let children = (0 ... 128).map
            { index in
                let offset = index == 128 ? 5 : 0
                return "{\(bounds),\"transform\":[1,0,0,0,0,1,0,0,0,0,1,0,0,\(offset),0,1],\"content\":{\"uri\":\"\(index % 128).json\"}}"
            }.joined(separator: ",")
            return Data("{\"asset\":{\"version\":\"1.0\"},\"root\":{\(bounds),\"children\":[\(children)]}}".utf8)
        }
        guard url.pathExtension == "json" else { throw EarthCaptureError.requestFailed(404) }
        return Data("{\"asset\":{\"version\":\"1.0\"},\"root\":{\(bounds),\"content\":{\"uri\":\"ok.glb\"}}}".utf8)
    }

    func record(_ count: Int, _ regions: [EarthDetailRegion])
    {
        if firstRegionAt == nil, !regions.isEmpty { firstRegionAt = loads }
        #expect(count >= lastCount)
        lastCount = count
        received += regions.count
    }
}

@Test func detailAvailabilityStreamsBeyond128AndReusesMetadata() async throws
{
    let fixture = AvailabilityTraversalFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw EarthCaptureError.requestFailed(404) })
    let result = try await service.checkAvailability(request: availabilityRequest(), updates: { count, regions in
        await fixture.record(count, regions)
    })
    #expect(result.status == .available)
    #expect(result.metadataRequests == 129)
    #expect(await fixture.loads == 129)
    #expect(await fixture.firstRegionAt == 2)
    #expect(await fixture.lastCount == 129)
    #expect(await fixture.received == 129)
    #expect(result.regions.count == 129)
    #expect(result.regions.first?.west != result.regions.last?.west)
    #expect(try result.rechecking(availabilityRequest(width: 30)).metadataRequests == 0)
    let limited = try await service.checkAvailability(request: availabilityRequest(), maximumMetadataRequests: 129)
    #expect(limited.status == .available)
    #expect(limited.regions.count == 129)
    #expect(await fixture.loads == 258)
}

@Test func detailAvailabilityStopsAtCancelledUpdate() async throws
{
    let fixture = AvailabilityTraversalFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw EarthCaptureError.requestFailed(404) })
    let task = Task
    {
        try await service.checkAvailability(request: availabilityRequest(), updates: { _, regions in
            if !regions.isEmpty { withUnsafeCurrentTask { $0?.cancel() } }
        })
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(await fixture.loads == 2)
}

private actor PausedScanFixture
{
    var paths: [String] = []
    var changed = false
    func changeRoot() { changed = true }

    func load(_ url: URL) throws -> Data
    {
        paths.append(url.lastPathComponent)
        switch url.lastPathComponent
        {
            case "root.json":
                let root = #"""
                {"asset":{"version":"1.0"},"root":{"boundingVolume":{"sphere":[6378137,0,0,500]},"geometricError":50,"children":[
                {"boundingVolume":{"sphere":[6378137,40,0,5]},"geometricError":10,"content":{"uri":"east.json"}},
                {"boundingVolume":{"sphere":[6378137,0,0,5]},"geometricError":10,"content":{"uri":"center.json"}}]}}
                """#
                return Data((changed ? root.replacingOccurrences(of: "east.json", with: "other.json") : root).utf8)
            case "center.json", "east.json":
                let name = url.deletingPathExtension().lastPathComponent
                let x = name == "center" ? 0 : 40
                return Data(#"{"asset":{"version":"1.0"},"root":{"boundingVolume":{"sphere":[6378137,\#(x),0,5]},"geometricError":1,"content":{"uri":"\#(name).glb"}}}"#.utf8)
            default: throw EarthCaptureError.requestFailed(404)
        }
    }
}

@Test func pausedVerificationPreservesCropAndResumeScope() async throws
{
    let fixture = PausedScanFixture()
    let payload = try #require(precheckFixtureResources(flatNormals: false)["/v1/3dtiles/block.glb"])
    func acquisition() -> EarthSourceAcquisition
    {
        EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { url, output in
            #expect(url.lastPathComponent == "center.glb")
            try payload.write(to: output)
            return payload.count
        })
    }
    let request = try availabilityRequest()
    let service = acquisition()
    let report = try await service.checkPausableAvailability(request: request, pauseRequested: { await fixture.paths.count == 2 }, updates: { _, _ in })
    #expect(report.isPaused && report.status == .incomplete && report.verifiedPlacementCount == 1)
    #expect(!report.supports(.allowGaps) && !report.supports(.strict))
    #expect(await fixture.paths == ["root.json", "center.json"])
    let crop = try #require(try report.suggestedCrop())
    #expect(request.containsSelection(crop) && crop.widthMeters < request.widthMeters)
    #expect(try report.rechecking(crop).status == .available)
    #expect(try report.status(for: request) == .incomplete)
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let directory = parent.appendingPathComponent("restricted")
    let archive = try await report.createVerifiedArchive(directoryURL: directory)
    #expect(archive.verifiedOnly && archive.request.detailPolicy == .allowGaps)
    #expect(archive.request.widthMeters == request.widthMeters)
    let interrupted = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw CancellationError() })
    await #expect(throws: CancellationError.self)
    { try await interrupted.download(request: archive.request, directoryURL: directory, resuming: true) }
    let reopened = try await EarthSourceArchive.open(directoryURL: directory)
    #expect(reopened.verifiedOnly && reopened.state == .paused)
    let completed = try await acquisition().download(request: archive.request, directoryURL: directory, resuming: true)
    #expect(completed.verifiedOnly && completed.selectedTileCount == 1 && completed.detailExceptionCount == 1)
    #expect(await !fixture.paths.contains("east.json"))
    let extracted = try await completed.extract(archive.request, directoryURL: parent.appendingPathComponent("copy"))
    #expect(extracted.detailExceptionCount == 1)
    let full = try await service.checkPausableAvailability(request: request, continuing: true, pauseRequested: { false }, updates: { _, _ in })
    #expect(!full.isPaused && full.status == .available && full.verifiedPlacementCount == 2)
    #expect(full.metadataRequests == 3)
    let changed = try await report.createVerifiedArchive(directoryURL: parent.appendingPathComponent("changed"))
    await fixture.changeRoot()
    await #expect(throws: EarthAcquisitionError.sourceChanged)
    { try await acquisition().download(request: changed.request, directoryURL: changed.directoryURL, resuming: true) }
}

@Test func pausedBeforeAnyVerifiedTileDoesNotAuthorizeDownload() async throws
{
    let fixture = PausedScanFixture()
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw CancellationError() })
    let report = try await service.checkPausableAvailability(request: availabilityRequest(), pauseRequested: { true }, updates: { _, _ in })
    #expect(report.isPaused && report.verifiedPlacementCount == 0)
    #expect(try report.suggestedCrop() == nil)
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    await #expect(throws: EarthCaptureError.self)
    { try await report.createVerifiedArchive(directoryURL: parent.appendingPathComponent("empty")) }
}

@Test func pausedVerificationExpiresWithoutAnotherRequest() async throws
{
    let fixture = PausedScanFixture()
    let clock = Mutex(ContinuousClock.now)
    let service = EarthSourceAcquisition(apiKey: "fixture", metadataLoader: { url, _ in try await fixture.load(url) }, downloader: { _, _ in throw CancellationError() }, now: { clock.withLock { $0 } })
    let request = try availabilityRequest()
    let paused = try await service.checkPausableAvailability(request: request, pauseRequested: { true }, updates: { _, _ in })
    #expect(paused.isPaused)
    clock.withLock { $0 = $0.advanced(by: .seconds(10800)) }
    await #expect(throws: EarthAcquisitionError.sourceChanged)
    { try await service.checkPausableAvailability(request: request, continuing: true, pauseRequested: { false }, updates: { _, _ in }) }
    #expect(await fixture.paths == ["root.json"])
}
