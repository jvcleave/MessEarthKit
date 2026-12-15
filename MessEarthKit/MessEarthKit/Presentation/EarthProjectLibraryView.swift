import AppKit
import Foundation
import MessEarthKit
import Observation
import SwiftUI

enum EarthDeletionTarget: Sendable
{
    case project(id: UUID, title: String)
    case location(projectID: UUID, locationID: UUID, title: String)
    case variant(projectID: UUID, captureID: UUID, title: String)

    var confirmationTitle: String
    {
        switch self
        {
            case .project: "Delete Project?"
            case .location: "Delete Location?"
            case .variant: "Delete Variant?"
        }
    }

    var message: String
    {
        switch self
        {
            case let .project(_, title): "“\(title)” and all of its locations, variants, downloaded tiles, prepared models and exports will be moved to Trash."
            case let .location(_, _, title): "“\(title)” and all of its variants, downloaded tiles and prepared models will be moved to Trash. Other locations will be kept."
            case let .variant(_, _, title): "The downloaded tiles and prepared models for “\(title)” will be moved to Trash. Other variants and the current capture settings will be kept."
        }
    }
}

@MainActor
@Observable
final class EarthProjectLibraryViewModel
{
    let sharing: EarthShareCoordinator
    let thumbnails = EarthProjectThumbnailService()
    let navigation = EarthProjectNavigation()
    let exportViewer: EarthExportViewerViewModel
    let exportQueue: EarthExportQueue
    var path: [EarthAppRoute]
    {
        get { navigation.path }
        set
        {
            if case let .project(id) = navigation.path.last, newValue != navigation.path,
               let owner = owners[id], owner.hasAreaDraft
            {
                owner.leaveArea { [weak self] in
                    guard let self, navigation.path.last == .project(id) else { return }
                    navigation.path = newValue
                }
            }
            else { navigation.path = newValue }
        }
    }
    let settings: EarthSettingsViewModel
    private(set) var projects: [EarthProjectViewModel] = []
    private(set) var failures: [EarthProjectLoadFailure] = []
    private(set) var isLoading = false
    private(set) var isCreating = false
    private(set) var errorMessage: String?
    private(set) var deletionTarget: EarthDeletionTarget?
    private(set) var isDeleting = false
    private(set) var isMovingStorage = false
    private(set) var isChoosingCollectionFolder = false
    private let downloadQueue = EarthDownloadQueue()
    private let preparationGate = EarthPreparationGate()
    @ObservationIgnored private let files: EarthAppFiles
    @ObservationIgnored private let store: EarthProjectStore
    @ObservationIgnored private var owners: [UUID: EarthProjectViewModel] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var createTask: Task<Void, Never>?
    @ObservationIgnored private var deletionTask: Task<Void, Never>?

    init(files: EarthAppFiles, usageStore: EarthRequestUsageStore)
    {
        self.files = files
        sharing = EarthShareCoordinator(files: files)
        exportViewer = EarthExportViewerViewModel(service: EarthExportViewerService(files: files))
        exportQueue = EarthExportQueue(files: files)
        store = EarthProjectStore(files: files)
        settings = EarthSettingsViewModel(files: files, usageStore: usageStore)
        reload()
    }

    private(set) var recent: [EarthRecentOperation] = []

    func clearRecent() { recent.removeAll() }

    private func remember(_ item: EarthRecentOperation)
    {
        recent.removeAll { $0.id == item.id }
        recent.insert(item, at: 0)
        if recent.count > 10 { recent.removeLast() }
    }

    private func retain(_ owner: EarthProjectViewModel)
    {
        owners[owner.id] = owner
        owner.onPreparation = { [weak self, id = owner.id] variant in
            self?.remember(.init(id: variant.capture.id, projectID: id, variantID: variant.id, isExport: false))
        }
        owner.export.onPublication = { [weak self, id = owner.id] record in
            self?.remember(.init(id: record.id, projectID: id, variantID: record.variantID, isExport: true))
        }
    }

