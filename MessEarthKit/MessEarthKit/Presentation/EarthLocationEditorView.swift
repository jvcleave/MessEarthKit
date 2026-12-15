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
                InspectorTextField("Location name", text: Binding(get: { project.locationDraft?.location.title ?? "" }, set: project.setLocationTitle),
                                   validation: project.namingError ?? InspectorNameValidation.required(draft.location.title), focus: $nameFocused)
                {
                    if project.resolvingName { ProgressView().controlSize(.small) }
                    EarthAutomaticNameMenu(area: location.area, names: project.nameSuggestions,
                                           refresh: project.restoreAutomaticLocationName, choose: project.chooseSuggestedName)
                }
                .onAppear { nameFocused = true }
            }
            else { LabeledContent("Location", value: location.displayTitle) }
            LabeledContent("Center", value: EarthLocationDraft.coordinates(location.area.center))
            Button("Use Map Center", action: project.useMapCenter).disabled(project.mapCenter == nil)
            if let area = project.displayedLocationArea
            {
                InspectorNumericField(title: "Width", text: Binding(get: { project.displayedLocationArea?.widthMeters ?? "" }, set: project.setWidth),
                                      unit: "m", validation: dimensionError(area, width: true))
                InspectorNumericField(title: "Depth", text: Binding(get: { project.displayedLocationArea?.heightMeters ?? "" }, set: project.setHeight),
                                      unit: "m", validation: dimensionError(area, width: false))
            }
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

    private func dimensionError(_ area: EarthLocationArea, width: Bool) -> String?
    {
        var probe = area
        if width { probe.heightMeters = "1" }
        else { probe.widthMeters = "1" }
        do
        {
            try probe.validate()
            _ = try probe.request(detail: .standard)
        }
        catch { return "Enter a positive number in meters within 64 bytes." }
        do { _ = try EarthMapAreaGeometry(area: probe) }
        catch { return error.localizedDescription }
        return nil
    }
}
