# Incremental implementation plan

[Overview](00-README.md) · [Ownership](03-SwiftUI-Architecture.md) · [Validation](06-Testing-and-Validation.md) · [Decision gates](07-Open-Questions-and-Decisions.md)

**Planning only.** Each phase ends at a usable checkpoint. Complexity is relative. S is isolated presentation or evidence work, M spans several controls or owners, L changes workflow or lifetime, and XL includes a new persistence transaction or cross-window behavior. No calendar estimate assumes a known design or test environment.

## Form migration

Follow the [Input fields and City Package migration](08-Input-Fields.md) across phases 3–9. Include the experimental .messearth folder in phase 6 as an independent export with its own name and user-selected destination. Verify native and three simplified levels, opaque unlit material requirements and exclusion from project history in phase 10.

## Recommended sequence

| Phase | Size | Depends on | Deliverable and reason for order |
|---|---|---|---|
| 0 | M | Review | Freeze the reachable baseline and identify representative data. |
| 1 | L | 0 | Resolve identity, restoration and commands before changing containers. |
| 2 | M | 1 | Prove the three-pane layout at actual window sizes with the map stable. |
| 3 | L | 2 | Move browsing, discovery, location selection and existing map interactions without changing saves. |
| 4 | XL | 3 | Add explicit creation and editing, draft protection and separate frozen adjustments. |
| 5 | L | 3–4 | Put variant registration, progress and hidden-job recovery into the shared inspector. |
| 6 | L | 5 | Move export options and integrate queue submission and cancellation together. |
| 7 | XL | 6 | Surface retained outputs, Queue Manager and cancellable single and batch sharing. |
| 8 | L | 1, 5, 7 | Move Preview and viewer controls, verify Metal lifetime and Back. |
| 9 | L | 4, 7 | Build the Projects card grid and map snapshots, then finish Settings, global commands and relocation. |
| 10 | M | 2–9 | Validate real-world density, input and performance against the baseline. |
| 11 | S–M | All gates | Reconcile parity, remove superseded UI and update public guidance. |

The original sequence groups navigation and map editing and delays queue integration. Split browsing from saving, then move queue submission alongside export configuration. A compact design that loses Stop Queue, Collect or access to retained results cannot replace the old path. Accessibility, keyboard and performance checks belong in every phase. The final pass compares complete workflows.

## Engineering tasks and exit criteria

Paths below are under [the example app](../../MessEarthKit/MessEarthKit/) unless qualified. Names marked new are proposals. Reuse current actors and tests. Prefer a short-lived internal view choice during migration with one set of owners. Never mount both maps or both Preview surfaces at once.

### 0 · Record existing behavior

- Use the [parity matrix](04-Feature-Parity-Matrix.md) as a checklist. Trace all actions from `MessEarthKitApp.swift`. Recheck pending project and SDK edits at implementation time. Capture reference views using a disposable library, including missing history, inactive errors and narrow widths.
- Reuse `Storage/Tests/EarthProjectStoreTests.swift` and `Workflow/Tests/EarthProjectCaptureTests.swift` fixtures. Establish current keyboard focus, camera, renderer and file baselines. Identify which failures already occur.
- **Exit** — Each live action has a verified owner, expected effect and comparison case. **Rollback** — No implementation change.

### 1 · Prove visible selection without mutating the project

- New `Workflow/EarthWorkspaceSelection.swift` and `Workflow/Tests/EarthWorkspaceSelectionTests.swift` for the value and resolution rules. Add `Presentation/EarthProjectWorkspaceState.swift` for retained presentation state. Integrate it in `Presentation/EarthProjectViewModel.swift`. Use existing records as input.
- Extend `Presentation/EarthProjectLibraryView.swift` to check same-route selection changes before deferred preview navigation. Keep `Workflow/EarthProjectNavigation.swift` tickets for path changes. Preserve all project and library work gates. Gate editor mutations by explicit parent and current confirmation.
- Plan optional workspace preferences in `Storage/EarthAppSettingsStore.swift` and the settings owner in `Presentation/EarthSettingsView.swift`. Validate current settings compatibility, bounded size and deletion cleanup. Connect selection and expansion first, then pane state in Phase 2 and camera in Phase 3. Include orderly shutdown and storage relocation in the save lifecycle.
- **Exit** — With no saved workspace selection, an editing location of B and an active capture under A open B’s summary. Both stored IDs remain unchanged. A valid workspace selection takes precedence on reopen. Explicit location selection with zero, one or many children, duplicate children, late preview, deleted child, invalid restoration hint and unrelated completion pass. Browsing leaves project metadata unchanged. Verify separate settings round trips. **Rollback** — Disconnect the presentation state, leaving stored selection semantics intact.