    func showSource(projectID: UUID, variant: EarthProjectCaptureVariant, preview: Bool = false)
    {
        guard !isDeleting, !isMovingStorage else { return }
        let reveal: @MainActor () -> Void = { [weak self] in
            guard let self, let project = owners[projectID], project.canChangeWorkspaceSelection,
                  project.captures.contains(where: { $0.id == variant.id && $0.capture.id == variant.capture.id }) else { return }
            project.workspace.select(.variant(locationID: variant.locationID, variantID: variant.id), in: project.locations)
            project.workspace.revealInspector()
            path = [.project(projectID)]
            if preview { showPreview(projectID, captureID: variant.id) }
        }
        if case let .project(id) = path.last, let active = owners[id] { active.leaveArea(then: reveal) }
        else { reveal() }
    }

    func project(id: UUID) -> EarthProjectViewModel? { owners[id] }

    var canStartWork: Bool { !isDeleting && !isMovingStorage && !exportQueue.isRunning && !exportQueue.isCollecting && !isChoosingCollectionFolder }

    var canRunExportQueue: Bool
    {
        canStartWork && !isLoading && !isCreating
            && owners.values.allSatisfy { !$0.isBusy && !$0.export.isLoadingHistory }
    }

    var canMoveStorage: Bool
    {
        canRequestDeletion && !sharing.isBusy && settings.canMoveStorage && !exportViewer.isLoading && !exportQueue.isBusy
            && !downloadQueue.hasActiveWork
            && owners.values.allSatisfy(\.canMoveStorage)
    }

    func beginStorageMove() throws
    {
        guard canMoveStorage else { throw EarthStorageMoveError.busy }
        isMovingStorage = true
        exportViewer.close()
        for owner in owners.values { owner.preview.setVisible(false) }
    }

    func endStorageMove() { isMovingStorage = false }

    var canRequestDeletion: Bool { canStartWork && !isCreating && !isLoading }

    func canDeleteProject(_ id: UUID) -> Bool
    { canRequestDeletion && !(exportViewer.isLoading && exportViewer.request?.projectID == id) && owners[id]?.isBusy != true && owners[id]?.hasActiveDownloads != true && owners[id]?.isSaving != true }

    func canDeleteLocation(_ projectID: UUID, locationID: UUID) -> Bool
    { canRequestDeletion && owners[projectID]?.canDeleteLocation(locationID) == true }

    func canDeleteCapture(_ projectID: UUID, captureID: UUID) -> Bool
    { canRequestDeletion && owners[projectID]?.canDeleteCapture(captureID) == true }

    func canEditMap(_ id: UUID) -> Bool
    {
        guard canStartWork, let owner = owners[id], owner.phase == .idle, !owner.preview.isLoading, !owner.export.isBusy else { return false }
        return owner.canEditCurrentLocation
    }

    func canViewPreview(_ id: UUID, captureID: UUID) -> Bool
    {
        guard canStartWork, let owner = owners[id], owner.downloadJob(captureID)?.phase.isActive != true else { return false }
        return !owner.isBusy || (owner.selectedCaptureID == captureID && (owner.phase == .preparing || owner.preview.isLoading))
    }

    func navigationChanged()
    {
        for (id, owner) in owners { owner.preview.setVisible(path.last == .preview(id)) }
    }

    func reload()
    {
        guard canStartWork, loadTask == nil, !isCreating else { return }
        isLoading = true
        loadTask = Task
        { [weak self, store] in
            guard let self else { return }
            defer { loadTask = nil; isLoading = false }
            do
            {
                let library = try await store.library()
                await settings.waitForSettings()
                var values: [EarthProjectViewModel] = []
                for opened in library.projects
                {
                    let owner = owners[opened.record.id] ?? EarthProjectViewModel(opened: opened, store: store, appFiles: files, settings: settings, downloadQueue: downloadQueue, preparationGate: preparationGate)
                    retain(owner)
                    values.append(owner)
                }
                projects = values
                failures = library.failures
                errorMessage = nil
            }
            catch { errorMessage = error.localizedDescription }
        }
    }

