import Foundation
@testable import MessEarthKit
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
