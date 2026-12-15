import SwiftUI

struct EarthAddressField: View
{
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel
    @FocusState private var focused: Bool

    private func focusField() { focused = true }

    var body: some View
    {
        VStack(alignment: .leading, spacing: 6)
        {
            Group
            {
                InspectorTextField("Search map", text: Binding(get: { project.searchAddress }, set: project.setAddress),
                                   prompt: "Place or latitude, longitude", validation: project.addressValidation, focus: $focused)
                    {
                        Button("Search", action: submit)
                            .buttonStyle(.link)
                            .disabled(project.addressValidation != nil || project.searchAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .focusedSceneValue(\.earthSearch, project.isBusy || !library.canStartWork ? nil : EarthMenuAction(perform: focusField))
                    .onSubmit { submit() }
                    .onKeyPress(.downArrow) { project.moveSearchHighlight(1) ? .handled : .ignored }
                    .onKeyPress(.upArrow) { project.moveSearchHighlight(-1) ? .handled : .ignored }
                    .onKeyPress(.escape)
                    {
                        guard project.searchIsOpen else { return .ignored }
                        project.dismissSearch()
                        return .handled
                    }
            }
            if let message = project.searchMessage { Text(message).font(.callout) }
            ForEach(project.searchChoices.indices, id: \.self)
            { index in
                let choice = project.searchChoices[index]
                Button
                {
                    project.chooseSearchResult(choice)
                    focused = false
                } label: {
                    Label(choice.title, systemImage: project.searchHighlight == index ? "arrow.turn.down.left" : "mappin")
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(project.searchHighlight == index ? .isSelected : [])
            }
        }
        .onDisappear(perform: project.dismissSearch)
    }

    private func submit()
    {
        if let index = project.searchHighlight, project.searchChoices.indices.contains(index)
        { project.chooseSearchResult(project.searchChoices[index]) }
        else { library.updateMap(project.id) }
    }
}