    var canOpenLibraryTools: Bool
    {
        navigation.supportsLibraryTools && !isMovingStorage && !isDeleting && !isCreating && deletionTarget == nil
    }

    var canCreateProject: Bool { canOpenLibraryTools && canStartWork && !isLoading }

    func newProject()
    {
        guard canCreateProject else { return }
        if case let .project(id) = path.last, let active = owners[id], active.hasAreaDraft
        {
            let revision = navigation.revision
            active.leaveArea { [weak self] in
                guard let self, navigation.revision == revision else { return }
                newProject()
            }
            return
        }
        let revision = navigation.revision
        isCreating = true
        createTask = Task
        { [weak self, store] in
            guard let self else { return }
            defer { createTask = nil; isCreating = false }
            do
            {
                let record = try await store.create()
                let owner = EarthProjectViewModel(opened: .init(record: record, archive: nil, prepared: nil), store: store, appFiles: files, settings: settings, downloadQueue: downloadQueue, preparationGate: preparationGate)
                retain(owner)
                projects.insert(owner, at: 0)
                errorMessage = nil
                if navigation.revision == revision { path = [.project(owner.id)] }
            }
            catch { errorMessage = error.localizedDescription }
        }
    }

    func openProject(_ id: UUID)
    {
        guard !isDeleting, owners[id] != nil else { return }
        path.append(.project(id))
    }

    func showSettings() { if canOpenLibraryTools { path.append(.settings) } }

    func showExportQueue() { if canOpenLibraryTools { path.append(.exportQueue) } }

    func isExportQueued(_ projectID: UUID, variantID: UUID, submittedName: String) -> Bool
    {
        guard let owner = owners[projectID], let variant = owner.captures.first(where: { $0.id == variantID }),
              let location = owner.locations.first(where: { $0.id == variant.locationID }),
              let profile = try? variant.preparation?.profile ?? EarthPreparationProfile(name: "Project preview")
        else { return false }
        let request = EarthQueuedExportRequest(
            projectID: projectID,
            projectTitle: owner.displayTitle,
            locationID: location.id,
            locationName: location.name,
            locationTitle: location.title,
            variantID: variantID,
            detail: variant.detail,
            source: variant.capture,
            preparationProfile: profile,
            options: owner.export.options(for: variantID),
            format: owner.export.format(for: variantID),
            optimization: owner.export.optimization(for: variantID),
            submittedName: submittedName
        )
        return exportQueue.containsPending(request)
    }

    func addExportToQueue(_ projectID: UUID, variantID: UUID, submittedName: String)
    {
        guard canStartWork else { return }
        owners[projectID]?.addExportToQueue(variantID, queue: exportQueue, submittedName: submittedName)
    }

    func queueSource(_ request: EarthQueuedExportRequest) -> EarthProjectCaptureVariant?
    {
        owners[request.projectID]?.locations.first { $0.id == request.locationID }?.variants.first
        { $0.id == request.variantID && $0.capture == request.source }
    }

    func queueSourceTitle(_ request: EarthQueuedExportRequest) -> String?
    {
        guard let owner = owners[request.projectID], let location = owner.locations.first(where: { $0.id == request.locationID }),
              let variant = queueSource(request) else { return nil }
        return [owner.displayTitle, location.displayTitle, location.variantLabel(variant)].joined(separator: " · ")
    }

    func showQueueSource(_ request: EarthQueuedExportRequest)
    {
        guard let variant = queueSource(request) else { return }
        showSource(projectID: request.projectID, variant: variant)
    }

    func startExportQueue()
    {
        guard canRunExportQueue else { return }
        exportQueue.start
        { [weak self] entry, progress in
            guard let self, !isDeleting, !isMovingStorage,
                  let owner = owners[entry.request.projectID] else { throw EarthAppFilesError.missingFile }
            return try await owner.exportQueued(entry, cancel: { [weak self] in self?.exportQueue.cancel() }, progress: progress)
        }
    }

