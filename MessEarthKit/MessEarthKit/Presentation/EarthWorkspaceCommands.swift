import MessEarthKit
import SwiftUI

struct EarthMenuAction
{
    let perform: @MainActor () -> Void
    @MainActor func callAsFunction() { perform() }
}

/// Each window supplies only the commands that its visible controls support.
extension FocusedValues
{
    @Entry var earthLibrary: EarthProjectLibraryViewModel?
    @Entry var earthFilter: EarthMenuAction?
    @Entry var earthSearch: EarthMenuAction?
    @Entry var earthInspector: Binding<Bool>?
    @Entry var earthFrameLocation: EarthMenuAction?
    @Entry var earthResetCamera: EarthMenuAction?
}

struct EarthWorkspaceCommands: Commands
{
    @FocusedValue(\.earthLibrary) private var library
    @FocusedValue(\.earthFilter) private var filter
    @FocusedValue(\.earthSearch) private var search
    @FocusedValue(\.earthInspector) private var inspector
    @FocusedValue(\.earthFrameLocation) private var frameLocation
    @FocusedValue(\.earthResetCamera) private var resetCamera

    private var project: EarthProjectViewModel?
    {
        guard let library, case let .project(id) = library.path.last else { return nil }
        return library.project(id: id)
    }

    private var previewID: UUID?
    {
        guard let library, let project, !project.hasAreaDraft,
              case let .variant(_, id) = project.workspace.selection,
              project.captureStatuses[id]?.archive?.state == .downloaded,
              library.canViewPreview(project.id, captureID: id) else { return nil }
        return id
    }

    var body: some Commands
    {
        CommandGroup(replacing: .newItem)
        {
            Button("New Project") { library?.newProject() }
                .keyboardShortcut("n")
                .disabled(library?.canCreateProject != true)
        }
        CommandGroup(replacing: .appSettings)
        {
            Button("Settings…") { library?.showSettings() }
                .keyboardShortcut(",")
                .disabled(library?.canOpenLibraryTools != true)
        }
        CommandGroup(after: .sidebar)
        {
            Button(inspector?.wrappedValue == true ? "Hide Inspector" : "Show Inspector")
            { inspector?.wrappedValue.toggle() }
                .disabled(inspector == nil)
            Button("Frame Location") { frameLocation?() }.disabled(project == nil || frameLocation == nil)
            Button("Reset Model View") { resetCamera?() }.disabled(resetCamera == nil)
        }
        CommandMenu("Project")
        {
            Button(project == nil ? "Filter Projects" : "Filter Locations") { filter?() }
                .keyboardShortcut("f")
                .disabled(filter == nil || library?.canOpenLibraryTools != true)
            Button("Search Places") { search?() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(project == nil || search == nil)
            Divider()
            Button("Add Location") { project?.addLocation() }
                .disabled(library?.canStartWork != true || project?.canAddLocation != true)
            Button("Add Variant…") { project?.beginVariant() }
                .disabled(library?.canStartWork != true || project?.canAddVariant != true)
            Button("Preview Model")
            {
                if let project, let previewID { library?.showPreview(project.id, captureID: previewID) }
            }
            .disabled(previewID == nil)
            Divider()
            Button("Queue Manager") { library?.showExportQueue() }
                .disabled(library?.canOpenLibraryTools != true)
        }
    }
}
