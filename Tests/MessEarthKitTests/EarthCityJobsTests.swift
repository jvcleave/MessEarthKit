import Foundation
import MessEarthAssetKit
@testable import MessEarthKit
import Synchronization
import Testing

@Test func earthCityIDsPreserveSparseStartsAndExpandedRanges() throws
{
    var ids = EarthCityJobs.RegionIDs()
    #expect(try ids.reserve(modelID: 1, count: 4098) == 1)
    #expect(try ids.reserve(modelID: 2, count: 1) == 4099)
    #expect(try ids.reserve(modelID: 4, count: 1) == 12289)
    #expect(try ids.reserve(modelID: Int.max, count: 1) == 12290)
    #expect(throws: EarthAssetExportError.capacityExceeded) { try ids.reserve(modelID: Int.max, count: Int.max) }
}

private struct CityJobActivity
{
    var active = Set<Int>()
    var peak = 0
    var secondPrepared = false
    var thirdStarted = false
    var completed: [Int] = []
}

private func waitForCityWorker(_ ready: () -> Bool) async throws
{
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(ready())
}

private enum CityLimit: CaseIterable, Sendable { case jobCount, memory, oversized }

@Test(arguments: CityLimit.allCases)
private func earthCityJobsKeepWaitingModelsBoundedAndRefillEarly(limit: CityLimit) async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 4)
    let profiles = try EarthCityModel.Profiles()
    let files = EarthAcquisitionFiles(directoryURL: parent)
    let models = try await collection.models()
    // Placement transforms give the models slightly different manifest sizes.
    let costs = try models.map(EarthCityJobs.reservation).sorted(by: >)
    let budget = switch limit
    {
        case .jobCount: Int.max
        case .memory: costs.prefix(2).reduce(0, +)
        case .oversized: 0
    }
    let activity = Mutex(CityJobActivity())
    let jobs = EarthCityJobs(collection: collection, maximumJobs: limit == .jobCount ? 2 : 4)
    let written = try await jobs.run(
        memoryBudget: { budget },
        prepare: { id in
            activity.withLock
            {
                $0.active.insert(id)
                $0.peak = max($0.peak, $0.active.count)
                if id == 3 { $0.thirdStarted = true }
            }
            let model = try await EarthCityModel(collection: collection, id: id, spatial: profiles.spatial)
            if id == 2 { activity.withLock { $0.secondPrepared = true } }
            if id == 1, limit != .oversized { try await waitForCityWorker { activity.withLock { $0.secondPrepared } } }
            return model
        },
        write: { model, firstID in
            // The second job must release its slot before the first finishes.
            if model.modelID == 1, limit != .oversized { try await waitForCityWorker { activity.withLock { $0.thirdStarted } } }
            let result = try model.write(firstID: firstID, profiles: profiles, files: files)
            activity.withLock
            {
                $0.active.remove(model.modelID)
                $0.completed.append(model.modelID)
            }
            return result
        },
        progress: { progress in
            #expect(progress.completedModels <= activity.withLock { $0.completed.count })
        }
    )
    let observed = activity.withLock { $0 }
    #expect(observed.active.isEmpty)
    #expect(observed.peak == (limit == .oversized ? 1 : 2))
    #expect(observed.completed.first == (limit == .oversized ? 1 : 2))
    #expect(written.map(\.id) == [1, 2, 3, 4])
    #expect(written.flatMap(\.entries).map { $0.region.id } == [1, 4097, 8193, 12289])
}

@Test func earthCityJobsJoinWritersAndPreserveTheFirstFailure() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 3)
    let profiles = try EarthCityModel.Profiles()
    let files = EarthAcquisitionFiles(directoryURL: parent)
    let writing = Mutex(false)
    let stopped = Mutex(false)
    let jobs = EarthCityJobs(collection: collection, maximumJobs: 2)
    await #expect(throws: EarthPreparationError.storage)
    {
        try await jobs.run(
            memoryBudget: { Int.max },
            prepare: { id in
                #expect(id < 3)
                return try await EarthCityModel(collection: collection, id: id, spatial: profiles.spatial)
            },
            write: { model, firstID in
                if model.modelID == 2
                {
                    try await waitForCityWorker { writing.withLock { $0 } }
                    throw EarthPreparationError.storage
                }
                let result = try model.write(firstID: firstID, profiles: profiles, files: files)
                writing.withLock { $0 = true }
                defer { stopped.withLock { $0 = Task.isCancelled } }
                try await Task.sleep(for: .seconds(5))
                return result
            },
            progress: { _ in Issue.record("A failed or cancelled model reported progress") }
        )
    }
    #expect(stopped.withLock { $0 })
}

