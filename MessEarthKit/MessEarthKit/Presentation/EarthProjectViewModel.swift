import AppKit
import Foundation
import MessEarthKit
import Observation

/// The library retains this owner, including its workflow, across navigation.
/// Form edits are queued independently of view/task lifetime.
@MainActor
@Observable
final class EarthProjectViewModel: Identifiable
{
    let id: UUID
    let downloads: EarthSourceDownloadViewModel
    let preview: EarthRegionPreviewViewModel
    let export: EarthProjectExportViewModel
    private(set) var searchChoices: [EarthMapSearchResult] = []
    private(set) var searchHighlight: Int?
    private(set) var searchMessage: String?
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private let placeLookup = EarthLocationLookup()
    var searchIsOpen: Bool { suggestionTask != nil || !searchChoices.isEmpty || searchMessage != nil }
    private(set) var searchAddress: String
    private(set) var searchResult: EarthMapSearchResult?
    private(set) var locations: [EarthLocationRecord]
    private(set) var editingLocationID: UUID?
    let workspace: EarthProjectWorkspaceState
    var expandedLocationIDs: Set<UUID> { workspace.expanded }
    var browsedLocation: EarthLocationRecord?
    {
        guard let id = workspace.selection?.locationID else { return nil }
        return locations.first { $0.id == id }
    }

    private(set) var mapFocus: EarthProjectMapFocus?
    var mapCenter: EarthGeographicOrigin?
    private(set) var locationDraft: EarthLocationDraft?
    private(set) var resolvingName = false
    private(set) var nameSuggestions: [EarthLocationName] = []
    private var followsSuggestedName = false
    private(set) var namingError: String?
    @ObservationIgnored private var namingTask: Task<Void, Never>?
    var hasAreaDraft: Bool { locationDraft != nil || areaAdjustment != nil }
    var hasChangedArea: Bool
    {
        if let locationDraft { return locationDraft.initial != locationDraft.location }
        if let areaAdjustment { return areaAdjustment.expectedArea != areaAdjustment.area }
        return false
    }

    private(set) var areaAdjustment: EarthLocationAreaAdjustment?
    var editingLocation: EarthLocationRecord?
    {
        guard let original = locations.first(where: { $0.id == editingLocationID }) else { return nil }
        if let areaAdjustment, areaAdjustment.locationID == original.id { return areaAdjustment.editingLocation(original) }
        return original
    }

    private(set) var mapEdit = EarthMapAreaEditing()
    var displayedLocationArea: EarthLocationArea?
    {
        if mapEdit.locationID == selectedEditor?.id, let preview = mapEdit.preview { return preview }
        return selectedEditor?.area
    }

    var captures: [EarthProjectCaptureVariant] { locations.flatMap(\.variants) }
    private(set) var modifiedAt: Date
    private(set) var savedQuery: String
    var cardLocation: EarthLocationRecord?
    {
        locations.first { $0.id == workspace.lastLocationID } ?? locations.first { $0.id == editingLocationID } ?? locations.first
    }

    var variantCount: Int { locations.reduce(0) { $0 + $1.variants.count } }
    private(set) var title: String
    var displayTitle: String
    {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled Project" : name
    }

    private(set) var selectedCaptureID: UUID?
    private(set) var captureStatuses: [UUID: EarthProjectCaptureStatus] = [:]
    private(set) var operationCaptureID: UUID?
    private var revealErrors: [UUID: String] = [:]
    private(set) var savedStatus: String
    private(set) var isSaving = false
    private(set) var persistenceError: String?
    private(set) var prepared: EarthPreparedCollection?
    private(set) var confirmation: EarthConfirmedSelection?
    private(set) var mapInputError: String?
    private(set) var phase: EarthProjectJobPhase = .idle
    private(set) var jobError: String?
    private(set) var progressText = ""
    private var jobFailureStatus = "Operation failed"
    @ObservationIgnored private let captureService: EarthProjectCaptureService
    @ObservationIgnored private let settings: EarthSettingsViewModel
    private let downloadQueue: EarthDownloadQueue
    @ObservationIgnored private var jobTask: Task<Void, Never>?
    @ObservationIgnored private var jobID = UUID()
    @ObservationIgnored private let store: EarthProjectStore
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSearch: String?
    @ObservationIgnored private var pendingTitle: String?
    @ObservationIgnored private var captureStatusRevisions: [UUID: UInt64] = [:]
    private var hasPendingEdits: Bool { pendingSearch != nil || pendingTitle != nil }

    init(opened: EarthOpenedProject, store: EarthProjectStore, appFiles: EarthAppFiles, settings: EarthSettingsViewModel, downloadQueue: EarthDownloadQueue, preparationGate: EarthPreparationGate)
    {
        id = opened.record.id
        modifiedAt = opened.record.modifiedAt
        savedQuery = opened.record.searchAddress
        searchAddress = opened.record.searchAddress
        searchResult = opened.record.searchResult
        locations = opened.record.locations
        editingLocationID = opened.record.editingLocationID
        workspace = EarthProjectWorkspaceState(record: opened.record, preferences: settings.settings?.workspaces?[opened.record.id])
        { [weak settings, projectID = opened.record.id] preferences in
            settings?.setWorkspace(preferences, projectID: projectID)
        }
        title = opened.record.title
        selectedCaptureID = opened.record.selectedCaptureID
        savedStatus = opened.status
        prepared = opened.prepared
        mapCenter = opened.record.searchResult?.origin ?? opened.record.editingLocation?.area.center
        self.store = store
        self.settings = settings
        self.downloadQueue = downloadQueue
        let location = EarthLocationLookup()
        let sources = EarthSourceDownloadService(appFiles: appFiles, projectID: opened.record.id, observer: settings.usage.requestObserver)
        let models = EarthModelPreparationService(appFiles: appFiles, projectID: opened.record.id, gate: preparationGate)
        captureService = EarthProjectCaptureService(
            id: opened.record.id,
            files: appFiles,
            store: store,
            lookup: { address in
                let result = try await location.resolve(address: address)
                return try EarthMapSearchResult(address: address, title: result.title, origin: EarthGeographicOrigin(latitude: result.latitude, longitude: result.longitude))
            },
            acquire: { archive, key, progress in
                try await sources.download(request: archive.request, apiKey: key, directoryURL: archive.directoryURL, resuming: true, progress: progress)
            },
            prepare: { archive, profile, progress in try await models.prepare(archive: archive, profile: profile, progress: progress) }
        )
        downloads = EarthSourceDownloadViewModel(observer: settings.usage.requestObserver, appFiles: appFiles, projectID: opened.record.id)
        downloads.restore(opened.archive)
        preview = EarthRegionPreviewViewModel(service: EarthRegionPreviewService(projectID: opened.record.id, files: appFiles, store: store))
        export = EarthProjectExportViewModel(service: EarthProjectExportService(
            projectID: opened.record.id,
            files: appFiles,
            store: store,
            prepare: { archive, profile, progress in try await models.prepare(archive: archive, profile: profile, progress: progress) }
        ))
        refreshMapSelection()
        updateCaptureStatus()
        if let center = mapCenter { mapFocus = .init(center: center) }
        export.reloadHistory()
    }

