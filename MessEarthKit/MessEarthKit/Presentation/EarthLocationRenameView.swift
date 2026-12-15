import SwiftUI

struct EarthLocationRenameView: View
{
    let viewModel: EarthLocationRenameViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View
    {
        VStack(alignment: .leading, spacing: 16)
        {
            Text("Rename Location").font(.headline)
            HStack
            {
                TextField("Name", text: Binding(get: { viewModel.name }, set: viewModel.setName))
                    .textFieldStyle(.roundedBorder).disabled(viewModel.isSaving)
                EarthAutomaticNameMenu(area: viewModel.area, names: viewModel.suggestions,
                                       refresh: viewModel.useAutomaticName, choose: viewModel.choose)
                    .disabled(viewModel.isSaving)
                if viewModel.isResolving || viewModel.isSaving { ProgressView().controlSize(.small) }
            }
            if let error = viewModel.errorMessage { EarthErrorMessage(error) }
            HStack
            {
                Spacer()
                Button("Cancel") { viewModel.cancelLookup(); dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(viewModel.isSaving)
                Button("Rename", action: viewModel.save).keyboardShortcut(.defaultAction)
                    .disabled(viewModel.isSaving || viewModel.isResolving || viewModel.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560)
        .interactiveDismissDisabled(viewModel.isSaving)
        .onChange(of: viewModel.didSave) { if viewModel.didSave { dismiss() } }
        .onDisappear(perform: viewModel.cancelLookup)
    }
}

struct EarthAutomaticNameMenu: View
{
    let area: EarthLocationArea
    let names: [EarthLocationName]
    let refresh: () -> Void
    let choose: (EarthLocationName) -> Void

    var body: some View
    {
        Menu
        {
            Button("Find Place Names", action: refresh)
            ForEach(names.indices, id: \.self)
            { index in
                let name = names[index]
                Button(name.title(area: area) + (index == 0 ? " (Recommended)" : "")) { choose(name) }
            }
            Divider()
            Button("Use Coordinates") { choose(.custom(EarthLocationDraft.coordinates(area.center))) }
        } label: {
            Text("Auto")
        } primaryAction: { refresh() }
        .fixedSize()
    }
}
