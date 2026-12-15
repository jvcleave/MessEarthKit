import SwiftUI

/// Retained deliveries stay accessible even after the source location is deleted.
struct EarthExportHistoryView: View
{
    let export: EarthProjectExportViewModel
    let variantID: UUID?
    let canStartWork: Bool
    @Environment(EarthExportViewerViewModel.self) private var viewer
    @Environment(\.openWindow) private var openWindow
    @State private var checked: Set<UUID> = []
    @State private var renameDraft: EarthExportRenameViewModel?
    @State private var deletingExport: EarthProjectExportRecord?

    var body: some View
    {
        let exports = variantID.map { export.exports(for: $0) } ?? export.history
        VStack(alignment: .leading, spacing: 10)
        {
            if export.isLoadingHistory { ProgressView("Loading exports…") }
            else if variantID == nil, exports.isEmpty, export.historyError == nil
            { Text("No exported files yet. Select a downloaded variant to export it.") }
            if let record = export.unrecordedExport, variantID == nil || record.variantID == variantID
            { Button("Show Unrecorded File in Finder") { export.reveal(record) } }
            if variantID == nil, exports.count > 1
            {
                let selected = exports.filter { checked.contains($0.id) }.map { EarthShareItem(projectID: export.projectID, record: $0.record) }
                HStack
                {
                    Text("\(selected.count) selected")
                    EarthShareControls(items: selected)
                }
                .disabled(!canStartWork || export.isLoadingHistory)
            }
            ForEach(exports)
            { item in
                VStack(alignment: .leading, spacing: 4)
                {
                    if variantID == nil
                    {
                        let title = item.record.locationName + " · " + item.record.detail.title
                        if exports.count > 1
                        {
                            Toggle(title, isOn: Binding(get: { checked.contains(item.id) }, set: { value in
                                if value { checked.insert(item.id) }
                                else { checked.remove(item.id) }
                            }))
                            .toggleStyle(.checkbox)
                            .disabled(!item.fileIsAvailable && !checked.contains(item.id))
                        }
                        else { Text(title) }
                        Text(item.record.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.deliverySummary).font(.caption.bold())
                    Text(item.contentsSummary).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if !item.fileIsAvailable { Text("File unavailable").font(.caption).foregroundStyle(.secondary) }
                    if let error = item.contentsError
                    { EarthErrorMessage(error).font(.caption) }
                    Text(item.record.fileName).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)])
                    {
                        Button("View")
                        {
                            viewer.open(.init(projectID: export.projectID, variantID: item.record.variantID, exportID: item.id), title: item.record.fileName)
                            openWindow(id: "export-viewer")
                        }.disabled(!item.fileIsAvailable || !canStartWork)
                        EarthShareControls(items: [EarthShareItem(projectID: export.projectID, record: item.record)])
                            .disabled(!item.fileIsAvailable || !canStartWork || export.isLoadingHistory)
                        Button("Rename…")
                        {
                            renameDraft = export.renameDraft(for: item.record)
                        }.disabled(!item.fileIsAvailable || !canStartWork || export.isLoadingHistory || viewerIsReading(item.record))
                        Button("Delete…", role: .destructive) { deletingExport = item.record }
                            .disabled(!canStartWork || export.isLoadingHistory || viewerIsReading(item.record))
                        if item.fileIsAvailable
                        { Button("Show in Finder") { export.reveal(item.record) } }
                    }
                    .controlSize(.small)
                    .lineLimit(1)
                }
            }
            if let error = export.managementError
            { EarthErrorMessage(error).font(.caption) }
            if let error = export.historyError
            {
                EarthErrorMessage("Export history: \(error)").font(.caption)
                Button("Reload Export History", action: export.reloadHistory)
                    .disabled(!canStartWork || export.isLoadingHistory)
            }
        }
        .sheet(item: $renameDraft)
        { draft in
            EarthExportRenameView(viewModel: draft, canRename: canStartWork && !viewerIsReading(draft.record))
            { if canStartWork && !viewerIsReading(draft.record) { export.rename(draft.record, to: draft.name) } }
        }
        .alert(
            "Delete Export?",
            isPresented: Binding(get: { deletingExport != nil }, set: { if !$0 { deletingExport = nil } }),
            presenting: deletingExport
        )
        { record in
            Button("Move to Trash", role: .destructive) { if canStartWork && !viewerIsReading(record) { export.delete(record) } }
            Button("Cancel", role: .cancel) {}
        } message: { record in
            Text("Move “\(record.fileName)” and its export folder to Trash and remove it from export history? The variant’s downloads and prepared models are kept. If the file is already missing, only its history entry and any remaining export folder are removed.")
        }
    }

    private func viewerIsReading(_ record: EarthProjectExportRecord) -> Bool
    { viewer.isLoading && viewer.request?.projectID == export.projectID && viewer.request?.exportID == record.id }
}
