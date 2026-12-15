# SwiftUI architecture

[Overview](00-README.md) · [Experience](02-Proposed-User-Experience.md) · [Migration](05-Implementation-Plan.md)

## Native control appearance

Compose standard SwiftUI and AppKit controls using system defaults. Keep system typography, accent color, spacing, focus rings and selection behavior. Avoid custom control styles, decorative panels and theme code. Keep app-specific drawing for functional content such as geographic boundaries, edit handles and 3D models.

## Container choice

Keep `MessEarthKitApp`, `EarthProjectLibraryView` and the existing `NavigationStack`. Prototype `HSplitView` for the navigator and stable map with one trailing `.inspector` scoped to Detail inside the stack. Scope Preview's inspector separately. Test toolbar ownership, Back, resizing and minimums before choosing the container. The fallback is a third split child with explicit visibility, retaining the same state and content. Apple's [SwiftUI inspector session](https://developer.apple.com/videos/play/wwdc2023/10161/) explains Mac column presentation and toolbar scope. An explicit compact presentation is necessary for the proposed sheet.

A root `NavigationSplitView` could own a project browser if Projects were permanently visible. That would change the route model. Nesting it just to obtain a column introduces secondary navigation and sidebar behavior to verify. Start with the existing split. Use a single-selection `List` with tagged rows and controlled disclosure for this two-level tree. `OutlineGroup` is an alternative if it can support controlled expansion, reveal, focus and row actions. Avoid introducing recursive domain data solely for display. Use Form, Section and DisclosureGroup for the inspector and ToolbarItemGroup for frequent commands.

The reviewed SDK declarations support HSplitView from macOS 10.15, OutlineGroup from 11, NavigationStack and NavigationSplitView from 13, inspector and column sizing from 14, and defaultLaunchBehavior from 15. All fit 15.6. Keep the current availability branch for reverse geocoding. See [Apple's navigation migration guide](https://developer.apple.com/documentation/swiftui/migrating-to-new-navigation-types) and [inspector API](https://developer.apple.com/documentation/swiftui/view/inspector(ispresented:content:)). Availability does not establish layout correctness.

## Proposed components

```mermaid
flowchart TB
    Library[EarthProjectLibraryView and existing stack] --> D[EarthProjectDetailView]
    D --> T[EarthProjectToolbar]
    Library --> APop[EarthActivityPopover]
    D --> S[HSplitView]
    S --> N[EarthLocationNavigator]
    S --> M[EarthProjectMapView]
    D --> I[EarthSelectionInspector]
    I --> L[EarthLocationInspector and draft controls]
    I --> V[EarthVariantInspector]
    V --> E[EarthProjectExportControls]
    I --> H[EarthExportHistoryView]
    V --> H
    Library --> P[EarthProjectPreviewView]
    P --> R[EarthRegionPreviewView]
    P --> PI[EarthPreviewInspector]
    Library --> Q[EarthExportQueueView]
    Library --> A[EarthSettingsView]
    H -. openWindow .-> W[EarthExportViewerView]
    W --> WI[EarthExportViewerInspector]
```

Keep a single map at the same structural position. Avoid branching the whole body by size or applying `.id(selection)` to the map. Preserve the rendered camera value separately as protection against container reconstruction. Keep one inspector content builder for column and sheet. Mount one presentation at a time. Sheet and alert state belongs above virtualized rows. Confirmations retain immutable target IDs and descriptive titles until revalidated.

### One owner for each kind of state

| Authority | State and lifetime |
|---|---|
| `EarthApplicationViewModel` | Application opening and relocation, current library identity, move job and recovery. Replacing the library retires all prior UI references. |
| `EarthProjectLibraryViewModel.navigation` | Single workspace stack and revision tickets. Route project UUID selects an existing owner. Continue to own deletion prompts, queue admission, settings, viewer and shared services. |
| Proposed `EarthProjectWorkspaceState` | Main-actor observable presentation state per retained project in this single workspace. One optional visual selection, filter, reveal request, pending intent, draft, last camera, inspector preference and focus return target. Use existing `expandedLocationIDs` until moved once into this owner. |
| `EarthProjectViewModel` | Authoritative loaded project values, editor and active capture mirrors, confirmation, status revisions, operation target, ordinary pending saves, `mapEdit` and `areaAdjustment`. Own semantic mutations. Do not duplicate archives, location arrays or adjustment values in workspace state. |
| `EarthProjectStore` and `EarthAppFiles` | Serialized schema-5 mutations, artifact validation and deletion policy in the store. Central file actor owns managed roots, metadata, confinement, leases and Finder. SDK workers stream large files and manage SQLite. |
| Map and draft | Map surface owns proxy, hit geometry, live gesture and focus. Workspace keeps last valid camera and pending new, copy or existing unfrozen area inputs. Reuse project `mapCenter` as the browsing center and `mapFocus` as a one-shot request or migrate each once. |
| `EarthDownloadQueue` and `EarthPreparationGate` | Jobs keyed by project and variant, generation and source checks, transfer slots and shared preparation. Project projections read live jobs and journal snapshots. |
| `EarthProjectExportViewModel` | Per-variant choices by stable ID, single active project export, history and operation errors. `EarthProjectExportService` owns preflight and publication. `EarthProjectExportHistoryStore` serializes recorded outputs. |
| `EarthExportQueue` | Library-level requests, inclusion, ordering, run ID, active entry, persistence/reconciliation, cancellation and batch collection. Queue Manager is a view. |
| `EarthRegionPreviewViewModel` | Project session display and memory, collection-specific part offset, generation, status, immutable scene and visibility. `EarthPreviewRenderer` owns live camera. Keep this camera local to the live scene. |
| `EarthExportViewerViewModel` | Independent window request, choices, comparison camera, generation, renderer and pending close. |
| `EarthSettingsViewModel` | Library preferences, current key, Keychain interaction, request usage. `EarthAppSettingsStore` persists validated preferences. Public IP results are transient. |

Retain the two unique windows. `WindowGroup` would require separate navigation paths, presentation sessions and carefully redesigned selected-capture reads for concurrent views of the same project. Treat that as a separate product change. Keep per-project restoration independent of scene recreation. Do not rely on `SceneStorage` for relaunch or introduce `AppStorage` for library preferences.

### Durable workspace preferences

Propose an optional project-UUID-keyed field in `EarthAppSettings`, using `EarthSettingsViewModel`, `EarthAppSettingsStore` and the existing `EarthAppFiles` actor. Keep project schema 5 unchanged. Store the exact selection kind and IDs, expanded location IDs, map center and zoom, preferred pane widths and visibility, and expanded inspector sections. Exclude filters, drafts, jobs, credentials and GPU resources. Absence in existing settings is valid. Reject malformed metadata through the normal settings error path.

Coalesce changes after gestures settle. Flush on project switch, close and normal quit, and settle pending writes before relocation. Merge changes through the settings owner so other preferences survive. Prune deleted identities after confirmed deletion. Verify the 1 MiB metadata ceiling against large libraries before committing to this storage design. Surface save failure and retain retryable state without overwriting other settings.

Restore once before applying initial map focus. A valid saved camera takes priority over automatic framing. Restore selection separately from user selection so reopening cannot trigger a competing fit. Tie each user-requested fit to the current project and location, discard stale requests and consume it once after measuring the unobscured map viewport. Ignore initial layout callbacks until restoration completes. Keep preferred pane values distinct from temporary narrow-window constraints. A storage move rebuilds the owners and reloads the preferences from the relocated library.

### Selection contract

The following is illustrative pseudocode for discussion. No type or method here is a required new package API.

```swift
enum WorkspaceSelection: Hashable {
    case location(UUID)
    case variant(locationID: UUID, variantID: UUID)
}

// State is scoped to one project in the workspace.
func select(_ candidate: WorkspaceSelection?) {
    guard resolveDirtyEditOrDefer(.select(candidate)) else { return }
    guard isValidInCurrentProject(candidate) else {
        reconcileSelection()
        return
    }
    let oldParent = selection?.parentID
    selection = candidate
    revealParentIfNeeded()
    if let parent = candidate?.parentID, oldParent != parent { requestFitForCurrentParent() }
}

// The service receives a stable ID, never a row index or title.
func preview(_ target: VariantTarget) {
    guard matchesVisibleSelection(target), mayPreview(target) else { return }
    library.showPreview(target.projectID, captureID: target.variantID)
}
```

1. Use the live selection on Back. On reopen, use the validated workspace selection, including an explicit parent-only or empty choice. If a saved child is gone, prefer its surviving parent. Without a usable workspace selection, use the saved editing location under Decision 36. Preserve both `editingLocationID` and `selectedCaptureID`. Select its saved child only when both IDs agree on the parent. If the stored active capture belongs elsewhere, open the editor's **location summary**. Use an empty state for a project with no locations. Invalid persisted records follow existing load errors, never automatic repair. Invalid presentation hints can safely fall back.
2. A location row always resolves to `.location(id)`, regardless of child count or remembered variant. Disclosure changes only expansion. A row highlight changes visible selection only. Resolve at most one requested footprint. An active area draft takes precedence over the selected location or variant’s parent. With neither, pass no footprint. The current `EarthProjectMapView` reads `editingLocation`, so this requires an explicit input change. Never overlay B while handles still target A. During an incremental migration keep the existing editor visibly identified until the overlay and actions can be switched together.
3. For editing another location, resolve dirty state, await `flushEdits`, validate the target and activate the editor when needed. For Add Variant, keep the intended location ID and detail in a transient workspace draft. Opening the inspector must not call `showLocation` or persist an editor change. Only Create Variant invokes the awaited registration intent. Recheck the original parent, area and eligibility before committing. Keep editor activation independent of camera requests.
4. On child deletion fall back to the surviving parent. On parent deletion select a surviving adjacent parent or clear selection. Close deleted file details, retain the variant and focus the next row. Renaming keeps IDs unchanged. Prune expansion and presentation hints only after successful mutation. Reconcile after rollback against the reloaded record. Continue to honor the store's independent fallbacks.
5. Project-to-project navigation leaves each session in its own owner. Show Source validates project, location, variant and attempt. Reuse the matching project route or route from Projects once. Resolve dirty edits, reveal the child and focus the appropriate inspector. A stale request gives an unavailable explanation. Never find a substitute by matching names.

### Search and automatic naming

Use [MKLocalSearchCompleter](https://developer.apple.com/documentation/mapkit/mklocalsearchcompleter) for address and point-of-interest suggestions. Resolve a selected completion with MapKit and guard it by query generation and project ID. A delayed result must not override newer navigation or gestures. Keep suggestions transient and separate from the existing saved query and accepted result. An identical text query can refer to distinct places. Revalidate a selected completion rather than substituting the existing single-result cache by text alone.

Recognize decimal latitude and longitude locally before sending search text to MapKit. Check finite values, latitude within ±90° and longitude within ±180°, then validate the geographic origin and map display range. Preserve precision. A coordinate submission needs no geocoder. Name lookup is a separate step when creating a location.

**Context-aware naming (Decision 10).** Keep evidence about a selected place separate from the current map center. Recheck whether the selected place still describes the requested footprint. Resolve the actual center after edits settle and ignore stale results. On the older Core Location path, [subLocality](https://developer.apple.com/documentation/corelocation/clplacemark/sublocality) and [areasOfInterest](https://developer.apple.com/documentation/corelocation/clplacemark/areasofinterest) can provide neighborhood or landmark candidates. On macOS 26+, [MKAddressRepresentations](https://developer.apple.com/documentation/mapkit/mkaddressrepresentations) exposes city and region context without a dedicated neighborhood field. Region can mean country. Avoid guessing a district from a formatted street address or selecting the nearest business.

Build one ordered list of distinct, verified candidates for the location inspector and rename sheet. Rank using the selected search result, final center and extent. Invalidate earlier lookups when location, footprint or naming mode changes. Keep candidates transient. A late result must never replace a manual name or an explicit choice.

Review storage before adopting new automatic names. The existing `EarthLocationName.automatic(city:)` drives titles and export names. Preserve manual versus automatic mode, historical labels, existing files and queued requests. Keep place labels separate from filename policy. Verify round trips of the chosen label and naming mode through project and queue storage before changing the representation. Never store invented city strings or change current records during library load. Explicitly handle lookup failure separately from an empty place result.

### Editing and command interfaces

- `EarthLocationNavigator` consumes prepared row values, selection, disclosure and activity summaries. Its actions identify a project and row. `EarthSelectionInspector` receives a resolved state and scoped commands. Avoid passing a read/write project record into view controls.
- `EarthProjectMapView` takes a selected or draft footprint, edit permission, camera binding and focus request. Deliver semantic begin/update/end/cancel actions. Keep `EarthMapAreaGeometry` calculations and test inputs intact. Adapt `EarthMapAreaEditing` to accept an edit identity and area snapshot for a transient draft without inserting a placeholder location into storage.
- New/copy draft values include identity, center, validated dimension strings, naming mode, next detail and optional expected origin snapshot. Share the existing location-level copy rules. Construct a fresh unfrozen record with no variants, using the location’s next suggested detail independently of the highlighted child. Never clone the source record or its asset references. Resolve automatic names with a cancellable request and generation tied to draft ID, center and naming mode. Commit the final validated location in one `EarthProjectStore.mutate` after rechecking source when applicable. Reuse the current record format. Do not create a default record then race a second update.
- Keep the existing `EarthLocationAreaAdjustment` as the sole transaction for registered locations. Its `editingLocation` produces an unfrozen editing projection with empty variants. Build the navigator and affected-child warning from the original record. Keep autosave for project title and search.
- For Edit Area, snapshot the unfrozen location ID, area and naming mode. Keep numeric edits and drag results in a transient draft outside `pendingLocations`. Disable area hit testing while browsing. Save Changes revalidates the expected area and freeze status, preserves the current custom name or resolves automatic naming for the final center, then updates the original ID once. Cancel drops the draft without writing. Preserve unrelated edits and reject stale geometry.
- Keep one pending navigation or close request in the workspace. Compare draft inputs against their starting values. If changed, keep the current selection until the user discards or a save succeeds. Clear the request on Keep Editing or failed save. Revalidate the destination and execute the request only once. Intercept path binding changes before committing a pop. Do not use `onDisappear` as the sole edit guard. Prove toolbar Back, native navigation, window close and termination explicitly. If SwiftUI cannot defer close, isolate a minimal AppKit close/termination coordinator that respects existing window delegates and waits for save results. Disable relocation while a draft remains unresolved. A completed root replacement resets sessions. No implicit save on crash.
- `EarthVariantInspector` reads projected source facts and explicit gates. Use numbered automatic labels for repeated levels, then creation time and a short ID if needed. Pass the explicit draft detail through `EarthConfirmedSelection`, `EarthProjectCaptureService.start` and `EarthProjectStore.recordCapture`. Preserve the expected location snapshot separately from the chosen detail so both validation points can reject stale data even when the requested level differs from the suggested default. Avoid a preliminary write to `EarthLocationEdit.variantDetail`. Cancel discards only the temporary inputs.

### Variant names and capture identity

Plan an optional validated custom name in `EarthProjectCaptureVariant`. Existing records without a name remain automatic. Pass the name through registration and preserve it when rebuilding variants after detail or area changes. Use a project-store mutation keyed by the stable variant ID for Rename and Auto. Keep automatic numbering deterministic across sorting, filtering and relaunch.

Expose a separate display label. Today `EarthProjectCaptureService` and `EarthProjectExportService` also pass `variant.title` into prepared capture identity as `detailName`. Keep technical detail derived from the actual detail level, independent of display names. Resolve UI labels separately for Preview, deletion and activity. Preserve submitted export names when a variant is renamed. An optional variant-name filename component must leave Decision 12's default unchanged.

### Global Activity

Compose `EarthActivityPopover` at the library toolbar level. Derive rows from the existing download queue, retained project owners and export queue. Count each operation once. In particular, a running export queue entry and its project export worker describe one job. Match by the active entry and target IDs. Keep waiting, paused and failed summaries separate from running work. Recheck the originating job generation or run and entry IDs before dispatching a command so a retry cannot receive a stale stop action. Reuse Show Source routing and the pending edit guard. The popover owns no workers or scheduling state.

Keep up to ten successful completion summaries in memory at the application level across project switches. Record successes from settled worker results even when the popover is closed. Use one event per verified ready preparation or published export. Deduplicate queued exports by project and export UUID. Retain IDs and display facts only. Revalidate the exact source and preparation or current export record at invocation. Never hold file leases or GPU resources for a shortcut. Keep unrecorded publication warnings and Finder recovery independent of Clear Recent. Do not reconstruct this list from history or queue reconciliation on launch.

### Job ownership and races

```mermaid
flowchart LR
    U[Intent with target IDs] --> G[Revalidate and flush edits]
    G --> A[Session source queue]
    A --> J[Journal and automatic preparation]
    G --> X[Immediate export]
    G --> Q[Saved request in export queue]
    Q -->|Start checked| X
    X --> F[Preflight and publish new output]
    F --> H[Project history by export ID]
    J --> O[Owning project updates facts]
    H --> O
    O --> V[Rows and inspector derive current display]
```

Keep route, visible selection and job identity independent. Capture target IDs before suspension. Preserve `EarthNavigationTicket` for route changes and add a presentation revision for selection-changing completions on the same route. In particular, `navigation.advance` alone cannot see a sibling selection. Check project, library identity, route ticket, requested variant and intent revision before a late Preview push. Adopt a committed store change even if the initiating view left. Never use a cancelled intent to refocus a different project.

Keep view-local tasks limited to disposable reads and transient interactions. Project or library owners retain work through scrolling, filtering and navigation. Keep per-source generation checks, `captureStatusRevisions`, queued run/entry IDs, worker cancellation checks and main-actor delivery. Closing the workspace does not imply cancelling retained jobs while the process remains alive. On normal process exit rely only on durable checkpoints. Never auto-start either queue after relaunch.

**Filename ownership (Decisions 11 and 12).** Use a single default pattern for first use and reset. Use the chosen place label without appending measurements. Add detail, conditional `optimized` and included channel tags in their existing order with underscore separators. Store the generation preferences through the existing settings owner. Keep automatic versus manual stem state in memory per variant in `EarthProjectExportViewModel`, alongside the current format, channels and optimization choices. Exclude these drafts from persistent workspace restoration (Decision 17). Let `EarthAppFiles` share the same naming and validation rules between preview and publication. Validate the final name as one safe component with exactly one appropriate extension, allowing space for companion suffixes. Retain independent location identity and output UUIDs.

Capture the validated filename with the submitted options for both actions. Extend `EarthQueuedExportRequest` with an optional final filename. For existing schema-1 requests without that field, preserve the original name derivation using only their saved inputs. Reject invalid supplied names explicitly. Keep the same value across queue persistence, retry and relaunch. Review `hasSameExport(as:)` and the library’s pending-request check together so both use consistent duplicate criteria. Collect retains its numeric collision suffixes and paired companions.

**Export timing matters.** Immediate submission captures variant ID and option values synchronously. The service obtains source and name after saves. Queue submission also builds a durable request after saves. Keep source/name-changing work gated through this boundary. Verify expected attempt at acceptance if loosening gates. Continue using `hasSameExport(as:)` for duplicate requests. Receipt of `enqueue` success precedes successful disk persistence. Present save failure and Retry Save. Leave `export.isBusy` and `canStartWork` restrictions intact. Changing B to USDZ after adding A to the queue is possible before START. While A is actively exporting, allow visual browsing without promising that controls on B can be edited.

**Concurrency to test.** `canRunExportQueue` does not explicitly exclude background downloads. A completed archive may coexist with queued automatic preparation. Verify per-entry guards, the shared gate and active target handling. `refreshAfterExport` can adopt reopened data and `adoptEditor` can drop a stale adjustment. Resolve or block incompatible edits explicitly. Map progress must never trigger a stored selection write. Error and recovery controls with captured targets must recheck eligibility on invocation.

### Native file sharing

Both inspector scopes and Queue Manager use one sharing coordinator. Snapshot the selected project and export UUID pairs once per request. In Queue Manager use the checked completed entries, as in Collect. Keep the snapshot independent of later selection changes. Resolve the current tracked record and recheck availability through the existing history and file owners. Respect the existing validated reference for a published queue result whose history write failed. Share saved models directly, without regenerating, decoding or loading the full file into memory. Never share the project folder. See [GLB companion contents](../GLB_INFO.md) for the separate metadata file and embedded location data.

Evaluate [ShareLink](https://developer.apple.com/documentation/swiftui/sharelink) and [NSSharingServicePicker](https://developer.apple.com/documentation/appkit/nssharingservicepicker) against the file lifetime requirement. Prefer a main-actor AppKit coordinator if explicit dismissal and service completion callbacks are needed. The owner must outlive a scrolling row. Keep authorization and read protection through the handoff, including asynchronous consumption. Prototype with `EarthAppFiles.withExportRead` and verify cleanup on dismissal, error and completion. Block incompatible rename, deletion or relocation while the read is active. Never treat selecting a service as proof of delivery.

**Share as ZIP.** Use the app file owner for authorization, temporary storage and cleanup. Resolve each current GLB or USDZ by export identity and include each matching GLB companion when available. Reuse the checks in `EarthAppFiles` used for collection. Use validated base filenames only, with no folder entries. Reuse Collect’s case-insensitive name allocation across the entire batch. Reserve each model and companion together, adding numeric suffixes before the extension and respecting filename byte limits. Reject duplicate final members and path traversal. Exclude other directory contents, private paths and links. Hold read protection while streaming and checking every selected input. Prepare off the main actor with bounded memory and cancellation, then retain the completed temporary ZIP until the sharing service finishes consuming it. Remove only that operation’s temporary files on success, dismissal, failure or cancellation.

The package’s `EarthUSDZExporter` invokes a USDZ-specific writer. Verify general ZIP interoperability, file-size limits and extraction with the intended recipients before selecting an archive implementation. Keep ZIP packaging in the app’s sharing workflow, separate from model codecs and managed output history.

### Preview resources

Initialize inspector visibility once per new Preview route entry. Keep the flag local to the destination above the renderer identity boundary. Preserve it across scene replacement and resize. Store only the preferred Preview inspector width with presentation preferences, separately from Project Detail’s pane visibility and width.

Keep the display mode on the project-owned `EarthRegionPreviewViewModel` with its existing Wireframe initializer. Exclude display mode from workspace restoration. Bind the toolbar’s segmented picker and compact alternative to the same `EarthRegionPreviewViewModel.displayMode` and `setDisplayMode` action. Only a user-requested mode change should trigger a display reload. Keep the viewport’s identity stable during toolbar adaptation. Retain existing busy and invalid-budget gates and make the reason for a disabled control accessible.

Use the existing `EarthPreviewView` with `allowsPanning: true` in `EarthRegionPreviewView`, matching `EarthExportViewerView`. Retain the current gesture handling and camera calculations. Pan changes only the active camera. Reset View and Frame All clear pan in their respective windows.

Retain the service's source checks, authorization through worker settlement and the two-pass loader. `EarthPreviewMemoryLimit` uses half of Metal's recommended working set or a positive finite GiB value whose byte count is at least one and below `Double(Int.max)`, with input bounded to 64 UTF-8 bytes. The manual limit is an admission check and reserves no GPU memory. Check existing bytes + 64 MiB viewport reserve + estimated scene + largest part. Re-admit measured uploads and check actual device allocation. The [default preparation profile](../../Sources/MessEarthKit/API/EarthPreparationProfile.swift) includes 2 million vertices, 6 million indices, 256 MiB decoded textures and 8192 px texture edge per model. Those are separate from scene admission. Keep the viewer’s whole-file decode limits and physical-memory checks separate.

**Memory diagnostics (Decisions 29 and 30).** On a memory-related load failure, capture a small immutable Sendable snapshot from the loader’s existing inspection and upload checks. Successful loads, cancellation, input validation and unrelated failures expose no diagnostic breakdown. Carry the failure category and optional snapshot through `EarthRegionPreviewService` to `EarthRegionPreviewViewModel` before formatting the error. The generic `.workingSet` can also indicate arithmetic overflow. Preserve that distinction at the check site. Keep diagnostics scoped to the requested collection, part, mode, applied limit and load generation. Discard stale results, clear obsolete values on a new request and retain no decoded models or Metal resources for diagnostics.

Count the inspected part whose cost was included before a failed admission, even though the existing progress counter advances only after admission. Show initial estimates separately from the revised upload projection and observed device allocation. Never sum observed allocation with the initial allocation again. Keep the existing early exit and cancellation points. Do not decode additional parts to complete a report.

Reuse `EarthPreviewView` for the same renderer. Its NSView captures the renderer at creation. Preserve `.id(ObjectIdentifier(renderer))` on replacement. `revision` drives redraw, never scene reconstruction for an inspector toggle. `fittingDistance` already uses the tighter field of view and a bounding sphere with a 1.1 margin. Verify actual viewport aspect before changing that calculation.

Continue to call `publish(scene:)` with the default camera on each new Preview scene. Keep Reset View available for the active region or part. Preserve the Exported Model viewer’s separate comparison camera. Cache no GPU scenes for Back. Keep the visibility and generation checks on publication and visible failures. On hidden completion, re-enter through a method that verifies the collection and reloads if no scene remains. Display changes while loading stay disabled unless a later design explicitly adds replacement and settlement.

Keep the GLB export thumbnail pipeline unchanged. Decision 24 excludes viewport screenshots from both model windows.

### Exported Model inspector

Initialize visibility on the transition from a closed to an open viewer window. Keep this flag independent of the export request and renderer identity so file changes, retries and refocusing the open window preserve it. Remember the preferred viewer inspector width separately from the Preview inspector width. Do not restore collapsed visibility after closing.

Preserve the existing `EarthExportViewerService.buildScene` rendering path and automatic viewer admission. Do not bind the viewer to Preview’s display mode or add a viewer mode selector.

Extend `EarthExportViewerModel` with immutable display facts from the current history record, decoded file and scene bounds. Use existing GLB option and optimization readers and USDZ metadata under the viewer read lease. Keep measured delivery data distinct from preparation limits, current editor settings and attributes synthesized during import. Preserve available facts if optional information is absent. Never load the originating capture to populate this inspector.

Publish details with the same generation and export UUID as the renderer. Clear previous facts on a pending switch or failed replacement. Keep scene identity stable during inspector changes. Resolve the viewer’s exact export ID again for Finder and both sharing commands, independent of the workspace selection. Preserve the existing comparison camera and release-on-close behavior.

### Project card grid

Use an adaptive `LazyVGrid` in the Projects root with `EarthProjectCardView` keyed by project UUID. Group the image and labels using standard layout and native selection and focus feedback. Omit decorative card backgrounds, borders and shadows. Provide prepared counts, date and activity from retained owners. Request static map snapshots for visible cards through one app-owned service with bounded concurrency. Avoid a live Map per card. Keep rendering independent of capture downloads, preparation and the 3D viewer.

Fit the last selected saved location’s full footprint to the card aspect ratio with padding. Resolve a variant to its parent and ignore drafts and the workspace camera. Use a request identity incorporating project ID, location ID, saved footprint, display size, scale and appearance. Cancel obsolete requests and reject stale completions after scrolling, layout changes, project deletion or library replacement. Do not refetch for progress ticks. Check attribution and permitted reuse before introducing image caching. Keep images out of project records. Opening a card uses the normal workspace restoration path independently of thumbnail framing.

### Performance guardrails

Project nested arrays are adequate as the canonical record. Project small value summaries at the boundaries. Profile repeated `captures` flattening, `history.filter` and `containsPending` before adding derived indexes. Avoid copying full hierarchies per progress tick. Scope observers to the active row, activity summary and inspector. Load expensive metadata once per change, outside the main actor. Keep MapReader projection responsive during gestures. Never perform file enumeration or GPU creation in a view body. See [measurement plan](06-Testing-and-Validation.md).
