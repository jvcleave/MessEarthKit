import SwiftUI

struct EarthLocationEditorView: View
{
    let location: EarthLocationRecord
    let project: EarthProjectViewModel
    let library: EarthProjectLibraryViewModel
    @FocusState private var nameFocused: Bool

    var body: some View
    {
        Group
        {
            if let draft = project.locationDraft, draft.original == nil
            {
                TextField("Name", text: Binding(get: { project.locationDraft?.location.title ?? "" }, set: project.setLocationTitle))
                    .focused($nameFocused)
                    .onAppear { nameFocused = true }
                HStack
                {
                    EarthAutomaticNameMenu(area: location.area, names: project.nameSuggestions,
                                           refresh: project.restoreAutomaticLocationName, choose: project.chooseSuggestedName)
                    Button("Use Coordinates", action: project.useCoordinates)
                    if project.resolvingName { ProgressView().controlSize(.small) }
                }
                if let error = project.namingError { EarthErrorMessage(error) }
            }
            else { Text(location.displayTitle) }
            LabeledContent("Center", value: EarthLocationDraft.coordinates(location.area.center))
            Button("Use Map Center", action: project.useMapCenter).disabled(project.mapCenter == nil)
            TextField("Width (m)", text: Binding(get: { project.displayedLocationArea?.widthMeters ?? "" }, set: project.setWidth))
            TextField("Depth (m)", text: Binding(get: { project.displayedLocationArea?.heightMeters ?? "" }, set: project.setHeight))
            if let adjustment = project.areaAdjustment
            {
                Text("Applying changes updates all \(adjustment.expectedVariants.count) pending variants. Earlier downloads are retained.")
                HStack
                {
                    Button("Apply Area") { project.applyAreaAdjustment() }.disabled(!project.canApplyAreaAdjustment)
                    Button("Cancel Adjustment", action: project.discardDraft)
                }
            }
            else
            {
                if let error = project.namingError, project.locationDraft?.original != nil
                {
                    EarthErrorMessage(error)
                    Button("Retry Auto", action: project.restoreAutomaticLocationName)
                }
                HStack
                {
                    Button(project.locationDraft?.original == nil ? "Save Location" : "Save Changes") { project.saveLocation() }
                        .disabled(!project.canSaveLocation)
                    Button("Cancel", action: project.discardDraft)
                }
            }
        }
        .disabled(project.isBusy || !library.canStartWork)
    }
}
