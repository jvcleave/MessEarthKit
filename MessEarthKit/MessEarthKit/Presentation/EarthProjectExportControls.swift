import SwiftUI

struct EarthProjectExportControls: View
{
    @State private var errorDraft: String?
    let stem: String
    let cityStem: String
    let startCityExport: (String) -> Void
    let export: EarthProjectExportViewModel
    let variantID: UUID
    let isDownloaded: Bool
    let canStartWork: Bool
    let startExport: () -> Void
    let canQueue: Bool
    let isQueued: Bool
    let addToQueue: () -> Void
    var body: some View
    {
        let format = export.format(for: variantID)
        VStack(alignment: .leading, spacing: 8)
        {
            Divider()
            Picker("Format", selection: Binding(get: { export.format(for: variantID) }, set: { export.setFormat($0, variantID: variantID) }))
            {
                ForEach(EarthExportFormat.allCases) { format in Text(format.rawValue).tag(format) }
            }.disabled(!canStartWork)
            if export.format(for: variantID).isOptimized
            {
                EarthExportOptimizationControls(errorDraft: $errorDraft, settings: export.optimization(for: variantID), showsTextureOptions: export.format(for: variantID) == .optimizedUSDZ, setSettings: { export.setOptimization($0, variantID: variantID) })
                    .disabled(!canStartWork)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6)
            {
                ForEach(EarthProjectExportField.allCases.filter { $0 != .vertexColors || format.supportsVertexColors })
                { field in
                    Toggle(field.rawValue, isOn: Binding(
                        get: { export.options(for: variantID)[keyPath: field.keyPath] },
                        set: { export.setOption(field, included: $0, variantID: variantID) }
                    )).toggleStyle(.checkbox).disabled(!canStartWork)
                }
            }
            if !format.supportsVertexColors
            {
                Text("USDZ omits vertex colors on this Mac. Choose GLB to keep them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let filename = stem + "." + format.fileExtension
            let validName = (try? EarthExportFilename.validated(filename, format: format)) != nil
            let valid = validName && (!format.isOptimized || EarthExportOptimizationControls.validation(errorDraft) == nil)
            InspectorFilenameField(
                title: "Filename",
                stem: Binding(get: { stem }, set: { if $0 != stem { export.setManualName($0, for: variantID) } }),
                fileExtension: format.fileExtension,
                validation: validName ? nil : EarthExportFilename.nameGuidance,
                canReset: export.manualName(for: variantID) != nil,
                reset: { export.setManualName(nil, for: variantID) }
            )
            .disabled(!canStartWork)
            HStack
            {
                Button("Export \(export.format(for: variantID).rawValue)", action: startExport)
                    .disabled(!valid || !isDownloaded || !canStartWork || export.isLoadingHistory || export.historyError != nil)
                Button(isQueued ? "Already queued" : "Add to Queue", action: addToQueue)
                    .disabled(!valid || !isDownloaded || !canStartWork || !canQueue || isQueued || export.isLoadingHistory || export.historyError != nil)
                if export.isLoadingHistory || export.isManagingHistory { ProgressView().controlSize(.small) }
            }
            cityPackage
            if export.variantID == variantID
            {
                if export.isLoading
                {
                    HStack
                    {
                        ProgressView().controlSize(.small)
                        Text(export.status).font(.caption)
                        Button(export.cancellationTitle, action: export.cancel)
                    }
                }
                else if !export.status.isEmpty { Text(export.status).font(.caption) }
                if let error = export.errorMessage
                { EarthErrorMessage(error).font(.caption) }
            }
            EarthExportHistoryView(export: export, variantID: variantID, canStartWork: canStartWork)
        }
    }

    private var cityPackage: some View
    {
        DisclosureGroup("City Package")
        {
            VStack(alignment: .leading, spacing: 9)
            {
                Text("Exports the full capture at native detail and three simplified levels. Requires opaque, unlit materials.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                let valid = (try? EarthExportFilename.cityPackageName(cityStem)) != nil
                InspectorFilenameField(
                    title: "Package name",
                    stem: Binding(get: { cityStem }, set: { if $0 != cityStem { export.setCityName($0, for: variantID) } }),
                    fileExtension: "messearth",
                    validation: valid ? nil : EarthExportFilename.nameGuidance,
                    canReset: export.cityName(for: variantID) != nil,
                    reset: { export.setCityName(nil, for: variantID) }
                )
                Text("Saved outside project history.").font(.caption).foregroundStyle(.secondary)
                Button { startCityExport(cityStem) } label: {
                    Text("Export City Package…").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!valid || !isDownloaded)
                if let name = export.lastCityExport[variantID]
                {
                    Divider()
                    Label
                    {
                        Text("Last export: \(name)").foregroundStyle(.secondary).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "checkmark.circle").foregroundStyle(.green)
                    }
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 4)
            .disabled(!canStartWork)
        }
    }
}