    func chooseExportCollectionFolder()
    {
        guard canRunExportQueue, exportQueue.canCollect else { return }
        isChoosingCollectionFolder = true
        Task
        { [self] in
            defer { isChoosingCollectionFolder = false }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            panel.prompt = "Collect"
            guard await panel.begin() == .OK, let destination = panel.url else { return }
            exportQueue.collect(to: destination)
        }
    }

    func requestProjectDeletion(_ id: UUID)
    {
        guard canDeleteProject(id),
              owners[id] != nil || failures.contains(where: { $0.id == id }) else { return }
        deletionTarget = .project(id: id, title: owners[id]?.displayTitle ?? "Project \(id.uuidString.prefix(8))")
    }

    func requestCaptureDeletion(_ projectID: UUID, captureID: UUID)
    {
        guard canDeleteCapture(projectID, captureID: captureID), let owner = owners[projectID],
              let variant = owner.captures.first(where: { $0.id == captureID }),
              let parent = owner.locations.first(where: { $0.id == variant.locationID }) else { return }
        deletionTarget = .variant(projectID: projectID, captureID: captureID, title: parent.displayTitle + " · " + parent.variantLabel(variant))
    }

    func requestLocationDeletion(_ projectID: UUID, locationID: UUID)
    {
        guard canDeleteLocation(projectID, locationID: locationID), let owner = owners[projectID],
              let location = owner.locations.first(where: { $0.id == locationID }) else { return }
        deletionTarget = .location(projectID: projectID, locationID: locationID, title: location.displayTitle)
    }

    func cancelDeletion() { deletionTarget = nil }

    func confirmDeletion(_ target: EarthDeletionTarget)
    {
        deletionTarget = nil
        guard canRequestDeletion else { return }
        isDeleting = true
        deletionTask = Task
        { [weak self, store] in
            guard let self else { return }
            defer { isDeleting = false; deletionTask = nil }
            do
            {
                switch target
                {
                    case let .project(id, _):
                        if let owner = owners[id] { try await owner.deleteProject() }
                        else { try await store.deleteProject(id: id) }
                        owners[id] = nil
                        recent.removeAll { $0.projectID == id }
                        settings.setWorkspace(nil, projectID: id)
                        projects.removeAll { $0.id == id }
                        failures.removeAll { $0.id == id }
                        path.removeAll
                        { route in
                            switch route
                            {
                                case let .project(projectID), let .preview(projectID): projectID == id
                                case .settings, .exportQueue: false
                            }
                        }
                        errorMessage = nil
                    case let .variant(projectID, captureID, _):
                        guard let owner = owners[projectID] else { throw EarthAppFilesError.missingFile }
                        try await owner.deleteCapture(captureID)
                    case let .location(projectID, locationID, _):
                        guard let owner = owners[projectID] else { throw EarthAppFilesError.missingFile }
                        try await owner.deleteLocation(locationID)
                }
            }
            catch
            {
                if case .project = target { errorMessage = "Could not delete the project. " + error.localizedDescription }
            }
        }
    }

    func updateMap(_ id: UUID)
    {
        guard canStartWork, let owner = owners[id] else { return }
        owner.updateMap()
    }

    func download(_ id: UUID, captureID: UUID)
    {
        guard canStartWork, let owner = owners[id], !owner.hasAreaDraft else { return }
        owner.enqueueDownload(captureID)
    }

    func showPreview(_ id: UUID, captureID: UUID)
    {
        guard canViewPreview(id, captureID: captureID), let owner = owners[id] else { return }
        if owner.selectedCaptureID == captureID, owner.downloads.archive?.state == .downloaded
        {
            path.append(.preview(id))
            // An active preparation owns the next result. Re-enter its screen
            // without starting another load from the retained catalog.
            if owner.phase == .idle { prepareOrRenderIfVisible(id) }
            return
        }
        let ticket = navigation.ticket(route: .project(id))
        let revision = owner.workspace.revision
        owner.selectCapture(captureID)
        { [weak self, weak owner] in
            guard let self, let owner, owner.workspace.revision == revision,
                  owner.selectedCaptureID == captureID, owner.downloads.archive?.state == .downloaded,
                  navigation.advance(ticket, to: .preview(id)) else { return }
            prepareOrRenderIfVisible(id)
        }
    }

