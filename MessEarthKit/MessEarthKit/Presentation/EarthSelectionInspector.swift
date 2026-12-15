import SwiftUI

struct EarthSelectionInspector: View
{
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel

    var body: some View
    {
        Form
        {
            if let editor = project.selectedEditor
            {
                Section(project.areaAdjustment != nil ? "Adjust Area" : project.locationDraft?.original == nil ? "New Location" : "Edit Area")
                {
                    EarthLocationEditorView(location: editor, project: project, library: library)
                }
            }
            else if project.workspace.selection == .exportedFiles
            {
                Section("Exported Files")
                {
                    EarthExportHistoryView(export: project.export, variantID: nil, canStartWork: library.canStartWork && !project.isBusy)
                }
            }
            else if let location = project.browsedLocation
            {
                if case let .variant(_, id) = project.workspace.selection,
                   let variant = location.variants.first(where: { $0.id == id })
                {
                    Section("Variant Actions")
                    {
                        Button("Show Location") { project.selectWorkspaceRow(.location(location.id)) }
                        Button("Add Variant to " + location.displayTitle) { project.beginVariant(at: location.id) }
                            .disabled(!library.canStartWork || !project.canAddVariant)
                        EarthProjectCaptureCard(variant: variant, title: location.variantLabel(variant), project: project, library: library)
                            .id(id)
                    }
                }
                else
                {
                    EarthProjectLocationView(location: location, project: project, library: library)
                        .id(location.id)
                }
            }
            else
            {
                Section(project.displayTitle)
                {
                    Text(project.locations.isEmpty ? "Find an address or move the map, then choose Add Location." : "Select a location or variant to see its details.")
                }
            }
            if !project.hasAPIKey, project.workspace.selection != .exportedFiles, !project.hasAreaDraft
            {
                Section("Downloads")
                {
                    Text("Add an API key in Settings to download.")
                    Button("Open Settings", action: library.showSettings)
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0)
        {
            if project.selectedEditor == nil, let location = project.browsedLocation
            {
                VStack(alignment: .leading, spacing: 2)
                {
                    Text(location.displayTitle).font(.headline)
                    if case let .variant(_, id) = project.workspace.selection,
                       let variant = location.variants.first(where: { $0.id == id })
                    { Text(location.variantLabel(variant)).foregroundStyle(.secondary) }
                }
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding().background(.bar)
            }
        }
    }
}