### 2 · Prototype the responsive shell

- Modify `Presentation/EarthProjectDetailView.swift` and `EarthProjectMapView.swift`. Add `EarthLocationNavigator.swift`, `EarthSelectionInspector.swift` and `EarthProjectToolbar.swift` in Presentation. Start with a read-only selection summary, explicit overlay input and a reachable current controls path.
- Use native controls throughout. Check placement against real content and system spacing. Treat the PDF as an organizational reference only.
- Test split plus inspector, toolbar placement, focus, minimum-width relaxation and the compact chooser/sheet. Keep existing map interactions tied to the correct active editor or disable them while viewing another parent. Retain project errors and Retry Save outside the inspector.
- **Exit** — At 720, 800, 1099, 1100 and 1440 pt, every action is reachable and selecting siblings never rebuilds or refits the map. **Rollback** — Revert the container choice independently of selection. Use three split children only if the native inspector fails measured layout needs.

### 3 · Navigator, map and existing edits

- Recompose `EarthProjectLocationView.swift` and `EarthLocationEditorView.swift` into a compact navigator and new `EarthLocationInspector.swift`. Preserve parent activity, expanded IDs, `EarthLocationRenameView`, deletion confirmations and automatic naming.
- Extend `EarthAddressField` and `Services/EarthLocationLookup.swift` for live place suggestions, local coordinate input and accessible keyboard selection. Update `Workflow/EarthProjectCaptureService.swift` and the project owner to distinguish chosen places with identical queries and ignore obsolete responses.
- Move the search field, scale and map controls. Keep `EarthMapAreaEditing` and `EarthMapAreaGeometry`. Draw only the selected location’s footprint or active draft. Fit the padded footprint once on a user-selected parent change or Frame Location. Use actual unobscured viewport bounds. Preserve the camera on sibling selection, Back and project restoration. Give keyboard access to center, size and zoom. Guard switching away from an adjustment now.
- **Exit** — Search and pan create no location. Click, keyboard and filtered reveal agree on the target. Existing Add, Duplicate, autosave and Apply still work before changing those boundaries. **Rollback** — Restore existing editor and map chrome as a unit.

### 4 · Explicit creation, duplication and area editing

- Extend `EarthCityLookup` to provide verified place candidates and add a shared Auto menu to location creation and rename. Rank candidates by search context, center and extent. Verify `EarthLocationName` persistence for automatic, alternate and manual labels, including coordinate fallback. Protect saved identities and earlier deliveries. Apply export filename preferences separately in Phase 6.
- Default to read-only map browsing. Route Edit Area through an in-memory snapshot. Replace per-field and drag-release area saves with one validated update on Save Changes. Keep Rename independent and retain title and search autosave.

- Add a transient `Workflow/EarthLocationDraft.swift` and a focused draft section in `EarthLocationInspector`. Refactor `Storage/EarthProjectStore.swift` to share name/copy rules and commit a validated complete area, name and seed once. Preserve schema 5 and existing adjustment snapshot checks. Reuse `EarthLocationName`, `EarthCityLookup` and rename lookup cancellation patterns.
- Adapt `Workflow/EarthMapAreaEditing.swift` to take the transient target safely. Modify `EarthProjectViewModel` and `EarthProjectLibraryViewModel` to prompt before abandoning unsaved area changes. Resume navigation once after Save or Discard. Keep Editing and failed saves leave the current edit in place. Include storage move, native Back, close and quit protection in `MessEarthKitApp.swift` if required. Add an isolated window coordinator only after testing native interception.
- **Exit** — Cancellation creates no record or archive. Save Location inserts once. A duplicate starts unfrozen with zero variants and triggers no work. Save Changes preserves identity. Cancel restores the saved footprint. Failed saves retain input. Late city responses cannot replace manual names. Applying a stale adjustment cannot alter completed work. **Rollback** — Keep draft UI disabled until every exit is safe. Revert to immediate creation only after resolving any active draft. Saved files need no migration.