    var status: String
    {
        if persistenceError != nil { return "Changes not saved" }
        if phase != .idle { return phase.title }
        if hasActiveDownloads { return "Downloads in progress" }
        if jobError != nil { return jobFailureStatus }
        if export.isLoading { return "Exporting model" }
        if preview.isLoading { return "Loading preview" }
        if preview.errorMessage != nil { return "Preview unavailable" }
        return savedStatus
    }

    func setAddress(_ value: String)
    {
        guard !isBusy, searchAddress != value else { return }
        searchAddress = value
        searchResult = nil
        guard addressValidation == nil else { dismissSearch(); return }
        pendingSearch = value
        savePendingEdits()
        requestChoices(submitting: false)
    }

    func dismissSearch()
    {
        suggestionTask?.cancel()
        suggestionTask = nil
        searchChoices = []
        searchHighlight = nil
        searchMessage = nil
    }

    func moveSearchHighlight(_ delta: Int) -> Bool
    {
        guard !searchChoices.isEmpty else { return false }
        let current = searchHighlight ?? (delta > 0 ? -1 : searchChoices.count)
        searchHighlight = min(searchChoices.count - 1, max(0, current + delta))
        return true
    }

    private func requestChoices(submitting: Bool)
    {
        dismissSearch()
        let address = searchAddress
        guard addressValidation == nil, address.trimmingCharacters(in: .whitespacesAndNewlines).count >= (submitting ? 1 : 3) else { return }
        suggestionTask = Task
        { [weak self, placeLookup] in
            do
            {
                if !submitting { try await Task.sleep(for: .milliseconds(350)) }
                let results = try await placeLookup.choices(address: address)
                try Task.checkCancellation()
                guard let self, searchAddress == address else { return }
                suggestionTask = nil
                searchChoices = results
                if results.isEmpty { searchMessage = "No matches. Try another place or enter coordinates." }
                else if submitting, results.count == 1 { chooseSearchResult(results[0]) }
                else if submitting { searchMessage = "Choose a result." }
            }
            catch
            {
                guard !Task.isCancelled, let self, searchAddress == address else { return }
                suggestionTask = nil
                searchMessage = error.localizedDescription
            }
        }
    }

    var titleValidation: String? { title.utf8.count > 512 ? "Keep the project name within 512 bytes." : nil }
    var addressValidation: String? { searchAddress.utf8.count > 4096 ? "Keep the search within 4096 bytes." : nil }

    func setTitle(_ value: String)
    {
        guard !isBusy, title != value else { return }
        title = value
        guard titleValidation == nil else { return }
        pendingTitle = value
        savePendingEdits()
    }

    private func editLocation(_ change: (inout EarthLocationEdit) -> Void)
    {
        guard !isBusy, let target = selectedEditor else { return }
        var edit = target.edit
        change(&edit)
        if var draft = locationDraft
        {
            let changedArea = draft.location.area != edit.area
            let moved = draft.location.area.center != edit.area.center
            let usedCoordinates = draft.location.name == .custom(EarthLocationDraft.coordinates(draft.location.area.center))
            draft.location.area = edit.area
            draft.location.name = moved && usedCoordinates ? .custom(EarthLocationDraft.coordinates(edit.area.center)) : edit.name
            locationDraft = draft
            if changedArea
            {
                nameSuggestions = []
                if followsSuggestedName || resolvingName { restoreAutomaticLocationName() }
                else if moved, case .automatic = edit.name { restoreAutomaticLocationName() }
            }
        }
        else if var adjustment = areaAdjustment
        {
            adjustment.area = edit.area
            areaAdjustment = adjustment
        }
        refreshMapSelection()
    }

    func chooseSuggestedName(_ name: EarthLocationName)
    {
        guard locationDraft != nil, !isBusy else { return }
        stopNaming()
        locationDraft?.location.name = name
        refreshMapSelection()
    }

    func setLocationTitle(_ value: String)
    {
        guard let locationDraft, locationDraft.location.title != value, !isBusy else { return }
        stopNaming()
        editLocation { $0.title = value }
    }

    private func stopNaming()
    {
        followsSuggestedName = false
        namingTask?.cancel()
        namingTask = nil
        resolvingName = false
        namingError = nil
    }

    func useCoordinates()
    {
        if let center = locationDraft?.location.area.center { setLocationTitle(EarthLocationDraft.coordinates(center)) }
    }

    func useMapCenter()
    {
        if let mapCenter { editLocation { $0.area.center = mapCenter } }
    }

    func canRenameLocation(_ locationID: UUID) -> Bool
    { !isBusy && areaAdjustment == nil && !locationHasActiveDownloads(locationID) }

