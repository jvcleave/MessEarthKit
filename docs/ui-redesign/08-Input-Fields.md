# Input fields and form design

Use the same compact field in the navigator, inspectors, sheets, map search, preview and Settings. The City Package example establishes the order of information. Keep experimental status in plain text without a badge.

## Proposed SwiftUI components

| Component | Responsibility |
|---|---|
| InspectorFieldLabel | Place a single-line, medium-weight label above the editor. Align secondary controls such as Use Auto Name at the trailing edge. Shorten the action at narrow widths while retaining its accessible name. |
| InspectorTextField | Bind a native text or secure editor to the existing draft or semantic setter. Give the editor all remaining width. Leave native text selection, submission and keyboard navigation intact. |
| InspectorNumericField | Show a fixed measurement unit alongside the editable number. Allow incomplete edits while typing. Validate before committing or starting work. |
| InspectorFilenameField | Bind only the stem. Draw the format extension in a separate trailing segment. Reset the override through the existing naming action. |
| InspectorValidationMessage | Show a wrapping caption and warning symbol immediately below the field. Keep general job errors with their job. |

Share a rounded outline, native text background, small insets and a stronger keyboard focus ring across editors. Use semantic foreground and separator colors in both appearances. Increase outline contrast when requested. Keep suffixes on a single line behind a divider and include units or extensions in the accessible label. Use secondary static text for read-only values. Disabled controls retain their boundary and lose editing and action availability.

## Migration and verification

1. Introduce the components in the app presentation layer. Keep stored values, package APIs and file access unchanged.
2. Migrate project title and rename, location creation and rename, width, depth, variant creation and rename. Preserve blank automatic variant names, map updates and draft cancellation.
3. Migrate search and filtering. Keep the system Projects toolbar search and its keyboard command. Check arrow selection, Return and Escape in map search.
4. Migrate optimized geometry error, export and rename stems, and the independent City Package stem. Test switching formats, restoring automatic names, invalid characters, long names, direct submission and enqueue.
5. Migrate manual preview memory and secure API key entry. Keep native pickers, toggles, sliders and system folder panels. Verify masking, disabled controls, inline errors and reload behavior.
6. Inspect narrow and wide layouts, Tab focus, long text, light and dark appearance and Increase Contrast. Build the example and run focused tests including the City Package workflow.

## City Package parity

Keep a separate City Package disclosure for a downloaded variant. Describe the experimental full capture with native detail and three simplified levels, requiring opaque, unlit materials. Show Package name, Use Auto Name, the fixed .messearth suffix, validation, and a reminder that the folder is saved outside project history. A full-width Export City Package action opens the destination chooser.

Keep existing destination checks, progress, cancellation, verification and Finder reveal. A successful export may show its last filename for that variant in memory only. Cancellation and failure must never report a new success. Do not enqueue the package or register it in managed history.