### 5 · Variants, downloads and progress

- Add `Presentation/EarthVariantInspector.swift` and `EarthActivityPopover.swift`. Host Activity in the library toolbar, reuse Show Source across projects and distinguish waiting jobs from running jobs. Track the last ten successful operations in memory. Add one entry after download and preparation succeed, with Preview Model and Reveal Models. Keep failures and paused work separate. Use the toolbar indicator for background feedback without introducing notification infrastructure or settings. Split reusable progress actions from `EarthProjectCapturesView.swift`. Keep `EarthIPRestrictionsView`, `EarthErrorMessage` and current `EarthDownloadQueue` scheduling.
- Extend `Storage/EarthProjectCaptureVariant.swift` coding and `EarthProjectStore.swift` for optional names. Preserve automatic naming for existing records. Separate UI labels from technical detail and test rename after download, reset and source replacement.
- Route all Add Variant actions to one temporary inspector. Update `EarthProjectViewModel.swift`, `Workflow/EarthProjectCaptureService.swift` and `Storage/EarthProjectStore.swift` to validate and register the explicit detail on Create Variant. Keep later detail changes subject to existing eligibility checks. Surface real phases and capability reasons. Avoid reusing the alternate `EarthWorkspaceViewModel`. Check preparation cancellation, foreground Preview retry and paused or unavailable sources independently.
- **Exit** — Cancel leaves the project unchanged. Each entry point creates one child at the chosen detail on confirmation. No implicit transport, all stop actions operate on the intended job when filtered, two source slots and one preparation remain. **Rollback** — Retain current cards until every conditional control maps to an equivalent.

### 6 · Delivery and queue submission

- Implement Decisions 11 and 12 in this phase so both export paths use the same preview and validation. Add the filename section in `EarthSettingsView.swift`, preferences in `EarthAppSettingsStore.swift`, and a per-variant override. Update `EarthAppFiles.swift`, `EarthProjectExportService.swift`, `EarthExportQueueStore.swift` and the library duplicate check. Confirm existing queued requests keep their original naming behavior.

- Refactor `Presentation/EarthProjectExportControls.swift` and `EarthExportOptimizationControls.swift` around `Workflow/EarthProjectExportViewModel.swift`. Reuse the four formats and the service's preflight. Validate numeric editing, dependency feedback and queued duplicate checks. Show immediate and queued exports in Activity, counting each once. Add one recent shortcut per completed export with Open and Show in Finder. Distinguish queue cancellation from immediate cancellation.
- Explicitly associate unrecorded recovery with the result's variant ID. Today `addToQueue` can change the shared `variantID` while a prior `unrecordedExport` remains. Avoid displaying A's recovery under B. Separate request accepted from queue persisted.
- **Exit** — Queue A as GLB, then set B to USDZ before Start. Verify actual outputs, frozen options and recovery under rapid switching. **Rollback** — Restore card controls while retaining support for submitted filenames already saved in the queue.

### 7 · Files and Queue Manager

- Extract `Presentation/EarthExportHistoryView.swift` from the current controls. Show selected and project-wide history including retained files. Reuse `EarthExportRenameView` and history mutations. Correct suffix handling in `Workflow/EarthExportRenameViewModel.swift` with tests for both formats. Preserve the existing viewer request.
- Add Share… to both scopes of `EarthExportHistoryView`. Resolve the current export by ID and present the native macOS share picker. Coordinate read access and cancellation with `EarthAppFiles`. Verify dismissal and failure cleanup with a disposable fixture before enabling the action.
- Add Share as ZIP… for every delivery. Reuse the sharing coordinator for multi-selection in the project-wide inspector and checked completed results in Queue Manager. Reuse Collect’s file validation, collision naming and companion pairing for a flat ZIP without changing permanent copy behavior. Prepare one temporary archive with bounded memory, progress and cancellation. Verify extraction and cleanup. Keep direct sharing independent of archive creation.
- Rework `EarthExportQueueView.swift` and library routing for Show Source, progress, statuses, ordered selection, cancellation, collection and save recovery. Keep `EarthExportQueue` and `EarthExportCollection` semantics. Show stored request names separately from current source names if they differ.
- **Exit** — Open a retained delivery after deleting a test variant, collect a renamed file with its companion, recover a running entry on restart and verify queue removal never deletes output. **Rollback** — Reuse old queue and history views while retaining access to independently tracked files.