    func prepareLocationRename(_ locationID: UUID, onReady: @escaping @MainActor (EarthLocationRenameViewModel) -> Void)
    {
        guard canRenameLocation(locationID) else { return }
        let job = begin(.editingLocation)
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let record = try await store.record(id: id)
                try Task.checkCancellation()
                guard let location = record.locations.first(where: { $0.id == locationID })
                else { throw EarthProjectStoreError.locationNotFound }
                onReady(EarthLocationRenameViewModel(projectID: id, location: location, store: store, lookup: {
                    try await EarthCityLookup().suggestions(area: location.area, search: record.searchResult)
                }, onSaved: { [weak self] in self?.adoptEditor($0) }))
            }
            catch
            {
                jobError = error is CancellationError ? nil : error.localizedDescription
                jobFailureStatus = "Location rename unavailable"
            }
        }
    }

    func restoreAutomaticLocationName()
    {
        guard let draft = locationDraft else { return }
        stopNaming()
        resolvingName = true
        followsSuggestedName = true
        let search = searchResult
        namingTask = Task
        { [weak self] in
            do
            {
                try await Task.sleep(for: .milliseconds(300))
                let values = try await EarthCityLookup().suggestions(area: draft.location.area, search: search)
                try Task.checkCancellation()
                guard let self, locationDraft?.location.id == draft.location.id else { return }
                nameSuggestions = values
                if let first = values.first { locationDraft?.location.name = first }
                resolvingName = false
                refreshMapSelection()
            }
            catch
            {
                guard !Task.isCancelled, let self else { return }
                resolvingName = false
                namingError = "Could not find a place name. Retry Auto, use coordinates or enter a name."
            }
        }
    }

    func setWidth(_ value: String) { editLocation { $0.area.widthMeters = value } }
    func setHeight(_ value: String) { editLocation { $0.area.heightMeters = value } }

    func beginMapAreaEdit(kind: EarthMapAreaDrag, start: EarthGeographicOrigin)
    {
        guard !isBusy, canEditCurrentLocation, let location = selectedEditor else { return }
        do { try mapEdit.begin(location: location, kind: kind, start: start); mapInputError = nil }
        catch { mapInputError = error.localizedDescription }
    }

    func updateMapAreaEdit(to point: EarthGeographicOrigin) { mapEdit.update(to: point) }

    @discardableResult
    func finishMapAreaEdit() -> Bool
    {
        guard mapEdit.isEditing else { return false }
        do
        {
            let area = try mapEdit.finish(location: selectedEditor)
            editLocation { $0.area = area }
            return selectedEditor?.area == area
        }
        catch { mapInputError = error.localizedDescription; return false }
    }

    func cancelMapAreaEdit() { mapEdit.cancel() }

    var isBusy: Bool { phase != .idle || preview.isLoading || export.isBusy || mapEdit.isEditing }
    var canMoveStorage: Bool { !hasAreaDraft && !isBusy && !isSaving && !hasPendingEdits && persistenceError == nil && !hasActiveDownloads && !export.isLoadingHistory }
    var canAddVariant: Bool { browsedLocation.map(canBeginVariant) ?? false }

    func canBeginVariant(_ parent: EarthLocationRecord) -> Bool
    {
        guard !isBusy, !hasAreaDraft else { return false }
        return !locationHasActiveDownloads(parent.id) && (try? EarthConfirmedSelection(location: parent)) != nil
    }

    var canApplyAreaAdjustment: Bool { confirmation != nil && areaAdjustment != nil && !isBusy }
    var hasAPIKey: Bool { !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var selectedCapture: EarthProjectCaptureVariant? { captures.first { $0.id == selectedCaptureID } }

    func downloadJob(_ captureID: UUID) -> EarthDownloadJob?
    {
        guard let job = downloadQueue.jobs[.init(projectID: id, variantID: captureID)],
              captures.first(where: { $0.id == captureID })?.capture.id == job.sourceID else { return nil }
        return job
    }

    var hasActiveDownloads: Bool { captures.contains { downloadJob($0.id)?.phase.isActive == true } }
    var canEditCurrentLocation: Bool
    {
        if locationDraft != nil { return true }
        return editingLocationID.map { !locationHasActiveDownloads($0) } ?? true
    }

    func locationHasActiveDownloads(_ locationID: UUID) -> Bool
    { locations.first(where: { $0.id == locationID })?.variants.contains { downloadJob($0.id)?.phase.isActive == true } == true }

    func canDeleteLocation(_ locationID: UUID) -> Bool
    { !isBusy && !isSaving && !locationHasActiveDownloads(locationID) }

    func canDeleteCapture(_ captureID: UUID) -> Bool
    { !isBusy && !isSaving && downloadJob(captureID)?.phase.isActive != true }

    func canDownload(_ captureID: UUID) -> Bool
    { !isBusy && areaAdjustment == nil && hasAPIKey && downloadJob(captureID)?.phase.isActive != true && captureStatuses[captureID]?.archive?.state != .downloaded }

    func pauseDownload(_ captureID: UUID)
    { downloadQueue.pause(.init(projectID: id, variantID: captureID)) }

    var canChangeWorkspaceSelection: Bool
    {
        !mapEdit.isEditing && phase != .editingLocation && phase != .addingVariant
    }

    var selectedEditor: EarthLocationRecord?
    {
        if let locationDraft { return locationDraft.location }
        guard areaAdjustment != nil, case let .location(id) = workspace.selection, id == editingLocationID else { return nil }
        return editingLocation
    }

    func selectWorkspaceRow(_ row: EarthWorkspaceSelection)
    {
        guard canChangeWorkspaceSelection else { return }
        guard row != workspace.selection else { return }
        leaveArea
        { [weak self] in
            guard let self else { return }
            workspace.select(row, in: locations)
            if row == .exportedFiles { workspace.revealInspector() }
        }
    }

    func setLocationExpanded(_ expanded: Bool, locationID: UUID)
    {
        guard locations.contains(where: { $0.id == locationID }) else { return }
        workspace.setExpanded(expanded, locationID: locationID)
    }

    var canAddLocation: Bool { mapCenter != nil && !isBusy && !hasAreaDraft }

    func beginVariant()
    {
        guard let location = browsedLocation else { return }
        beginVariant(at: location.id)
    }

    func beginVariant(at id: UUID)
    {
        guard let location = locations.first(where: { $0.id == id }), canBeginVariant(location) else { return }
        workspace.select(.location(location.id), in: locations)
        workspace.revealInspector()
        if workspace.variantDetail == nil { workspace.variantDetail = location.nextVariantDetail }
    }

    func addLocation()
    {
        guard let center = mapCenter, !isBusy, !hasAreaDraft else { return }
        beginDraft(.init(center: center))
        restoreAutomaticLocationName()
    }

    func startArea(_ location: EarthLocationRecord, copying: Bool)
    {
        guard !isBusy, !hasAreaDraft, copying || (!location.isFrozen && !locationHasActiveDownloads(location.id)) else { return }
        beginDraft(.init(location: location, copying: copying))
    }

    private func beginDraft(_ draft: EarthLocationDraft)
    {
        workspace.cancelVariant()
        dismissSearch()
        nameSuggestions = []
        locationDraft = draft
        workspace.revealInspector()
        refreshMapSelection()
        focusArea(draft.location.area)
    }

    func frameLocation(_ id: UUID)
    {
        guard !hasAreaDraft, canChangeWorkspaceSelection, let location = locations.first(where: { $0.id == id }) else { return }
        if workspace.selection?.locationID != id { selectWorkspaceRow(.location(id)) }
        else { focusArea(location.area) }
    }

    private func focusArea(_ area: EarthLocationArea)
    {
        let request = try? area.request(detail: .standard)
        mapFocus = .init(center: area.center, width: request?.widthMeters ?? 1000, height: request?.depthMeters ?? 1000)
    }

    func leaveArea(then proceed: @escaping @MainActor () -> Void)
    {
        guard hasAreaDraft else { proceed(); return }
        guard !isBusy else { return }
        if hasChangedArea
        {
            let alert = NSAlert()
            alert.messageText = "Save changes to “" + (selectedEditor?.displayTitle ?? "Location") + "”?"
            alert.informativeText = "Discarding changes restores the saved area."
            alert.addButton(withTitle: areaAdjustment == nil ? "Save" : "Apply").isEnabled = canSaveLocation || canApplyAreaAdjustment
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            alert.addButton(withTitle: "Keep Editing").keyEquivalent = "\u{1b}"
            switch alert.runModal()
            {
                case .alertFirstButtonReturn:
                    if areaAdjustment != nil { applyAreaAdjustment(then: proceed) }
                    else { saveLocation(then: proceed) }
                    return
                case .alertSecondButtonReturn: break
                default: return
            }
        }
        discardDraft()
        proceed()
    }

    func discardDraft()
    {
        guard !isBusy else { return }
        stopNaming()
        locationDraft = nil
        mapEdit.cancel()
        cancelAreaAdjustment()
        refreshMapSelection()
        if let parent = browsedLocation { focusArea(parent.area) }
    }

    var canSaveLocation: Bool
    {
        guard let locationDraft, !isBusy, !resolvingName, namingError == nil else { return false }
        return (try? locationDraft.validate()) != nil
    }

    func saveLocation(then completion: @escaping @MainActor () -> Void = {})
    {
        guard canSaveLocation, let draft = locationDraft else { return }
        let job = begin(.editingLocation)
        jobTask = Task
        { [weak self] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let record = try await store.saveLocation(id: id, draft: draft)
                stopNaming()
                locationDraft = nil
                adoptEditor(record)
                workspace.select(.location(draft.location.id), in: locations)
                focusArea(draft.location.area)
                finish(job)
                completion()
            }
            catch { jobError = error.localizedDescription; jobFailureStatus = "Location could not be saved" }
        }
    }

    func canAdjustArea(_ locationID: UUID) -> Bool
    {
        guard !isBusy, areaAdjustment == nil, !locationHasActiveDownloads(locationID),
              let location = locations.first(where: { $0.id == locationID }), !location.variants.isEmpty else { return false }
        return location.variants.allSatisfy { captureStatuses[$0.id]?.canChangeArea == true }
    }

    func adjustLocationArea(_ locationID: UUID)
    {
        guard canAdjustArea(locationID) else { return }
        let job = begin(.editingLocation)
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let adjustment = try await store.areaAdjustment(id: id, locationID: locationID)
                let record = try await store.editLocation(id: id, locationID: adjustment.locationID)
                try Task.checkCancellation()
                adoptEditor(record)
                mapEdit.cancel()
                workspace.select(.location(locationID), in: locations)
                workspace.cancelVariant()
                workspace.revealInspector()
                areaAdjustment = adjustment
                refreshMapSelection()
                let request = try adjustment.area.request(detail: .standard)
                mapFocus = .init(center: adjustment.area.center, width: request.widthMeters, height: request.depthMeters)
            }
            catch { jobError = error is CancellationError ? nil : error.localizedDescription; jobFailureStatus = "Area adjustment unavailable" }
        }
    }

    func cancelAreaAdjustment()
    {
        guard !isBusy, areaAdjustment != nil else { return }
        mapEdit.cancel()
        areaAdjustment = nil
        refreshMapSelection()
        if let location = editingLocation, let request = try? location.area.request(detail: .standard)
        { mapFocus = .init(center: location.area.center, width: request.widthMeters, height: request.depthMeters) }
    }

    func canChangeVariantDetail(_ captureID: UUID) -> Bool
    { !isBusy && areaAdjustment == nil && downloadJob(captureID)?.phase.isActive != true && captureStatuses[captureID]?.canChangeDetail == true }

    func setVariantDetail(_ value: EarthProjectDetail, captureID: UUID)
    {
        guard canChangeVariantDetail(captureID), let variant = captures.first(where: { $0.id == captureID }), variant.detail != value else { return }
        let job = begin(.editingVariant, captureID: captureID)
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let record = try await store.changeVariantDetail(id: id, captureID: captureID, detail: value)
                adoptEditor(record)
                if selectedCaptureID == captureID { apply(opened: try await store.open(id: id), restoresEditor: false) }
                await refreshCaptureStatuses()
            }
            catch { await failed(error, job: job) }
        }
    }

    func renameVariant(_ variantID: UUID, name: String)
    {
        guard !isBusy, !hasAreaDraft, downloadJob(variantID)?.phase.isActive != true else { return }
        let job = begin(.editingVariant, captureID: variantID)
        jobTask = Task
        { [weak self] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                adoptEditor(try await store.renameVariant(id: id, variantID: variantID, name: name))
            }
            catch { jobError = error.localizedDescription; jobFailureStatus = "Rename failed" }
        }
    }

    func addVariant(_ locationID: UUID, detail: EarthProjectDetail, name: String)
    {
        guard canAddVariant, let parent = browsedLocation, parent.id == locationID,
              let confirmation = try? EarthConfirmedSelection(location: parent, detail: detail, name: name) else { return }
        let job = begin(.addingVariant)
        jobTask = Task
        { [weak self, captureService] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let archive = try await captureService.start(selection: confirmation)
                try await apply(archive: archive)
                if let selectedCaptureID
                {
                    workspace.select(.variant(locationID: locationID, variantID: selectedCaptureID), in: locations)
                    workspace.revealInspector()
                }
                operationCaptureID = selectedCaptureID
                prepared = nil
                preview.clear()
            }
            catch { await failed(error, job: job) }
        }
    }

    func captureStatus(_ captureID: UUID) -> String
    {
        if let job = downloadJob(captureID)
        {
            if job.phase.isActive { return job.phase.title }
            if job.errorMessage != nil { return job.progressText }
        }
        if operationCaptureID == captureID
        {
            if phase != .idle { return phase.title }
            if jobError != nil { return jobFailureStatus }
        }
        if let status = captureStatuses[captureID], status.archive == nil { return status.title }
        if selectedCaptureID == captureID
        {
            if preview.isLoading { return "Loading preview" }
            if preview.errorMessage != nil { return "Preview unavailable" }
            return savedStatus
        }
        return captureStatuses[captureID]?.title ?? "Checking files…"
    }

    @ObservationIgnored var onPreparation: ((EarthProjectCaptureVariant) -> Void)?

    var attentionVariants: [EarthProjectCaptureVariant]
    {
        captures.filter
        { variant in
            let job = downloadJob(variant.id)
            return job?.phase == .paused || job?.phase == .failed || captureError(variant.id) != nil ||
                (export.variantID == variant.id && export.errorMessage != nil)
        }
    }

    var activeVariants: [EarthProjectCaptureVariant]
    {
        captures.filter
        { variant in
            downloadJob(variant.id)?.phase.isActive == true ||
                (operationCaptureID == variant.id && phase != .idle) ||
                (selectedCaptureID == variant.id && preview.isLoading) ||
                (export.variantID == variant.id && export.isLoading)
        }
    }

    func captureError(_ captureID: UUID) -> String?
    {
        if let job = downloadJob(captureID), job.phase.isActive || job.errorMessage != nil { return job.errorMessage }
        if operationCaptureID == captureID, let jobError { return jobError }
        if selectedCaptureID == captureID, let error = preview.errorMessage { return error }
        if let error = revealErrors[captureID] { return error }
        // A retry supersedes the cached archive interruption. Fresh job failures
        // above still appear before the archive snapshot is refreshed.
        if operationCaptureID == captureID, phase == .downloading { return nil }
        return captureStatuses[captureID]?.errorMessage
    }

    func refreshCaptureStatuses() async
    {
        let expectedCaptures = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0.capture) })
        let expectedRevisions = captureStatusRevisions
        do
        {
            let statuses = try await store.captureStatuses(id: id)
            try Task.checkCancellation()
            for variant in captures where expectedCaptures[variant.id] == variant.capture && captureStatusRevisions[variant.id] == expectedRevisions[variant.id]
            { captureStatuses[variant.id] = statuses[variant.id] }
        }
        catch is CancellationError { }
        catch
        {
            for variant in captures where expectedCaptures[variant.id] == variant.capture && captureStatusRevisions[variant.id] == expectedRevisions[variant.id]
            { captureStatuses[variant.id] = .init(archive: nil, errorMessage: error.localizedDescription) }
        }
    }

    func revealCapture(_ captureID: UUID, preparedModels: Bool = false)
    {
        guard captures.contains(where: { $0.id == captureID }) else { return }
        revealErrors[captureID] = nil
        Task
        { [weak self, captureService] in
            do { try await captureService.revealCapture(captureID, preparedModels: preparedModels) }
            catch { self?.revealErrors[captureID] = error.localizedDescription }
        }
    }

    func retrySave() { savePendingEdits() }

    func deleteProject() async throws
    {
        guard !isBusy, !hasActiveDownloads else { throw EarthProjectCaptureError.workInProgress }
        let job = begin(.deleting)
        defer { finish(job) }
        if let saveTask { await saveTask.value }
        preview.clear()
        try await store.deleteProject(id: id)
    }

    func deleteCapture(_ captureID: UUID) async throws
    {
        guard canDeleteCapture(captureID) else { throw EarthProjectCaptureError.workInProgress }
        let job = begin(.deleting, captureID: captureID)
        defer { finish(job) }
        do
        {
            try await flushEdits()
            let record = try await store.deleteCapture(id: id, captureID: captureID)
            await adoptAfterDeletion(record)
        }
        catch
        {
            if let record = try? await store.record(id: id) { await adoptAfterDeletion(record) }
            if !captures.contains(where: { $0.id == captureID }) { operationCaptureID = nil }
            jobError = error.localizedDescription
            jobFailureStatus = "Deletion failed"
            throw error
        }
    }

    func deleteLocation(_ locationID: UUID) async throws
    {
        guard canDeleteLocation(locationID) else { throw EarthProjectCaptureError.workInProgress }
        let job = begin(.deleting)
        defer { finish(job) }
        do
        {
            try await flushEdits()
            let record = try await store.deleteLocation(id: id, locationID: locationID)
            await adoptAfterDeletion(record)
        }
        catch
        {
            if let record = try? await store.record(id: id) { await adoptAfterDeletion(record) }
            jobError = error.localizedDescription
            jobFailureStatus = "Deletion failed"
            throw error
        }
    }

    private func adoptAfterDeletion(_ record: EarthProjectRecord) async
    {
        preview.clear()
        adoptEditor(record)
        selectedCaptureID = record.selectedCaptureID
        downloads.restore(nil)
        prepared = nil
        savedStatus = captures.isEmpty ? "Draft" : "Unavailable"
        let retainedIDs = Set(captures.map(\.id))
        captureStatuses = captureStatuses.filter { retainedIDs.contains($0.key) }
        captureStatusRevisions = captureStatusRevisions.filter { retainedIDs.contains($0.key) }
        revealErrors = revealErrors.filter { retainedIDs.contains($0.key) }
        await refreshCaptureStatuses()
        do { apply(opened: try await store.open(id: id), restoresEditor: false) }
        catch
        {
            if let selectedCaptureID { captureStatuses[selectedCaptureID] = .init(archive: nil, errorMessage: error.localizedDescription) }
        }
    }

    func selectCapture(_ captureID: UUID, onSelected: @escaping @MainActor () -> Void)
    {
        guard !isBusy, captures.contains(where: { $0.id == captureID }) else { return }
        cancelAreaAdjustment()
        if selectedCaptureID == captureID
        {
            onSelected()
            return
        }
        let job = begin(.selectingCapture, captureID: captureID)
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let opened = try await store.selectCapture(id: id, captureID: captureID)
                guard jobID == job else { return }
                preview.clear()
                // The atomic selection has committed. Adopt it even if Cancel
                // arrived during that write; keep any newer editor values.
                apply(opened: opened, restoresEditor: true)
                finish(job)
                if !Task.isCancelled { onSelected() }
            }
            catch
            {
                if !(error is CancellationError)
                {
                    jobError = error.localizedDescription
                    jobFailureStatus = "Capture unavailable"
                }
            }
        }
    }

    /// Explicitly reopen recorded artifacts rather than retrying retained catalog
    /// values. Flush local edits first; refresh never starts network acquisition.
    func refresh(onRefreshed: @escaping @MainActor () -> Void)
    {
        guard !isBusy else { return }
        let job = begin(.refreshing)
        preview.clear()
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                if hasPendingEdits { savePendingEdits() }
                if let saveTask { await saveTask.value }
                guard !hasPendingEdits else { throw EarthAppFilesError.storage }
                let opened = try await store.open(id: id)
                try Task.checkCancellation()
                guard jobID == job else { throw CancellationError() }
                apply(opened: opened, restoresEditor: true)
                await refreshCaptureStatuses()
                try Task.checkCancellation()
                persistenceError = nil
                progressText = "Project refreshed"
                // Let the callback start an offline preparation/preview job.
                finish(job)
                onRefreshed()
            }
            catch
            {
                if !(error is CancellationError)
                {
                    jobError = error.localizedDescription
                    jobFailureStatus = "Refresh failed"
                }
            }
        }
    }

    func updateMap()
    {
        guard !isBusy else { return }
        if searchChoices.count == 1 { chooseSearchResult(searchChoices[0]) }
        else if !searchChoices.isEmpty { searchMessage = "Choose a result." }
        else if let searchResult, searchResult.address == searchAddress { chooseSearchResult(searchResult) }
        else { requestChoices(submitting: true) }
    }

    func chooseSearchResult(_ choice: EarthMapSearchResult)
    {
        guard !isBusy, choice.address == searchAddress else { return }
        dismissSearch()
        let address = searchAddress
        let job = begin(.resolving)
        jobTask = Task
        { [weak self, captureService] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let result = try await captureService.search(address: address, choice: choice)
                try Task.checkCancellation()
                guard jobID == job, searchAddress == address else { return }
                searchResult = result
                mapCenter = result.origin
                mapFocus = .init(center: result.origin)
            }
            catch
            {
                jobError = error is CancellationError ? nil : error.localizedDescription
                jobFailureStatus = "Address lookup failed"
            }
        }
    }

    func applyAreaAdjustment(then completion: @escaping @MainActor () -> Void = {})
    {
        guard canApplyAreaAdjustment, let adjustment = areaAdjustment else { return }
        let job = begin(.editingLocation)
        jobTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { finish(job) }
            do
            {
                try await flushEdits()
                let record = try await store.applyAreaAdjustment(id: id, adjustment: adjustment)
                areaAdjustment = nil
                if record.captureLocation?.id == adjustment.locationID { preview.clear() }
                apply(opened: try await store.open(id: id), restoresEditor: true)
                await refreshCaptureStatuses()
                finish(job)
                completion()
            }
            catch { await failed(error, job: job) }
        }
    }

    func enqueueDownload(_ captureID: UUID)
    {
        guard canDownload(captureID), let variant = captures.first(where: { $0.id == captureID }),
              let archive = captureStatuses[captureID]?.archive else { return }
        let key = settings.apiKey
        let job = EarthDownloadJob(id: .init(projectID: id, variantID: captureID), generation: UUID(), locationID: variant.locationID, sourceID: variant.capture.id)
        let service = captureService
        let accepted = downloadQueue.enqueue(
            job: job,
            download: { [weak self] progress in
                guard let self else { throw CancellationError() }
                try await self.flushEdits()
                return try await service.download(variantID: captureID, archive: archive, apiKey: key, progress: progress)
            },
            prepare: { archive, progress in try await service.prepareModels(variantID: captureID, archive: archive, progress: progress) },
            onDownloaded: { [weak self] archive in self?.adoptDownloadedArchive(archive, job: job) },
            onFinished: { [weak self] in await self?.refreshDownloadResult(job) }
        )
        if accepted
        {
            captureStatusRevisions[captureID, default: 0] &+= 1
            if operationCaptureID == captureID { jobError = nil }
        }
    }

    private func adoptDownloadedArchive(_ archive: EarthSourceArchive, job: EarthDownloadJob)
    {
        guard downloadJob(job.id.variantID)?.generation == job.generation else { return }
        captureStatusRevisions[job.id.variantID, default: 0] &+= 1
        captureStatuses[job.id.variantID] = .init(archive: archive, errorMessage: nil)
        if selectedCaptureID == job.id.variantID
        {
            downloads.restore(archive)
            savedStatus = "Downloaded"
        }
    }

    private func refreshDownloadResult(_ job: EarthDownloadJob) async
    {
        let variantID = job.id.variantID
        guard downloadJob(variantID)?.generation == job.generation else { return }
        do
        {
            let opened = try await store.openVariant(id: id, variantID: variantID)
            let statuses = try await store.captureStatuses(id: id)
            guard downloadJob(variantID)?.generation == job.generation,
                  opened.variant.capture.id == job.sourceID,
                  let locationIndex = locations.firstIndex(where: { $0.id == opened.location.id }),
                  let variantIndex = locations[locationIndex].variants.firstIndex(where: { $0.id == variantID }) else { return }
            locations[locationIndex].variants[variantIndex] = opened.variant
            if opened.prepared?.state == .ready, downloadJob(variantID)?.phase == .complete
            { onPreparation?(opened.variant) }
            captureStatuses[variantID] = statuses[variantID]
            captureStatusRevisions[variantID, default: 0] &+= 1
            if selectedCaptureID == variantID
            {
                downloads.restore(opened.archive)
                prepared = opened.prepared
                savedStatus = opened.prepared?.state == .ready ? "Ready" : EarthProjectCaptureStatus(archive: opened.archive, errorMessage: opened.archive.interruptionReason).title
            }
        }
        catch
        {
            guard downloadJob(variantID)?.generation == job.generation else { return }
            captureStatuses[variantID] = .init(archive: nil, errorMessage: error.localizedDescription)
        }
    }

    func exportStem(for variant: EarthProjectCaptureVariant, city: Bool = false) -> String
    {
        if let manual = city ? export.cityName(for: variant.id) : export.manualName(for: variant.id) { return manual }
        guard let location = locations.first(where: { $0.id == variant.locationID }) else { return "" }
        let naming = settings.settings?.exportFilename ?? EarthExportFilename()
        return naming.stem(
            project: displayTitle,
            location: location.name,
            variant: variant.customName,
            request: variant.capture.request,
            detail: variant.detail,
            format: city ? nil : export.format(for: variant.id),
            options: export.options(for: variant.id)
        )
    }

    func exportCity(_ variantID: UUID, stem: String)
    {
        guard !isBusy, downloadJob(variantID)?.phase.isActive != true,
              captureStatuses[variantID]?.archive?.state == .downloaded,
              let name = try? EarthExportFilename.cityPackageName(stem) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder outside app storage for \(name). Existing packages are kept."
        panel.prompt = "Export City"
        guard panel.runModal() == .OK, let parent = panel.url, !isBusy,
              downloadJob(variantID)?.phase.isActive != true else { return }
        export.exportCity(variantID: variantID, stem: stem, parent: parent, saveEdits: { [weak self] in
            guard let self else { throw CancellationError() }
            try await flushEdits()
        }, onFinished: { [weak self] in await self?.refreshAfterExport(variantID) })
    }

    func exportVariant(_ variantID: UUID, submittedName: String)
    {
        guard !isBusy, downloadJob(variantID)?.phase.isActive != true, captureStatuses[variantID]?.archive?.state == .downloaded else { return }
        export.export(variantID: variantID, submittedName: submittedName, saveEdits: { [weak self] in
            guard let self else { throw CancellationError() }
            try await flushEdits()
        }, onFinished: { [weak self] in await self?.refreshAfterExport(variantID) })
    }

    func addExportToQueue(_ variantID: UUID, queue: EarthExportQueue, submittedName: String)
    {
        guard !isBusy, downloadJob(variantID)?.phase.isActive != true,
              captureStatuses[variantID]?.archive?.state == .downloaded else { return }
        export.addToQueue(variantID: variantID, queue: queue, submittedName: submittedName)
        { [weak self] in
            guard let self else { throw CancellationError() }
            try await flushEdits()
        }
    }

    func exportQueued(_ entry: EarthExportQueueEntry, cancel: @escaping @MainActor () -> Void, progress: @escaping @Sendable (EarthProjectExportProgress) -> Void) async throws -> EarthProjectExportResult
    {
        let variantID = entry.request.variantID
        guard !isBusy, downloadJob(variantID)?.phase.isActive != true else { throw EarthProjectCaptureError.workInProgress }
        try await flushEdits()
        do
        {
            let result = try await export.exportQueued(entry, cancel: cancel, progress: progress)
            await refreshAfterExport(variantID)
            return result
        }
        catch
        {
            await refreshAfterExport(variantID)
            throw error
        }
    }

    private func refreshAfterExport(_ variantID: UUID) async
    {
        // Offline preparation may have committed even if export was cancelled.
        // Refresh independently of the cancelled worker before enabling actions.
        let reload = Task { [store, id] in try await store.open(id: id) }
        do
        {
            let opened = try await reload.value
            apply(opened: opened, restoresEditor: !hasPendingEdits && persistenceError == nil, refreshesExportHistory: false)
            if opened.record.captures.first(where: { $0.id == variantID })?.preparation != nil
            { downloadQueue.forgetFinishedJob(.init(projectID: id, variantID: variantID)) }
        }
        catch { persistenceError = error.localizedDescription }
    }

    func preparePreview(onPrepared: @escaping @MainActor () -> Void)
    {
        guard !isBusy, selectedCaptureID.map({ downloadJob($0)?.phase.isActive != true }) == true,
              let archive = downloads.archive, archive.state == .downloaded else { return }
        let job = begin(.preparing, captureID: selectedCaptureID)
        jobTask = Task
        { [weak self] in
            guard let self else { return }
            defer { finish(job) }
            do { try await flushEdits(); try await prepare(archive: archive, job: job, onPrepared: onPrepared) }
            catch { await failed(error, job: job) }
        }
    }

    func pause()
    {
        guard phase != .deleting else { return }
        jobTask?.cancel()
        if phase != .idle { progressText = "Stopping…" }
        else if preview.isLoading { preview.cancel() }
        else if export.isLoading { export.cancel() }
    }

    private func begin(_ phase: EarthProjectJobPhase, captureID: UUID? = nil) -> UUID
    {
        let job = UUID()
        jobID = job
        self.phase = phase
        operationCaptureID = captureID
        jobError = nil
        progressText = phase.title
        return job
    }

    private func finish(_ job: UUID)
    {
        guard jobID == job else { return }
        phase = .idle
        jobTask = nil
    }

    private func prepare(archive: EarthSourceArchive, job: UUID, onPrepared: @MainActor () -> Void) async throws
    {
        phase = .preparing
        progressText = "Preparing downloaded models offline…"
        let result = try await captureService.prepareModels(archive: archive)
        { [weak self] progress in
            Task
            { @MainActor [weak self] in
                guard let self, jobID == job, phase == .preparing else { return }
                progressText = progress.phase == .inspecting ? "Reading source files: \(progress.processedPlacements.formatted()) / \(progress.totalPlacements.formatted())" : "Preparing models: \(progress.completedModels.formatted()) written"
            }
        }
        try Task.checkCancellation()
        guard jobID == job else { throw CancellationError() }
        let record = try await store.record(id: id)
        try Task.checkCancellation()
        guard record.currentCapture?.id.uuidString == archive.directoryURL.lastPathComponent,
              record.currentPreparation?.id.uuidString == result.directoryURL.lastPathComponent
        else { throw EarthProjectStoreError.sourceMismatch }
        adoptEditor(record)
        selectedCaptureID = record.selectedCaptureID
        prepared = result
        if result.state == .ready, let selectedCaptureID
        { downloadQueue.forgetFinishedJob(.init(projectID: id, variantID: selectedCaptureID)) }
        savedStatus = result.state == .ready ? "Ready" : "Preparation incomplete"
        progressText = "Ready"
        onPrepared()
    }

    private func apply(archive: EarthSourceArchive) async throws
    {
        let record = try await store.record(id: id)
        guard record.currentCapture?.id.uuidString == archive.directoryURL.lastPathComponent,
              record.currentCapture?.request == archive.request else { throw EarthProjectStoreError.sourceMismatch }
        adoptEditor(record)
        selectedCaptureID = record.selectedCaptureID
        downloads.restore(archive)
        savedStatus = EarthProjectCaptureStatus(archive: archive, errorMessage: archive.interruptionReason).title
        updateCaptureStatus()
    }

    private func apply(opened: EarthOpenedProject, restoresEditor: Bool, refreshesExportHistory: Bool = true)
    {
        updateCardMetadata(opened.record)
        adoptLocations(opened.record.locations)
        selectedCaptureID = opened.record.selectedCaptureID
        downloads.restore(opened.archive)
        prepared = opened.prepared
        savedStatus = opened.status
        updateCaptureStatus()
        if refreshesExportHistory { export.reloadHistory() }
        if restoresEditor { adoptEditor(opened.record) }
    }

    private func adoptEditor(_ record: EarthProjectRecord)
    {
        if let adjustment = areaAdjustment,
           record.locations.first(where: { $0.id == adjustment.locationID }).map({ adjustment.matches($0) }) != true
        { mapEdit.cancel(); areaAdjustment = nil }
        updateCardMetadata(record)
        title = record.title
        searchAddress = record.searchAddress
        searchResult = record.searchResult
        adoptLocations(record.locations)
        editingLocationID = record.editingLocationID
        selectedCaptureID = record.selectedCaptureID
        refreshMapSelection()
    }

    private func updateCardMetadata(_ record: EarthProjectRecord)
    {
        guard record.modifiedAt >= modifiedAt else { return }
        modifiedAt = record.modifiedAt
        savedQuery = record.searchAddress
    }

    private func adoptLocations(_ values: [EarthLocationRecord])
    {
        workspace.reconcile(previous: locations, current: values)
        locations = values
    }

    private func updateCaptureStatus()
    {
        if let selectedCaptureID, let archive = downloads.archive
        {
            captureStatusRevisions[selectedCaptureID, default: 0] &+= 1
            let historyAllowsDetailChange = selectedCapture?.previousCaptures.isEmpty == true || captureStatuses[selectedCaptureID]?.canChangeDetail == true
            let canChangeDetail = historyAllowsDetailChange && selectedCapture?.preparation == nil && EarthProjectCaptureStatus.isUnstarted(archive)
            let historyAllowsAreaChange = selectedCapture?.previousCaptures.isEmpty == true || captureStatuses[selectedCaptureID]?.canChangeArea == true
            let canChangeArea = historyAllowsAreaChange && selectedCapture?.preparation == nil && archive.state != .downloaded
            captureStatuses[selectedCaptureID] = .init(archive: archive, errorMessage: archive.interruptionReason, canChangeDetail: canChangeDetail, canChangeArea: canChangeArea)
        }
    }

    private func failed(_ error: any Error, job: UUID) async
    {
        guard jobID == job else { return }
        do
        {
            // The cancelled operation must still be able to read its durable
            // result; identity verification contains cancellation checkpoints.
            let reload = Task { [store, id] in try await store.open(id: id) }
            let reopened = try await reload.value
            apply(opened: reopened, restoresEditor: false)
        }
        catch
        {
            jobError = error.localizedDescription
            jobFailureStatus = "Project reload failed"
            return
        }
        if error is CancellationError
        {
            progressText = downloads.archive?.state == .downloaded ? "Preparation cancelled · download retained" : "Download paused"
        }
        else
        {
            let prefix = downloads.archive?.state == .downloaded ? "Download retained. " : ""
            jobError = prefix + error.localizedDescription
            jobFailureStatus = phase == .preparing ? "Preparation failed" : "Download failed"
            progressText = jobFailureStatus
        }
    }

    private func flushEdits() async throws
    {
        if let saveTask { await saveTask.value }
        guard persistenceError == nil, !hasPendingEdits else { throw EarthAppFilesError.storage }
        try Task.checkCancellation()
    }

    private func refreshMapSelection()
    {
        confirmation = nil
        mapInputError = nil
        guard let location = selectedEditor else { return }
        do { confirmation = try EarthConfirmedSelection(location: location) }
        catch { mapInputError = error.localizedDescription }
    }

    private func savePendingEdits()
    {
        guard saveTask == nil, hasPendingEdits else { return }
        isSaving = true
        saveTask = Task
        { [weak self, store, id] in
            guard let self else { return }
            defer { saveTask = nil; isSaving = false }
            while hasPendingEdits
            {
                let searchValue = pendingSearch
                let titleValue = pendingTitle
                pendingSearch = nil
                pendingTitle = nil
                do
                {
                    let saved = try await store.updateEditor(id: id, title: titleValue, searchAddress: searchValue)
                    updateCardMetadata(saved)
                    persistenceError = nil
                }
                catch
                {
                    let hasNewEdits = hasPendingEdits
                    if pendingSearch == nil { pendingSearch = searchValue }
                    if pendingTitle == nil { pendingTitle = titleValue }
                    persistenceError = error.localizedDescription
                    if !hasNewEdits { return }
                }
            }
        }
    }
}

enum EarthProjectJobPhase: Equatable
{
    case idle, resolving, addingVariant, downloading, preparing, refreshing, selectingCapture, editingLocation, editingVariant, deleting
    var title: String
    {
        switch self
        {
            case .idle: ""
            case .resolving: "Finding address…"
            case .addingVariant: "Adding variant…"
            case .downloading: "Downloading"
            case .preparing: "Preparing"
            case .refreshing: "Refreshing project…"
            case .selectingCapture: "Opening capture…"
            case .editingLocation: "Updating location…"
            case .editingVariant: "Updating variant…"
            case .deleting: "Moving to Trash…"
        }
    }
}