    func refreshProject(_ id: UUID)
    {
        guard canStartWork, let owner = owners[id] else { return }
        owner.refresh { [weak self] in self?.prepareOrRenderIfVisible(id) }
    }

    private func prepareOrRenderIfVisible(_ id: UUID)
    {
        guard path.last == .preview(id), let owner = owners[id], owner.downloads.archive?.state == .downloaded else { return }
        if let prepared = owner.prepared, prepared.state == .ready, prepared.coversEntireSource
        { renderIfVisible(id) }
        else if !owner.isBusy { owner.preparePreview { [weak self] in self?.renderIfVisible(id) } }
    }

    private func renderIfVisible(_ id: UUID)
    {
        guard path.last == .preview(id), let owner = owners[id], let prepared = owner.prepared else { return }
        owner.preview.setVisible(true)
        owner.preview.show(prepared)
    }
}

struct EarthProjectLibraryView: View
{
    @Bindable var viewModel: EarthProjectLibraryViewModel
    @State private var query = ""
    @State private var sort: ProjectSort = .modified
    @FocusState private var filtering: Bool
    @FocusState private var focusedProject: UUID?

    private enum ProjectSort: String, CaseIterable
    {
        case modified = "Last Modified"
        case name = "Name"
    }

    private var matches: [EarthProjectViewModel]
    {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return viewModel.projects.filter
        { project in
            term.isEmpty || project.displayTitle.localizedStandardContains(term)
                || project.savedQuery.localizedStandardContains(term)
                || project.locations.contains { $0.displayTitle.localizedStandardContains(term) }
        }.sorted
        { lhs, rhs in
            if sort == .modified, lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            let order = lhs.displayTitle.localizedStandardCompare(rhs.displayTitle)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    private func focusField() { filtering = true }

    var body: some View
    {
        NavigationStack(path: $viewModel.path)
        {
            projectsLibrary
                .searchable(text: $query, prompt: "Projects, locations, or searches")
                .searchFocused($filtering)
                .focusedSceneValue(\.earthFilter, viewModel.path.isEmpty ? EarthMenuAction(perform: focusField) : nil)
                .navigationTitle("Projects")
                .toolbar
                {
                    ToolbarItem
                    {
                        Menu("Sort Projects", systemImage: "arrow.up.arrow.down")
                        {
                            Picker("Sort by", selection: $sort)
                            {
                                ForEach(ProjectSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                        }
                    }
                    ToolbarItem(placement: .primaryAction) { Button("New Project", systemImage: "plus", action: viewModel.newProject).disabled(!viewModel.canCreateProject) }
                    ToolbarItem { EarthActivityButton(library: viewModel) }
                    ToolbarItem { Button("Settings", systemImage: "gearshape", action: viewModel.showSettings) }
                }
                .navigationDestination(for: EarthAppRoute.self)
                { route in
                    switch route
                    {
                        case let .project(id):
                            if let project = viewModel.project(id: id)
                            { EarthProjectDetailView(project: project, library: viewModel) }
                        case let .preview(id):
                            if let project = viewModel.project(id: id)
                            {
                                EarthProjectPreviewView(project: project, library: viewModel)
                                    .navigationTitle(project.displayTitle)
                                    .navigationSubtitle(project.selectedCapture?.title ?? "")
                            }
                        case .settings: EarthSettingsView(viewModel: viewModel.settings)
                        case .exportQueue: EarthExportQueueView(queue: viewModel.exportQueue, library: viewModel)
                    }
                }
        }
        .focusedSceneValue(\.earthLibrary, viewModel)
        .onChange(of: viewModel.path) { viewModel.navigationChanged() }
        .alert(
            viewModel.deletionTarget?.confirmationTitle ?? "Delete?",
            isPresented: Binding(get: { viewModel.deletionTarget != nil }, set: { if !$0 { viewModel.cancelDeletion() } }),
            presenting: viewModel.deletionTarget
        )
        { target in
            Button("Move to Trash", role: .destructive) { viewModel.confirmDeletion(target) }
            Button("Cancel", role: .cancel, action: viewModel.cancelDeletion)
        } message: { target in Text(target.message) }
        .frame(minWidth: 720, minHeight: 600)
    }

    private var projectsLibrary: some View
    {
        VStack(spacing: 0)
        {
            if viewModel.isLoading { ProgressView().padding() }
            if let error = viewModel.errorMessage
            {
                EarthErrorMessage(error).padding()
                Button("Retry", action: viewModel.reload)
            }
            if !viewModel.failures.isEmpty
            {
                VStack(alignment: .leading)
                {
                    ForEach(viewModel.failures)
                    { failure in
                        HStack
                        {
                            EarthErrorMessage("Project \(failure.id.uuidString.prefix(8)): \(failure.message)")
                            Spacer()
                            Button(role: .destructive) { viewModel.requestProjectDeletion(failure.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).help("Delete Project").accessibilityLabel("Delete Project")
                                .disabled(!viewModel.canRequestDeletion)
                        }
                    }
                    Button("Reload Projects", action: viewModel.reload)
                }.padding()
            }
            if viewModel.projects.isEmpty, !viewModel.isLoading, viewModel.errorMessage == nil, viewModel.failures.isEmpty
            {
                ContentUnavailableView
                {
                    Label("No Projects", systemImage: "folder")
                } actions: {
                    Button("New Project", action: viewModel.newProject).buttonStyle(.borderedProminent).disabled(!viewModel.canStartWork || viewModel.isCreating)
                }
            }
            else
            {
                let projects = matches
                if projects.isEmpty, !viewModel.projects.isEmpty
                {
                    ContentUnavailableView
                    {
                        Label("No Matches", systemImage: "magnifyingglass")
                    } actions: {
                        Button("Clear Filter") { query = "" }
                    }
                }
                else
                {
                    projectGrid(projects)
                }
            }
            Divider()
            HStack
            {
                if viewModel.projects.contains(where: { !$0.locations.isEmpty })
                {
                    Link("Apple Maps", destination: URL(string: "https://www.apple.com/legal/internet-services/maps/")!)
                        .font(.caption)
                }
                Spacer()
                Button(viewModel.exportQueue.buttonTitle, action: viewModel.showExportQueue)
            }.padding()
        }
    }

    private func projectGrid(_ projects: [EarthProjectViewModel]) -> some View
    {
        GeometryReader
        { proxy in
            let columns = max(1, Int((proxy.size.width - 16) / 296))
            ScrollViewReader
            { reader in
                ScrollView
                {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: columns), spacing: 24)
                    {
                        ForEach(projects)
                        { project in
                            EarthProjectCardView(project: project, library: viewModel, focus: $focusedProject)
                            { direction in
                                guard let index = projects.firstIndex(where: { $0.id == project.id }) else { return }
                                let offset: Int
                                switch direction
                                {
                                    case .left: offset = -1
                                    case .right: offset = 1
                                    case .up: offset = -columns
                                    case .down: offset = columns
                                    @unknown default: return
                                }
                                guard projects.indices.contains(index + offset) else { return }
                                let target = projects[index + offset].id
                                reader.scrollTo(target)
                                focusedProject = target
                            }
                            .id(project.id)
                        }
                    }.padding()
                }
                .defaultFocus($focusedProject, projects.first?.id)
                .onChange(of: columns)
                {
                    if let focusedProject { reader.scrollTo(focusedProject) }
                }
            }
        }
    }
}
