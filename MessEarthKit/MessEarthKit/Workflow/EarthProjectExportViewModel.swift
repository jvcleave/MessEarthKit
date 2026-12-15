import Foundation
import MessEarthKit
import Observation

enum EarthProjectExportField: String, CaseIterable, Identifiable
{
    case vertexColors = "Vertex colors", textureCoordinates = "UV coordinates"
    case materials = "Materials", textures = "Textures"

    var id: Self { self }
    var keyPath: WritableKeyPath<EarthGLBExportOptions, Bool>
    {
        switch self
        {
            case .vertexColors: \.includeVertexColors
            case .textureCoordinates: \.includeTextureCoordinates
            case .materials: \.includeMaterials
            case .textures: \.includeTextures
        }
    }
}

/// Project-retained worker with variant-scoped controls and durable results.
@MainActor
@Observable
final class EarthProjectExportViewModel
{
    @ObservationIgnored var onPublication: ((EarthProjectExportRecord) -> Void)?
    private(set) var isLoading = false
    private(set) var isLoadingHistory = false
    private(set) var isManagingHistory = false
    private(set) var isAddingToQueue = false
    var cancellationTitle: String { cancelQueued == nil ? "Cancel Export" : "Stop Queue" }
    var isBusy: Bool { isLoading || isManagingHistory || isAddingToQueue }
    private(set) var variantID: UUID?
    private(set) var status = ""
    private(set) var errorMessage: String?
    private(set) var historyError: String?
    private(set) var managementError: String?
    private(set) var history: [EarthProjectExportItem] = []
    private(set) var unrecordedExport: EarthProjectExportRecord?
    private(set) var lastCityExport: [UUID: String] = [:]
    private var cityNames: [UUID: String] = [:]

    func cityName(for id: UUID) -> String? { cityNames[id] }

    func setCityName(_ name: String?, for id: UUID)
    {
        guard !isBusy else { return }
        cityNames[id] = name.map { EarthExportFilename.removingSuffix($0, fileExtension: "messearth") }
    }

    private var manualNames: [UUID: String] = [:]

    func manualName(for id: UUID) -> String? { manualNames[id] }

    func setManualName(_ value: String?, for id: UUID)
    {
        guard !isBusy else { return }
        manualNames[id] = value.map { EarthExportFilename.removingSuffix($0, fileExtension: format(for: id).fileExtension) }
    }

    private var formats: [UUID: EarthExportFormat] = [:]
    private var optimizationChoices: [UUID: EarthExportOptimizationSettings] = [:]
    private var choices: [UUID: EarthGLBExportOptions] = [:]
    @ObservationIgnored private let service: EarthProjectExportService
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var jobID = UUID()
    @ObservationIgnored private var isCancelling = false
    @ObservationIgnored private var cancelQueued: (@MainActor () -> Void)?

    init(service: EarthProjectExportService) { self.service = service }

    var projectID: UUID { service.projectID }

    // Keep the GLB preference intact when a USDZ format restricts the available channels.
    private func requestedOptions(for variantID: UUID) -> EarthExportOptions
    { choices[variantID] ?? EarthExportOptions(includeNormals: false) }

    func options(for variantID: UUID) -> EarthExportOptions
    { format(for: variantID).deliveryOptions(requestedOptions(for: variantID)) }

    func format(for variantID: UUID) -> EarthExportFormat { formats[variantID] ?? .usdz }
    func optimization(for variantID: UUID) -> EarthExportOptimizationSettings { optimizationChoices[variantID] ?? .init() }

    func setFormat(_ format: EarthExportFormat, variantID: UUID)
    {
        guard !isBusy else { return }
        formats[variantID] = format
    }

    func setOptimization(_ settings: EarthExportOptimizationSettings, variantID: UUID)
    {
        guard !isBusy else { return }
        optimizationChoices[variantID] = settings
    }

    func setOption(_ field: EarthProjectExportField, included: Bool, variantID: UUID)
    {
        guard !isBusy else { return }
        guard field != .vertexColors || format(for: variantID).supportsVertexColors else { return }
        var value = requestedOptions(for: variantID)
        value[keyPath: field.keyPath] = included
        switch field
        {
            case .textures:
                if included { value.includeTextureCoordinates = true; value.includeMaterials = true }
            case .textureCoordinates, .materials:
                if !included { value.includeTextures = false }
            case .vertexColors: break
        }
        choices[variantID] = value
    }

