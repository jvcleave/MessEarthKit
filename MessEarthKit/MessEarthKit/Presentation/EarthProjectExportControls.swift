import SwiftUI

struct EarthProjectExportControls: View
{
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
                EarthExportOptimizationControls(settings: export.optimization(for: variantID), showsTextureOptions: export.format(for: variantID) == .optimizedUSDZ, setSettings: { export.setOptimization($0, variantID: variantID) })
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
            let valid = (try? EarthExportFilename.validated(filename, format: format)) != nil
            HStack
            {
                TextField("Filename", text: Binding(get: { stem }, set: { export.setManualName($0, for: variantID) }))
                Text("." + format.fileExtension).foregroundStyle(.secondary)
                Button("Auto") { export.setManualName(nil, for: variantID) }
                    .disabled(export.manualName(for: variantID) == nil)
            }.disabled(!canStartWork)
            if valid { Text(filename).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            else { EarthErrorMessage("Enter a name without the extension. Use letters, numbers, spaces, periods, hyphens or underscores and keep the filename within 245 bytes.") }
            HStack
            {
                Button("Export \(export.format(for: variantID).rawValue)", action: startExport)
                    .disabled(!valid || !isDownloaded || !canStartWork || export.isLoadingHistory || export.historyError != nil)
                Button(isQueued ? "Already queued" : "Add to Queue", action: addToQueue)
                    .disabled(!valid || !isDownloaded || !canStartWork || !canQueue || isQueued || export.isLoadingHistory || export.historyError != nil)
                if export.isLoadingHistory || export.isManagingHistory { ProgressView().controlSize(.small) }
            }
            DisclosureGroup("City Package (.messearth)")
            {
                VStack(alignment: .leading, spacing: 6)
                {
                    Text("Export the whole capture with native detail and three simplified levels. Requires opaque, unlit materials. This experimental folder is saved outside project history.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack
                    {
                        TextField("Package name", text: Binding(get: { cityStem }, set: { export.setCityName($0, for: variantID) }))
                        Text(".messearth").foregroundStyle(.secondary)
                        Button("Auto") { export.setCityName(nil, for: variantID) }
                            .disabled(export.cityName(for: variantID) == nil)
                    }
                    let validName = (try? EarthExportFilename.cityPackageName(cityStem)) != nil
                    if !validName { EarthErrorMessage("Use a shorter package name without an extension or special characters.") }
                    Button("Export City Package…") { startCityExport(cityStem) }
                        .disabled(!validName || !isDownloaded)
                }
                .disabled(!canStartWork)
            }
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
}
