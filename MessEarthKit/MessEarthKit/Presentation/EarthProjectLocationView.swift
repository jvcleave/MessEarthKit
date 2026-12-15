import SwiftUI

struct EarthProjectLocationView: View
{
    let location: EarthLocationRecord
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel
    @State private var renameDraft: EarthLocationRenameViewModel?

    var body: some View
    {
        @Bindable var workspace = project.workspace
        Section("Area")
        {
            LabeledContent("Width", value: "\(location.area.widthMeters) m")
            LabeledContent("Depth", value: "\(location.area.heightMeters) m")
            if location.isFrozen
            {
                Label("Area frozen", systemImage: "lock")
                if project.canAdjustArea(location.id)
                {
                    Button("Adjust Area") { project.adjustLocationArea(location.id) }.disabled(!library.canStartWork)
                }
                else { Text("Duplicate this location to edit its area.").font(.caption) }
            }
            else
            {
                Button("Edit Area") { project.startArea(location, copying: false) }
                    .disabled(!library.canStartWork || project.isBusy)
            }
            HStack
            {
                Button("Rename…") { project.prepareLocationRename(location.id) { renameDraft = $0 } }
                    .disabled(!library.canStartWork || !project.canRenameLocation(location.id))
                Button("Duplicate") { project.startArea(location, copying: true) }.disabled(!library.canStartWork || project.isBusy)
                Spacer()
                Button(role: .destructive) { library.requestLocationDeletion(project.id, locationID: location.id) } label: { Image(systemName: "trash") }
                    .help("Delete Location").accessibilityLabel("Delete location \(location.displayTitle)")
                    .disabled(!library.canDeleteLocation(project.id, locationID: location.id))
            }
            .disabled(project.areaAdjustment != nil)
        }
        .sheet(item: $renameDraft) { EarthLocationRenameView(viewModel: $0) }
        Section("Variants")
        {
            if let detail = workspace.variantDetail
            {
                let validation = InspectorNameValidation.variant(workspace.variantName)
                InspectorTextField("Variant name", text: $workspace.variantName, prompt: "Automatic", validation: validation)
                {
                    InspectorAutoNameButton { workspace.variantName = "" }.disabled(workspace.variantName.isEmpty)
                }
                .disabled(project.isBusy || !library.canStartWork)
                Picker("Detail", selection: Binding(get: { detail }, set: { workspace.variantDetail = $0 }))
                {
                    ForEach(EarthProjectDetail.allCases)
                    { level in Text("\(level.title) (\(Int(level.errorMeters)) m)").tag(level) }
                }
                if location.variants.contains(where: { $0.detail == detail })
                { Text("This detail already exists. Creating another variant keeps both copies.").font(.caption) }
                if !location.isFrozen { Text("Creating the first variant freezes this area. Download starts separately.").font(.caption) }
                HStack
                {
                    Button("Create Variant") { project.addVariant(location.id, detail: detail, name: workspace.variantName) }
                        .disabled(!project.canAddVariant || !library.canStartWork || validation != nil)
                    Button("Cancel", action: workspace.cancelVariant).disabled(project.isBusy)
                }
            }
            else
            {
                Button("Add Variant", action: project.beginVariant)
                    .disabled(!library.canStartWork || !project.canAddVariant)
            }
            if location.variants.isEmpty { Text("No variants yet") }
            ForEach(location.variants)
            { variant in
                Button(location.variantLabel(variant))
                {
                    project.selectWorkspaceRow(.variant(locationID: location.id, variantID: variant.id))
                }
                .disabled(!project.canChangeWorkspaceSelection)
            }
        }
    }
}