### 8 · Preview and Exported Model

- Move the existing region/part picker, Previous, read-only part count, Next, segmented display picker and Reset into the `EarthProjectPreviewView.swift` toolbar. Use a compact display menu when needed. Move memory controls, Reload Preview, dimensions and Reveal Models into the inspector. Keep sequential part navigation. Create `Presentation/EarthPreviewInspector.swift`. Open it once per Preview visit and keep its width independent of Project Detail. Keep `EarthRegionPreviewView.swift` responsible for viewport feedback, notices and attribution. Reuse `EarthPreviewView` and renderer identity. Modify `EarthExportViewerView.swift` chrome without changing read ownership.
- Add `Presentation/EarthExportViewerInspector.swift`. Show the inspector on each window opening, preserve current visibility during file switches and remember its width independently of Preview. Extend `Workflow/EarthExportViewerService.swift` and `EarthExportViewerViewModel.swift` with verified file facts and reuse Phase 7 sharing and Finder actions. Leave the existing viewer rendering behavior intact and keep the mode picker exclusive to Preview. Keep viewer information and actions bound to the displayed export even when the workspace changes selection.
- Project labeled bounds and pending budget information through `Workflow/EarthRegionPreviewViewModel.swift`. Enable the existing panning option in `EarthRegionPreviewView.swift`, align both interaction hints and add keyboard camera actions without changing initial framing. Preserve the existing project-scoped Wireframe default and session mode selection. Keep default camera framing on every Preview load and preserve the separate viewer comparison behavior. Omit Screenshot from both windows and retain GLB companion thumbnails.
- In a separate Phase 8 checkpoint, project diagnostic snapshots from `Rendering/EarthRegionPreviewLoader.swift` and `Rendering/EarthPreviewResources.swift` through `Workflow/EarthRegionPreviewService.swift` and the Preview view model. Show contextual recovery buttons and labeled partial, estimated and measured values only on memory-related load failures. Keep the normal inspector compact. Preserve admission limits and fail-fast behavior.
- **Exit** — Whole region and parts, display reload, budget failure, repeated Back, interrupted loads, close, same-variant viewer camera and simultaneous GPU pressure all pass. **Rollback** — Restore original toolbar and controls. No codec or resource lifetime changes should be necessary for layout.

### 9–11 · Finish, validate and remove obsolete presentation

- **9** — Replace the Projects list with an adaptive grid. Add `Presentation/EarthProjectCardView.swift` and a bounded `Services/EarthProjectThumbnailService.swift`. Verify card opening, keyboard focus, search, sorting and offline behavior before removing the previous list. Update `EarthProjectLibraryView.swift`, `EarthSettingsView.swift`, `EarthRequestUsageView.swift`, `EarthIPRestrictionsView.swift` and `MessEarthKitApp.swift` commands as needed. Surface verified modification dates via the project owner. Verify key, IP, history, movement and storage errors. Keep the grid and Settings changes independently reversible.
- **10** — Exercise [all acceptance journeys](06-Testing-and-Validation.md), compare traces, test keyboard and VoiceOver across window sizes, and fix measured regressions. Keep optimizations independently reversible. Block release on wrong targets, inaccessible work, missing attribution, changed output policy or unexplained data changes.
- **11** — Retire only replaced live views and the temporary switch once parity is signed off. Split out any still-used helpers first. Preserve unconnected features unless separately approved. Update [getting started](../../README.md), [technical reference](../TECHNICAL_REFERENCE.md), [storage contract](../APP_STORAGE.md) and screenshots only as behavior changes. Keep the last working checkpoint recoverable via a source revert without a schema rollback.
