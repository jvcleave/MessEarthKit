internal import MessEarthAssetKit
import Darwin
import Foundation
import Synchronization

/// The parent owns reservations and IDs. A model occupies one slot from
/// admission through its last write, including time waiting for earlier IDs.
struct EarthCityJobs
{
    private enum Event: Sendable
    {
        case prepared(Int, EarthCityModel)
        case written(Int, EarthCityModel.Written)
    }

    struct RegionIDs
    {
        private var next = 1

        /// Retain the sparse start when available. A model with more than
        /// 4,096 pieces can push the next model beyond its usual start.
        mutating func reserve(modelID: Int, count: Int) throws -> Int
        {
            let maximum = Int(UInt32.max)
            let stride = EarthAssetCatalog.maximumRegions
            guard modelID > 0, count > 0 else { throw EarthPreparationError.invalidCollection }
            let start = modelID <= maximum / stride ? max(next, (modelID - 1) * stride + 1) : next
            guard count <= maximum - start + 1 else { throw EarthAssetExportError.capacityExceeded }
            next = start + count
            return start
        }
    }

    let collection: EarthPreparedCollection
    let maximumJobs: Int

    func run(
        maximumRegions: Int = Int.max,
        memoryBudget: () -> Int = availableBytes,
        prepare: @escaping @Sendable (Int) async throws -> EarthCityModel,
        write: @escaping @Sendable (EarthCityModel, Int) async throws -> EarthCityModel.Written,
        progress: @Sendable (EarthAssetExporter.Progress) -> Void
    ) async throws -> [EarthCityModel.Written]
    {
        // A success can already be queued when another worker fails. Stop
        // refilling immediately, even before group.next() reaches the error.
        let failure = Mutex<(any Error)?>(nil)
        @Sendable func checkRunning() throws
        {
            if let error = failure.withLock({ $0 }) { throw error }
            try Task.checkCancellation()
        }
        @Sendable func worker(_ operation: @Sendable () async throws -> Event) async throws -> Event
        {
            try checkRunning()
            do { return try await operation() }
            catch
            {
                throw failure.withLock
                { first in
                    if let first { return first }
                    first = error
                    return error
                }
            }
        }

        // Throwing out of this scope cancels and joins both kinds of child
        // before the caller's staging cleanup or access leases can run.
        return try await withThrowingTaskGroup(of: Event.self)
        { group in
            var queue: ArraySlice<EarthPreparedModel> = []
            var reservations: [Int: Int] = [:]
            var waiting: [Int: EarthCityModel] = [:]
            var results: [EarthCityModel.Written?] = []
            var nextToWrite = 0
            var completed = 0
            var previousID = 0
            var remainingRegions = maximumRegions
            var ids = RegionIDs()
            while completed < collection.modelCount
            {
                try checkRunning()
                while reservations.count < maximumJobs, results.count < collection.modelCount
                {
                    let ordinal = results.count
                    if queue.isEmpty
                    {
                        queue = try await collection.models(offset: ordinal, limit: min(64, collection.modelCount - ordinal))[...]
                    }
                    guard let model = queue.first, model.id > previousID else { throw EarthPreparationError.sourceChanged }
                    let bytes = try Self.reservation(model)
                    // Never skip a large model in favor of a later one. Its
                    // successors need its piece count to start encoding.
                    if !reservations.isEmpty, bytes > memoryBudget() - reservations.values.reduce(0, +) { break }
                    try checkRunning()
                    group.addTask
                    { @Sendable in
                        try await worker { .prepared(ordinal, try await prepare(model.id)) }
                    }
                    reservations[ordinal] = bytes
                    results.append(nil)
                    previousID = model.id
                    queue.removeFirst()
                }

                guard let event = try await group.next() else { throw EarthPreparationError.invalidCollection }
                try checkRunning()
                switch event
                {
                    case let .prepared(ordinal, model):
                        waiting[ordinal] = model
                        while let ready = waiting.removeValue(forKey: nextToWrite)
                        {
                            try checkRunning()
                            guard ready.pieces.count <= remainingRegions else { throw EarthAssetExportError.capacityExceeded }
                            remainingRegions -= ready.pieces.count
                            let firstID = try ids.reserve(modelID: ready.modelID, count: ready.pieces.count)
                            let index = nextToWrite
                            group.addTask
                            { @Sendable in
                                try await worker { .written(index, try await write(ready, firstID)) }
                            }
                            nextToWrite += 1
                        }
                    case let .written(ordinal, model):
                        results[ordinal] = model
                        reservations[ordinal] = nil
                        completed += 1
                        progress(.init(phase: .writing, completedModels: completed, totalModels: collection.modelCount))
                }
            }
            try checkRunning()
            return try results.map
            { result in
                guard let result else { throw EarthPreparationError.invalidCollection }
                return result
            }
        }
    }

    /// Reserve source and decoder copies, imported and compact geometry,
    /// remapping and optimizer scratch, two rasters and all four page writers.
    /// These estimates only govern overlap. Import and page limits still apply.
    static func reservation(_ model: EarthPreparedModel) throws -> Int
    {
        let estimate = model.estimate
        let geometry = estimate.geometryBufferBytes
        let textures = estimate.decodedTextureBytes
        guard model.sourceByteCount >= 0 else { throw EarthPreparationError.invalidCollection }
        let page = min(EarthAssetCatalog.maximumPackBytes, try EarthCaptureGeometryEstimate.sum(geometry, textures))
        var bytes = 16 * 1024 * 1024
        for (count, copies) in [(model.sourceByteCount, 2), (geometry, 6), (textures, 2), (page, 4)]
        {
            let size = try EarthCaptureGeometryEstimate.product(count, copies)
            bytes = try EarthCaptureGeometryEstimate.sum(bytes, size)
        }
        return bytes
    }

    /// Allow at most a quarter of RAM and half of currently free or
    /// reclaimable pages. If statistics are unavailable, admit one job.
    private static func availableBytes() -> Int
    {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &stats)
        { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count))
            { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return 0 }
        let pages = Int(stats.free_count) + Int(min(stats.inactive_count, stats.external_page_count))
        return min(Int(ProcessInfo.processInfo.physicalMemory / 4), pages * Int(getpagesize()) / 2)
    }
}