    func exports(for variantID: UUID) -> [EarthProjectExportItem] { history.filter { $0.record.variantID == variantID } }

    func reloadHistory()
    {
        guard !isBusy, !isLoadingHistory else { return }
        isLoadingHistory = true
        historyTask = Task
        { [weak self, service] in
            defer { self?.isLoadingHistory = false; self?.historyTask = nil }
            do { self?.history = try await service.exports(); self?.historyError = nil }
            catch { self?.historyError = error.localizedDescription }
        }
    }

    func rename(_ record: EarthProjectExportRecord, to name: String)
    { updateHistory { [service] in try await service.rename(record, to: name) } }

    func renameDraft(for record: EarthProjectExportRecord) -> EarthExportRenameViewModel
    { EarthExportRenameViewModel(record: record, automaticName: { [service] in try await service.automaticName(for: record) }) }

    func delete(_ record: EarthProjectExportRecord)
    { updateHistory { [service] in try await service.delete(record) } }

    private func updateHistory(_ operation: @escaping @Sendable () async throws -> [EarthProjectExportItem])
    {
        guard !isBusy, !isLoadingHistory else { return }
        isManagingHistory = true
        managementError = nil
        Task
        {
            defer { isManagingHistory = false }
            do { history = try await operation(); historyError = nil }
            catch
            {
                managementError = error.localizedDescription
                do { history = try await service.exports(); historyError = nil }
                catch { historyError = error.localizedDescription }
            }
        }
    }

    func exportCity(
        variantID: UUID,
        stem: String,
        parent: URL,
        saveEdits: @escaping @MainActor () async throws -> Void,
        onFinished: @escaping @MainActor () async -> Void
    )
    {
        guard !isBusy else { return }
        let job = UUID()
        jobID = job
        self.variantID = variantID
        isLoading = true
        isCancelling = false
        errorMessage = nil
        status = "Preparing city package…"
        task = Task
        { [self] in
            defer { isLoading = false; task = nil }
            do
            {
                try await saveEdits()
                let url = try await service.exportCity(variantID: variantID, stem: stem, parent: parent, revealInFinder: true)
                { [weak self] value in
                    Task
                    { @MainActor [weak self] in
                        guard let self, jobID == job, isLoading, !isCancelling else { return }
                        status = value.completedModels == value.totalModels
                            ? "Verifying city package…"
                            : "Writing city models \(value.completedModels.formatted()) / \(value.totalModels.formatted())"
                    }
                }
                lastCityExport[variantID] = url.lastPathComponent
                status = "City package exported"
            }
            catch is CancellationError { status = "City export cancelled" }
            catch
            {
                status = "City export failed"
                switch error
                {
                    case EarthAssetExportError.unsupportedMaterial:
                        errorMessage = "City packages require opaque, unlit materials. Try GLB for this capture."
                    case EarthAssetExportError.capacityExceeded:
                        errorMessage = "This capture exceeds the city package limits. Try a smaller area or a lower detail level."
                    case EarthPreparationError.invalidDestination, EarthAppFilesError.invalidLocation:
                        errorMessage = "Choose a writable folder outside app storage and a new package name. Existing packages are kept."
                    case is EarthAssetExportError:
                        errorMessage = "The city package could not be validated. The source models are retained."
                    case is CocoaError:
                        errorMessage = EarthAppFilesError.storage.localizedDescription
                    default: errorMessage = error.localizedDescription
                }
            }
            jobID = UUID()
            await onFinished()
        }
    }

