import SwiftUI

struct InspectorFieldLabel<Actions: View>: View
{
    let title: String
    @ViewBuilder let actions: () -> Actions

    var body: some View
    {
        HStack(spacing: 4)
        {
            Text(title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            actions().controlSize(.small)
        }
    }
}

struct InspectorValidationMessage: View
{
    let message: String

    var body: some View
    {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

struct InspectorTextField<Actions: View>: View
{
    let title: String
    @Binding var text: String
    var prompt: String
    var suffix: String
    var secure: Bool
    var validation: String?
    var focus: FocusState<Bool>.Binding?
    let actions: () -> Actions
    @FocusState private var localFocus: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, text: Binding<String>, prompt: String = "", suffix: String = "",
         secure: Bool = false, validation: String? = nil, focus: FocusState<Bool>.Binding? = nil,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() })
    {
        self.title = title
        _text = text
        self.prompt = prompt
        self.suffix = suffix
        self.secure = secure
        self.validation = validation
        self.focus = focus
        self.actions = actions
    }

    var body: some View
    {
        let binding = focus ?? $localFocus
        let focused = binding.wrappedValue && enabled
        let increased = contrast == .increased
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        VStack(alignment: .leading, spacing: 5)
        {
            InspectorFieldLabel(title: title, actions: actions)
            HStack(spacing: 0)
            {
                Group
                {
                    if secure { SecureField("", text: $text, prompt: Text(prompt)) }
                    else { TextField("", text: $text, prompt: Text(prompt)) }
                }
                .labelsHidden()
                .textFieldStyle(.plain)
                .accessibilityLabel(suffix.isEmpty ? title : "\(title), \(suffix)")
                .accessibilityHint(validation ?? "")
                .focused(binding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                if !suffix.isEmpty
                {
                    Text(suffix).lineLimit(1).fixedSize()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .overlay(alignment: .leading) { Color.primary.opacity(increased ? 0.7 : 0.25).frame(width: 1) }
                        .accessibilityHidden(true)
                }
            }
            .background(enabled ? Color(nsColor: .textBackgroundColor) : Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay {
                shape.strokeBorder(increased ? Color.primary : Color(nsColor: .labelColor).opacity(enabled ? 0.32 : 0.19),
                                   lineWidth: increased ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if focused
                {
                    shape.strokeBorder(Color.accentColor, lineWidth: increased ? 3 : 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .onTapGesture { if enabled { binding.wrappedValue = true } }
            if let validation { InspectorValidationMessage(message: validation) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InspectorNumericField: View
{
    let title: String
    @Binding var text: String
    let unit: String
    let validation: String?

    var body: some View
    {
        InspectorTextField(title, text: $text, suffix: unit, validation: validation)
            .monospacedDigit()
    }
}

struct InspectorAutoNameButton: View
{
    let reset: () -> Void

    var body: some View
    {
        Button(action: reset)
        {
            ViewThatFits(in: .horizontal)
            {
                Label("Use Auto Name", systemImage: "arrow.counterclockwise").fixedSize()
                Text("Auto Name").fixedSize()
                Image(systemName: "arrow.counterclockwise")
            }
        }
        .buttonStyle(.link)
        .accessibilityLabel("Use Auto Name")
        .help("Use Auto Name")
    }
}

struct InspectorFilenameField: View
{
    let title: String
    @Binding var stem: String
    let fileExtension: String
    let validation: String?
    let canReset: Bool
    let reset: () -> Void

    var body: some View
    {
        InspectorTextField(title, text: $stem, suffix: "." + fileExtension, validation: validation)
        {
            InspectorAutoNameButton(reset: reset).disabled(!canReset)
        }
    }
}

enum InspectorNameValidation
{
    static func required(_ name: String) -> String?
    {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a name." }
        return name.utf8.count > 512 ? "Keep the name within 512 bytes." : nil
    }

    static func variant(_ name: String) -> String?
    {
        do { _ = try EarthProjectCaptureVariant.normalizedName(name); return nil }
        catch { return "Use up to 256 bytes without control characters." }
    }
}