@Test func earthCityExportRejectsInvalidLimitsAndCleansUpAfterCancellation() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 5)
    let destination = parent.appendingPathComponent("Blocks.messearth")
    let exporter = EarthAssetExporter()
    for jobs in [0, 5]
    {
        await #expect(throws: EarthAssetExportError.invalidMaximumJobs)
        { try await exporter.exportCity(collection: collection, directoryURL: destination, maximumJobs: jobs) }
    }
    let task = Task
    {
        try await exporter.exportCity(collection: collection, directoryURL: destination, maximumJobs: 4, progress: { value in
            #expect(value.completedModels == 1)
            withUnsafeCurrentTask { $0?.cancel() }
        })
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).sorted() == ["prepared", "raw"])
    let result = try await exporter.exportCity(collection: collection, directoryURL: destination, maximumJobs: 4)
    let manifest = try Data(contentsOf: result.appendingPathComponent("manifest.json"))
    let catalog = try EarthAssetCatalog(manifestData: manifest)
    #expect(catalog.manifest.regions.map(\.id) == [1, 4097, 8193, 12289, 16385])
}

@Test func earthCityFailureDiscardsStagingAndPublicationNeverReplacesANewDestination() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let manager = FileManager.default
    let exporter = EarthAssetExporter()
    let destination = parent.appendingPathComponent("City.messearth")
    let unsupported = try await adjacentBlocks(parent, blended: true)
    do
    {
        _ = try await exporter.exportCity(collection: unsupported, directoryURL: destination, maximumJobs: 2)
        Issue.record("A blended model was published")
    }
    catch EarthAssetExportError.unsupportedMaterial {}
    #expect(try manager.contentsOfDirectory(atPath: parent.path).sorted() == ["prepared", "raw"])

    let folder = parent.appendingPathComponent("source")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    let valid = try await adjacentBlocks(folder)
    let marker = Data("existing destination".utf8)
    await #expect(throws: EarthPreparationError.invalidDestination)
    {
        try await exporter.exportCity(collection: valid, directoryURL: destination, maximumJobs: 2, progress: { progress in
            if progress.completedModels == 1
            {
                do { try marker.write(to: destination, options: .withoutOverwriting) }
                catch { Issue.record(error) }
            }
        })
    }
    #expect(try Data(contentsOf: destination) == marker)
    #expect(try manager.contentsOfDirectory(atPath: parent.path).allSatisfy { !$0.hasSuffix(".partial") })
}

@Test func earthCityLateChoiceReusesStagedPages() async throws
{
    let parent = try preparationParent()
    defer { try? FileManager.default.removeItem(at: parent) }
    let collection = try await adjacentBlocks(parent, count: 1, largeTexture: true)
    let completed = Mutex<[Int]>([])
    let overviewID = Mutex<UInt64?>(nil)
    let result = try await EarthAssetExporter().exportCity(
        collection: collection,
        directoryURL: parent.appendingPathComponent("Blocks.messearth"),
        maximumJobs: 4,
        chooseLargeCity: { assessment in
            #expect(!assessment.isEstimate && assessment.limit == .page)
            #expect(completed.withLock { $0 } == [1])
            let contents = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
            let staging = try #require(contents.first { $0.pathExtension == "partial" })
            let overview = staging.appendingPathComponent(".pages/overview-1.bin")
            let attributes = try FileManager.default.attributesOfItem(atPath: overview.path)
            overviewID.withLock { $0 = attributes[.systemFileNumber] as? UInt64 }
            return .multiplePackages
        },
        progress: { value in completed.withLock { $0.append(value.completedModels) } }
    )
    let published = result.appendingPathComponent("Area-0001.messearth/overview-1.bin")
    let attributes = try FileManager.default.attributesOfItem(atPath: published.path)
    let original = try #require(overviewID.withLock { $0 })
    #expect(attributes[.systemFileNumber] as? UInt64 == original)
    #expect(completed.withLock { $0 } == [1])
}
