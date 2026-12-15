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
            let validation = InspectorNameValidation.required(viewModel.name)
            InspectorTextField(
                "Location name",
                text: Binding(get: { viewModel.name }, set: viewModel.setName),
                validation: validation ?? viewModel.errorMessage
            )
            {
                EarthAutomaticNameMenu(
                    area: viewModel.area,
                    names: viewModel.suggestions,
                    refresh: viewModel.useAutomaticName,
                    choose: viewModel.choose
                )
                .disabled(viewModel.isSaving)
                if viewModel.isResolving || viewModel.isSaving { ProgressView().controlSize(.small) }
            }
            .disabled(viewModel.isSaving)
            HStack
            {
                Spacer()
                Button("Cancel") { viewModel.cancelLookup(); dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(viewModel.isSaving)
                Button("Rename", action: viewModel.save).keyboardShortcut(.defaultAction)
                    .disabled(viewModel.isSaving || viewModel.isResolving || validation != nil)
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
            ForEach(names.indices, id: \.self)
            { index in
                let name = names[index]
                Button(name.title(area: area) + (index == 0 ? " (Recommended)" : "")) { choose(name) }
            }
            if !names.isEmpty { Divider() }
            Button("Find Place Names", action: refresh)
            Button("Use Coordinates") { choose(.custom(EarthLocationDraft.coordinates(area.center))) }
        } label: {
            Text(names.isEmpty ? "Auto Name" : "Auto Name (\(names.count))")
        } primaryAction: { refresh() }
        .fixedSize()
        .help("Click to use the recommended name, or open the menu to choose a name.")
    }
}
