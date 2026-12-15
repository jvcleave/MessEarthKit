import MessEarthKit
import SwiftUI

struct EarthLocationNavigator: View
{
    let project: EarthProjectViewModel

    let library: EarthProjectLibraryViewModel
    @FocusState private var filtering: Bool
    @State private var filter = ""
    @State private var renameDraft: EarthLocationRenameViewModel?
    @State private var requestedRow: EarthWorkspaceSelection?

    private var query: String { filter.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func children(of location: EarthLocationRecord) -> [EarthProjectCaptureVariant]
    {
        if query.isEmpty || location.displayTitle.localizedCaseInsensitiveContains(query) { return location.variants }
        return location.variants.filter { location.variantLabel($0).localizedCaseInsensitiveContains(query) }
    }

    private var matches: [EarthLocationRecord]
    {
        if query.isEmpty { return project.locations }
        return project.locations.filter { $0.displayTitle.localizedCaseInsensitiveContains(query) || !children(of: $0).isEmpty }
    }

    private var hiddenSelection: Bool
    {
        guard let row = project.workspace.selection, row != .exportedFiles else { return false }
        guard let location = matches.first(where: { $0.id == row.locationID }) else { return true }
        if case let .variant(parent, child) = row
        {
            return (query.isEmpty && !project.expandedLocationIDs.contains(parent)) || !children(of: location).contains { $0.id == child }
        }
        return false
    }


    var body: some View
    {
        VStack(spacing: 0)
        {
            TextField("Filter Locations", text: $filter)
                .textFieldStyle(.roundedBorder)
                .focused($filtering)
                .onChange(of: project.workspace.filterRequest, initial: true)
                {
                    if project.workspace.filterRequest != 0
                    {
                        filtering = true
                        project.workspace.filterRequest = 0
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            if hiddenSelection
            {
                HStack
                {
                    Text("Selection hidden").font(.caption)
                    Button("Reveal")
                    {
                        filter = ""
                        if let id = project.workspace.selection?.locationID { project.setLocationExpanded(true, locationID: id) }
                    }
                }
            }
            rows
                .sheet(item: $renameDraft) { EarthLocationRenameView(viewModel: $0) }
        }
    }

    private var rows: some View
    {
        List(selection: $requestedRow)
        {
            Label("Exported Files", systemImage: "folder")
                .badge(project.export.history.count)
                .tag(EarthWorkspaceSelection.exportedFiles)
            Section("Locations")
            {
                if project.locations.isEmpty
                {
                    Text("Search or center the map, then choose Add Location.").foregroundStyle(.secondary)
                }
                else if matches.isEmpty
                {
                    Text("No matches").foregroundStyle(.secondary)
                    Button("Clear Filter") { filter = "" }
                }
                ForEach(matches)
                { location in
                    DisclosureGroup(isExpanded: Binding(
                        get: { !query.isEmpty || project.expandedLocationIDs.contains(location.id) },
                        set: { if query.isEmpty { project.setLocationExpanded($0, locationID: location.id) } }
                    ))
                    {
                        ForEach(children(of: location))
                        { variant in
                            VStack(alignment: .leading)
                            {
                                Text(location.variantLabel(variant))
                                Text(project.captureStatus(variant.id)).font(.caption).foregroundStyle(.secondary)
                            }
                            .contextMenu
                            {
                                if !project.hasAreaDraft, library.canStartWork
                                {
                                    Button("Show Details")
                                    {
                                        project.selectWorkspaceRow(.variant(locationID: location.id, variantID: variant.id))
                                        project.workspace.revealInspector()
                                    }
                                    Button("Preview Model") { library.showSource(projectID: project.id, variant: variant, preview: true) }
                                        .disabled(project.captureStatuses[variant.id]?.archive?.state != .downloaded || !library.canViewPreview(project.id, captureID: variant.id))
                                    Button("Add Variant to " + location.displayTitle) { project.beginVariant(at: location.id) }
                                        .disabled(!library.canStartWork || !project.canBeginVariant(location))
                                    if variant.preparation != nil
                                    { Button("Reveal Models") { project.revealCapture(variant.id, preparedModels: true) } }
                                    Button("Delete Variant…", role: .destructive) { library.requestCaptureDeletion(project.id, captureID: variant.id) }
                                        .disabled(!library.canDeleteCapture(project.id, captureID: variant.id))
                                }
                            }
                            .tag(EarthWorkspaceSelection.variant(locationID: location.id, variantID: variant.id))
                        }
                    }
                    label: {
                        HStack
                        {
                            VStack(alignment: .leading, spacing: 2)
                            {
                                Text(location.displayTitle).help(location.displayTitle).lineLimit(2)
                                Text("\(location.area.widthMeters) × \(location.area.heightMeters) m · \(location.variants.count) \(location.variants.count == 1 ? "variant" : "variants")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if project.locationHasActiveDownloads(location.id) { ProgressView().controlSize(.small) }
                            Button { project.beginVariant(at: location.id) } label: { Image(systemName: "plus") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Add Variant to " + location.displayTitle)
                                .disabled(!library.canStartWork || !project.canBeginVariant(location))
                        }
                        .contextMenu
                        {
                            if !project.hasAreaDraft, library.canStartWork, !project.isBusy
                            {
                                Button("Frame Location") { project.frameLocation(location.id) }
                                Button("Rename…") { project.prepareLocationRename(location.id) { renameDraft = $0 } }
                                    .disabled(!project.canRenameLocation(location.id))
                                Button("Duplicate") { project.startArea(location, copying: true) }
                                if !location.isFrozen
                                { Button("Edit Area") { project.startArea(location, copying: false) } }
                                else if project.canAdjustArea(location.id)
                                { Button("Adjust Area") { project.adjustLocationArea(location.id) } }
                                Button("Add Variant…") { project.beginVariant(at: location.id) }
                                    .disabled(!project.canBeginVariant(location))
                                Button("Delete Location…", role: .destructive) { library.requestLocationDeletion(project.id, locationID: location.id) }
                                    .disabled(!library.canDeleteLocation(project.id, locationID: location.id))
                            }
                        }
                    }
                    .tag(EarthWorkspaceSelection.location(location.id))
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: project.workspace.selection, initial: true) { requestedRow = project.workspace.selection }
        .onChange(of: requestedRow)
        {
            guard let row = requestedRow, row != project.workspace.selection else { return }
            project.selectWorkspaceRow(row)
            // The user can refuse a switch or choose to finish saving first.
            requestedRow = project.workspace.selection
        }
        .onChange(of: hiddenSelection) { if !hiddenSelection { requestedRow = project.workspace.selection } }
        .disabled(!project.canChangeWorkspaceSelection)
    }
}
