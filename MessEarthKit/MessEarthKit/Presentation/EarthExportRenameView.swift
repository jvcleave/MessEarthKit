import SwiftUI

struct EarthExportRenameView: View
{
    let viewModel: EarthExportRenameViewModel
    let canRename: Bool
    let rename: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View
    {
        VStack(alignment: .leading, spacing: 16)
        {
            Text("Rename Export").font(.headline)
            let validation = viewModel.nameValidation
            InspectorFilenameField(title: "Filename", stem: Binding(get: { viewModel.name }, set: viewModel.setName),
                                   fileExtension: viewModel.record.format.fileExtension,
                                   validation: validation ?? viewModel.errorMessage,
                                   canReset: canRename && !viewModel.isResolving, reset: viewModel.useAutomaticName)
                .disabled(!canRename)
            if viewModel.isResolving { ProgressView().controlSize(.small) }
            Text("Renames the exported file and its optional information companion.")
                .font(.caption).foregroundStyle(.secondary)
            HStack
            {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") { rename(); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(!canRename || viewModel.isResolving || validation != nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onDisappear(perform: viewModel.cancelLookup)
    }
}
