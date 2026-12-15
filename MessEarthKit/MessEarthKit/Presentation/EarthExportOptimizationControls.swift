import SwiftUI

/// Changes apply only to the new optimized delivery, never the captured source.
struct EarthExportOptimizationControls: View
{
    @Binding var errorDraft: String?
    let settings: EarthExportOptimizationSettings
    var showsTextureOptions = true
    let setSettings: (EarthExportOptimizationSettings) -> Void

    static func validation(_ draft: String?) -> String?
    {
        guard let draft, EarthExportOptimizationSettings.geometryErrorMeters(draft) == nil else { return nil }
        return "Enter zero or a positive number in meters."
    }

    private func setError(_ text: String)
    {
        errorDraft = text
        var value = settings
        if let meters = EarthExportOptimizationSettings.geometryErrorMeters(text) { value.maximumErrorMeters = meters }
        // Any edit invalidates a previously checked delivery plan.
        setSettings(value)
    }

    var body: some View
    {
        VStack(alignment: .leading, spacing: 8)
        {
            HStack
            {
                Text("Target triangles")
                Slider(value: Binding(get: { settings.triangleFraction }, set: { var value = settings; value.triangleFraction = $0; setSettings(value) }), in: 0.05 ... 1, step: 0.05)
                Text(settings.triangleFraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(width: 45, alignment: .trailing)
            }
            InspectorNumericField(title: "Maximum geometry error",
                                  text: Binding(get: { errorDraft ?? settings.maximumErrorMeters.formatted(.number.grouping(.never)) }, set: setError),
                                  unit: "m", validation: Self.validation(errorDraft))
            if showsTextureOptions
            {
                Picker("Maximum texture edge", selection: Binding(get: { settings.maximumTextureDimension }, set: { var value = settings; value.maximumTextureDimension = $0; setSettings(value) }))
                {
                    Text("Original size").tag(Int?.none)
                    ForEach([8192, 4096, 2048, 1024], id: \.self) { edge in Text("\(edge) px").tag(Int?.some(edge)) }
                }
                Text("The error limit and protected mesh borders can keep more triangles than the target. Texture resizing changes appearance. Source files are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