    func export(
        variantID: UUID,
        submittedName: String? = nil,
        saveEdits: @escaping @MainActor () async throws -> Void,
        onFinished: @escaping @MainActor () async -> Void
    )
    {
        guard !isBusy, !isLoadingHistory else { return }
        let requestedOptions = options(for: variantID)
        let requestedFormat = format(for: variantID)
        let requestedOptimization = optimization(for: variantID)
        let job = UUID()
        jobID = job
        self.variantID = variantID
        isLoading = true
        isCancelling = false
        errorMessage = nil
        unrecordedExport = nil
        status = "Preparing export…"
        task = Task
        { [weak self, service] in
            defer { self?.isLoading = false; self?.task = nil }
            do
            {
                try await saveEdits()
                try Task.checkCancellation()
                let result = try await service.export(variantID: variantID, options: requestedOptions, format: requestedFormat, optimization: requestedOptimization, submittedName: submittedName)
                { [weak self] progress in
                    Task
                    { @MainActor [weak self] in
                        guard let self, jobID == job, isLoading, !isCancelling else { return }
                        switch progress
                        {
                            case let .preparing(value):
                                status = value.phase == .inspecting
                                    ? "Preparing models: reading \(value.processedPlacements.formatted()) / \(value.totalPlacements.formatted())"
                                    : "Preparing models: \(value.completedModels.formatted()) written"
                            case let .exporting(value):
                                let action = value.phase == .checking ? "Checking models" : "Writing models"
                                status = "\(action): \(value.completedModels.formatted()) / \(value.totalModels.formatted())"
                        }
                    }
                }
                guard let self else { return }
                // A completed publication is durable even after a simultaneous Cancel.
                onPublication?(result.output)
                status = result.infoWarning ?? "Exported \(requestedFormat.rawValue)"
                do { history = try await service.exports(); historyError = nil }
                catch { historyError = error.localizedDescription }
            }
            catch
            {
                guard let self else { return }
                if error is CancellationError { status = "Export cancelled" }
                else
                {
                    status = "Export failed"
                    errorMessage = error.localizedDescription
                    if case let EarthProjectExportError.historyNotSaved(record, _) = error { unrecordedExport = record }
                }
            }
            await onFinished()
        }
    }

    func addToQueue(variantID: UUID, queue: EarthExportQueue, submittedName: String? = nil, saveEdits: @escaping @MainActor () async throws -> Void)
    {
        guard !isBusy, !isLoadingHistory, queue.canEdit else { return }
        let requestedOptions = options(for: variantID)
        let requestedFormat = format(for: variantID)
        let requestedOptimization = optimization(for: variantID)
        self.variantID = variantID
        isAddingToQueue = true
        errorMessage = nil
        status = "Adding to queue…"
        task = Task
        { [self, service] in
            defer { isAddingToQueue = false; task = nil }
            do
            {
                try await saveEdits()
                let request = try await service.queuedRequest(variantID: variantID, options: requestedOptions, format: requestedFormat, optimization: requestedOptimization, submittedName: submittedName)
                guard queue.canEdit else { throw EarthProjectCaptureError.workInProgress }
                if queue.containsPending(request) { status = "Already queued" }
                else if queue.enqueue(request) { status = "Added to queue" }
                else { status = "Could not add to queue"; errorMessage = queue.operationError }
            }
            catch { status = "Could not add to queue"; errorMessage = error.localizedDescription }
        }
    }

    func exportQueued(_ entry: EarthExportQueueEntry, cancel: @escaping @MainActor () -> Void, progress: @escaping @Sendable (EarthProjectExportProgress) -> Void) async throws -> EarthProjectExportResult
    {
        guard !isBusy, let exportID = entry.exportID else { throw EarthProjectCaptureError.workInProgress }
        variantID = entry.request.variantID
        isLoading = true
        isCancelling = false
        errorMessage = nil
        unrecordedExport = nil
        cancelQueued = cancel
        status = "Exporting queued variant…"
        defer { isLoading = false; cancelQueued = nil }
        do
        {
            // A project refresh may still own a history read between queue
            // entries. Join that read before starting the next export.
            if let historyTask { await historyTask.value }
            try Task.checkCancellation()
            let request = entry.request
            let result = try await service.export(variantID: request.variantID, options: request.options, format: request.format, optimization: request.optimization, queuedRequest: request, exportID: exportID, progress: progress)
            onPublication?(result.output)
            status = result.infoWarning ?? "Exported \(request.format.rawValue)"
            do { history = try await service.exports(); historyError = nil }
            catch { historyError = error.localizedDescription }
            return result
        }
        catch
        {
            status = error is CancellationError ? "Export cancelled" : "Export failed"
            errorMessage = error is CancellationError ? nil : error.localizedDescription
            if case let EarthProjectExportError.historyNotSaved(record, _) = error { unrecordedExport = record }
            throw error
        }
    }

    func cancel()
    {
        guard isLoading else { return }
        isCancelling = true
        status = "Cancelling export…"
        if let cancelQueued { cancelQueued() }
        else { task?.cancel() }
    }

    func reveal(_ record: EarthProjectExportRecord)
    {
        Task
        { [weak self, service] in
            do { try await service.reveal(record) }
            catch { self?.historyError = error.localizedDescription; self?.reloadHistory() }
        }
    }
}
