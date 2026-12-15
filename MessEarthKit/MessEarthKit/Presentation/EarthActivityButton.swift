import SwiftUI

struct EarthRecentOperation: Identifiable
{
    let id: UUID
    let projectID: UUID
    let variantID: UUID
    let isExport: Bool
}

struct EarthActivityButton: View
{
    let library: EarthProjectLibraryViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var presented = false

    var body: some View
    {
        let active = library.projects.reduce(0) { $0 + $1.activeVariants.count }
        let attention = library.projects.contains { !$0.attentionVariants.isEmpty }
        Button("Activity", systemImage: active > 0 ? "waveform.path.ecg" : attention ? "exclamationmark.circle" : "clock")
        { presented.toggle() }
        .help("Activity across projects · \(active) active")
        .popover(isPresented: $presented)
        {
            Form
            {
                if active == 0, !attention { Text("No active jobs") }
                ForEach(library.projects)
                { project in
                    ForEach(project.activeVariants)
                    { variant in operation(project, variant: variant, active: true) }
                    ForEach(project.attentionVariants.filter { variant in !project.activeVariants.contains { $0.id == variant.id } })
                    { variant in operation(project, variant: variant, active: false) }
                }
                if !library.recent.isEmpty
                {
                    Section("Recently Completed")
                    {
                        ForEach(library.recent)
                        { item in
                            if let project = library.project(id: item.projectID)
                            { recent(item, project: project) }
                        }
                        Button("Clear Recent", action: library.clearRecent)
                    }
                }
                Button("View Export Queue")
                {
                    presented = false
                    library.showExportQueue()
                }
            }
            .formStyle(.grouped)
            .frame(width: 390, height: 420)
        }
    }

    @ViewBuilder
    private func operation(_ project: EarthProjectViewModel, variant: EarthProjectCaptureVariant, active: Bool) -> some View
    {
        if let location = project.locations.first(where: { $0.id == variant.locationID })
        {
            Section(project.displayTitle)
            {
                Text(location.displayTitle + " · " + location.variantLabel(variant))
                if active
                {
                    EarthProjectCaptureProgressView(captureID: variant.id, project: project)
                    if project.export.variantID == variant.id, project.export.isLoading
                    {
                        ProgressView(project.export.status).controlSize(.small)
                        Button(project.export.cancellationTitle, action: project.export.cancel)
                    }
                }
                else
                {
                    Text(project.captureStatus(variant.id))
                    if let error = project.captureError(variant.id) { EarthErrorMessage(error) }
                    if project.export.variantID == variant.id, let error = project.export.errorMessage
                    { EarthErrorMessage(error) }
                }
                Button("Show Source")
                {
                    presented = false
                    library.showSource(projectID: project.id, variant: variant)
                }.disabled(!project.canChangeWorkspaceSelection)
            }
        }
    }

    @ViewBuilder
    private func recent(_ item: EarthRecentOperation, project: EarthProjectViewModel) -> some View
    {
        if item.isExport
        {
            if let file = project.export.history.first(where: { $0.id == item.id && $0.fileIsAvailable })
            {
                Text(project.displayTitle + " · " + file.record.fileName)
                HStack
                {
                    Button("Open")
                    {
                        presented = false
                        library.exportViewer.open(.init(projectID: project.id, variantID: item.variantID, exportID: item.id), title: file.record.fileName)
                        openWindow(id: "export-viewer")
                    }.disabled(!library.canStartWork || project.isBusy)
                    Button("Show in Finder") { project.export.reveal(file.record) }
                }
            }
        }
        else if let variant = project.captures.first(where: { $0.id == item.variantID && $0.capture.id == item.id }),
                let location = project.locations.first(where: { $0.id == variant.locationID })
        {
            Text(project.displayTitle + " · " + location.displayTitle + " · " + location.variantLabel(variant))
            HStack
            {
                Button("Preview Model")
                {
                    presented = false
                    library.showSource(projectID: project.id, variant: variant, preview: true)
                }.disabled(!library.canViewPreview(project.id, captureID: variant.id))
                Button("Reveal Models") { project.revealCapture(variant.id, preparedModels: true) }
            }
        }
    }
}
