# Open questions and decisions

[Overview](00-README.md) · [Experience](02-Proposed-User-Experience.md) · [Architecture](03-SwiftUI-Architecture.md) · [Phases](05-Implementation-Plan.md)

Decisions here guide the design. Implementation remains subject to separate approval.

## Confirmed decisions

### 1 · Configure variants before creation (Option B)

**Add Variant** opens a temporary inspector for the chosen location. Show the parent, requested area, detail choices and the effect of first registration on area editing. **Cancel** leaves the project untouched. **Create Variant** registers the chosen detail once, expands the parent, selects the new child and offers **Download** separately. The first successful registration freezes the area. Existing eligibility rules still govern later detail changes.

### 2 · Explicit location creation and area editing (Option B)

Browse by default. **Add Location** opens a draft with **Save Location** and **Cancel**. An existing location shows a read-only footprint. **Edit Area** enables changes to an unfrozen area with **Save Changes** and **Cancel**. Releasing a drag or choosing Done leaves the saved footprint untouched. Eligible frozen locations retain **Adjust Area** and **Apply Area**. Locked locations offer **Duplicate**. Rename remains independent of geometry editing.

### 3 · Prompt before leaving unsaved area changes (Option A)

Keep one active area edit. If leaving would abandon changes, offer **Save** (or **Apply** for a shared adjustment), **Discard** and **Keep Editing**. Save continues only after success. Discard restores the saved area and continues. Keep Editing cancels the attempted navigation. Unchanged edits need no prompt. Resizing or hiding the inspector preserves the draft.

### 4 · Duplicate the location only (Option A)

**Duplicate Location** opens an editable draft with the original footprint, naming policy and usual next-detail suggestion. **Save Location** creates a new, unfrozen location with its own ID and no variants. **Cancel** creates nothing. Leave all attempts, prepared models, export settings, outputs, history and queue entries with the original. The user can choose **Add Variant** separately.

### 5 · Select the location itself (Option A)

Selecting a location by name or keyboard always shows its location inspector and requested footprint, regardless of the number of variants or the previously inspected child. Selecting a variant shows that variant’s inspector. The disclosure arrow only expands or collapses the branch. Reopening a project is a separate restoration decision.

### 6 · Restore the full workspace per project (Option A)

On project switch and after relaunch, restore the exact selected row, expanded and collapsed locations, map position and zoom, navigator and inspector visibility, pane widths and inspector disclosure sections. Exclude temporary filters and unsaved drafts. Preserve the live workspace when returning from Preview, Settings or Queue Manager. Restoration alone never starts a transfer, preparation, preview or export.

### 7 · Show only the selected location on the map (Option A)

Display one requested footprint for the selected location or the selected variant’s parent. An active area draft temporarily replaces that footprint. With no selection or draft, show no project boundary. Omit other location outlines and the layers control. Camera movement follows Decision 8.

### 8 · Frame each newly selected location (Option A)

When the user selects a different location or a variant under it, fit the full requested footprint once with padding in the unobscured map viewport, even if it was already visible. Preserve manual pan and zoom within the same location, on disclosure, on resize and during job updates. Back and project reopen restore the previous camera under Decision 6. **Frame Location** explicitly repeats the fit.

### 9 · Live place search and coordinate entry (Option D)

Use one map search field for addresses, neighborhoods, cities, landmarks and other named places, plus direct decimal latitude and longitude. Typing shows temporary suggestions. Only an explicit selection or valid coordinate submission moves the camera. Keep the current navigator selection, saved areas and drafts intact. Clearing the field leaves the map in place. Add Location is separate.

### 10 · Context-aware names with selectable alternatives (Option D)

The Auto menu recommends a name for the actual capture footprint and offers other supported geographic names. Prefer a landmark when it represents the area well. For a broader capture, favor a neighborhood, district, city or region. Offer coordinates as the final fallback. Users can select an alternative or type a custom name. Preserve manual names, existing saved labels, files and submitted queue entries.

### 11 · Configurable export filenames (Option D)

Settings controls automatic filename generation. Show a live preview, allow a per-export override and provide Auto to restore generation. The format owns the extension. Both immediate and queued exports use the validated filename shown at submission. Later preference changes leave submitted jobs and existing outputs untouched. Keep UUID output folders and GLB companions intact.

### 12 · Default export filename (Option A)

Use the chosen location name, variant detail, an `optimized` marker only for optimized deliveries, and the included channel tags, separated by underscores. The format supplies the extension. An example is `Millennium_Park_High_optimized_geom_vcol_uv_mat_tex.glb`. Leave project name, coordinate and area fields, and date off by default. Use the same pattern on first use and Restore Defaults.

### 13 · Optional custom variant names with visible detail (Option C)

Offer an optional name at creation and Rename after download. Auto restores a detail-based name. Distinguish automatic duplicates with numbered suffixes. Always show the actual detail in both navigator and inspector. An eligible detail change updates automatic names and preserves custom ones. Renaming leaves variant IDs, source attempts, prepared models, existing exports and submitted jobs intact. Offer variant name as an optional filename component, off by default.

### 14 · Global Activity popover (Option B)

Keep progress in the navigator and inspector. Add a workspace toolbar popover for activity across projects, including transfers, waiting jobs, preparation, exports and failures. Offer phase-specific actions, Show Source and View Export Queue. Keep Queue Manager responsible for persistent export requests, ordering, Start and Collect. Closing Activity leaves all workers running.

### 15 · Recently Completed in Activity (Option B)

Keep the ten most recent successes from the current app session across all projects. Download plus automatic preparation counts once when the models are ready. Provide Preview Model and Reveal Models for ready captures, Open and Show in Finder for exports. Clear Recent and relaunch clear only these shortcuts. Keep paused jobs and unresolved failures separate. A preparation failure explains that the download is retained and offers offline recovery.

### 16 · Activity indicator only (Option A)

Use the toolbar Activity indicator for background operation feedback. Keep Recently Completed, inline status and failure recovery available. No temporary banners, macOS notifications, notification sounds, permission requests or notification preferences. Completion leaves the current selection and keyboard focus alone.

### 17 · Keep per-variant export configuration in memory (Option A)

Follow the existing session behavior for format, channel and optimization choices. Apply the same lifetime to a manual filename draft. Switching variants preserves each draft. Relaunch resets the controls to the current defaults and automatic filename generation. Keep global filename preferences, submitted queue snapshots and saved outputs independent. No new export presets or global format defaults.

### 18 · Variant and project export inspectors with Share (Option A)

Keep the map visible. Show each variant’s files in its inspector and a permanent Exported Files item in the project navigator for all tracked deliveries, including retained outputs. Use the same file actions in both scopes. Add **Share…** using the native macOS share picker for the specific saved export. Keep the separate Exported Model viewer.

### 19 · Share the model directly or package it as ZIP (Option D)

**Share…** passes the standalone model to the native macOS share picker. For a GLB with a companion, **Share as ZIP…** packages the saved GLB and its matching `.glb.info.json` together as one temporary archive. Preserve the original filenames inside the archive. Neither action regenerates the model or adds an entry to export history.

### 20 · Individual and batch sharing, including Queue Manager (Option D)

Offer Share… and Share as ZIP… for every available GLB and USDZ, including optimized deliveries and GLBs without companions. Support multiple selections in the project-wide Exported Files inspector and checked completed results across projects in Queue Manager. Direct sharing passes the models. ZIP sharing packages the models and available GLB companions in one temporary archive with progress and Cancel. Keep Collect as a separate permanent copy operation.

### 21 · Flat batch ZIP archives (Option A)

Put all models and available GLB companions at the ZIP root, including batches spanning projects. Follow Collect’s case-insensitive collision policy, adding `_2`, `_3` and so on before the model extension and using the corresponding companion filename. Keep saved files untouched. No grouping sheet or folder hierarchy.

### 22 · Reset the Preview camera on every load (Option A)

Keep the renderer’s default framing whenever Preview publishes a scene. This includes opening or returning to Preview, switching display modes, reloading a memory budget and loading a region or part. Keep Reset View accessible. Preserve the live camera during ordinary UI updates. Map restoration and the Exported Model window’s comparison camera remain independent.

### 23 · Keep Previous and Next for Model Parts (Option A)

When the collection has multiple models, keep Entire Region and Model Parts in the Preview toolbar. Entering Model Parts starts with Part 1. Show Previous, a read-only Part N of M label and Next. Disable unavailable directions at the ends. Omit numeric entry, a searchable parts list and thumbnails.

### 24 · Omit Screenshot (Option A)

Leave viewport image capture out of both Preview and the Exported Model window. Preserve the existing GLB companion thumbnail generation and sharing of exported model files.

### 25 · Enable panning in both 3D windows (Option B)

Use the existing viewer gestures in Preview and Exported Model. Drag to orbit, Shift-drag, right-drag or middle-drag to pan, and scroll to zoom. Keep Reset View in Preview and Frame All in Exported Model. No selectable camera tool modes. Decision 22 still governs Preview reloads.

### 26 · Display modes in the Preview toolbar (Option B)

Use a segmented Textured / Solid / Wireframe control in the toolbar. Switch to a compact menu when space is tight. Keep Automatic, the manual GiB field, Reload Preview, active dimensions and Reveal Models in the collapsible inspector. Keep the Wireframe default and existing reload behavior.

### 27 · Open the Preview inspector on every entry (Option A)

Start each visit to Preview with the inspector visible, independent of the saved Project Detail layout. Users can collapse it during the visit. Display changes, part navigation and reloads keep that choice until the user leaves Preview. Remember the preferred width separately. Toggling the inspector preserves the live scene and camera. Keep attribution visible and offer Show Memory Settings for budget errors.

### 28 · Keep Wireframe as the initial Preview mode (Option A)

Start each project’s first Preview in Wireframe. Retain the chosen mode for that project across variants and subsequent visits during the session. A fresh launch starts in Wireframe again. Leave display mode out of saved workspace preferences. Keep the selected mode on a failed load and offer explicit recovery choices.

### 29 · Contextual recovery and detailed Preview memory diagnostics (Option C)

Explain why a load failed and offer only relevant actions. Include the applied budget, estimated geometry and textures, existing allocations, viewport reserve, upload headroom and measured allocation where available. Label partial estimates and unavailable values explicitly. Keep Copy Error. Leave the budget, mode, source files and export choices unchanged unless the user acts.

### 30 · Show detailed memory diagnostics only on failure (Option A)

During normal use, show the applied budget, Automatic or manual controls and Reload Preview. Only a memory-related load failure reveals the detailed breakdown from Decision 29. Clear the failure report when a new load begins. Keep ordinary input validation inline.

### 31 · Collapsible information inspector in Exported Model (Option B)

Keep the separate window, saved-file picker, Frame All and same-variant comparison camera. Show read-only delivery details in a collapsible inspector and offer Show in Finder, Share… and Share as ZIP… for the displayed export. Keep configuration, rename and deletion in Project Detail. Attribution remains visible when collapsed.

### 32 · Preserve Exported Model rendering (Option A)

Display the saved file using the existing viewer rendering path. Keep the Textured, Solid and Wireframe control exclusive to Preview. Preserve the export picker, same-variant comparison camera and read-only file inspector.

### 33 · Open the Exported Model inspector on every window opening (Option A)

Show the inspector whenever the Exported Model window opens, including after closing and reopening it. Retain the user’s visibility choice when switching files in the open window. Remember the preferred width separately from Preview. Toggling the inspector preserves the live camera and scene.

### 34 · Geographic project cards (Option C)

Keep Projects as the root and present a responsive grid of cards with static map thumbnails. Include search, sorting, New Project, activity and recovery. Keep each card usable while imagery loads or is unavailable. No table/grid switch.

### 35 · Frame the last selected location on project cards (Option A)

Show the full saved boundary of the last selected location, using the parent location for a selected variant. Ignore unsaved drafts and manual map pans or zooms. Reopening the project still restores the workspace camera under Decision 6.

### 36 · Prefer the editing location on first open (Option A)

Without a usable saved workspace selection, open the saved editing location’s summary if the active capture belongs to another location. Keep both stored references unchanged. If the capture belongs to the editing location, its variant can be selected. A valid saved workspace selection takes precedence under Decision 6.

### 37 · Native macOS controls with default styling

Use the PDF solely as a concept for organizing content and actions. Use native macOS controls with system appearance throughout. Add no custom styling. Project cards group map thumbnails and standard labels in a grid. Keep functional map overlays and 3D rendering.

## Decisions that can wait

| Topic | Recommendation | What would justify expanding scope |
|---|---|---|
| Additional project formats | Preserve exactly four existing delivery choices. Keep separate-model and experimental offline region workflows outside this redesign. | Directory delivery needs explicit packaging, identity, queue, collection, viewer, removal and validation contracts. |
| Editing while jobs run | Allow safe selection and browsing while preserving existing submission and mutation guards. | Editing B's configuration during an active export requires separating project busy gates from immutable per-variant options, with interleaving tests. |
| Queue scope | Retain one persistent export queue and separate session acquisition activity. Include Show Source. | Pause checkpoints, resume, automatic retries and new bulk removal require explicit semantics. Existing Retry and Remove Checked cover many cases. |
| Project discovery | Add filter, counts, last modification and clear failures. Retain managed library opening. | Recently opened, folder import, full disk totals and explicit relinking are separate data features. |
| Window scope | Keep one workspace and one viewer. Restore each project’s workspace across launches. | Multiple concurrent project editors require redesign of shared capture selection, path ownership, read lifetimes and conflicting edits. |

## Technical questions for the implementation team

| Uncertainty | Resolution before switching the UI |
|---|---|
| Can a nested inspector own the toolbar and yield enough width in this particular stack? | Measure real widths, focus, Back, compact sheet and keyboard access in Phase 2. Fall back to a manually managed split child if needed. |
| What happens when a dirty draft meets native Back or window close? | Prototype a path setter and defer close/quit with an isolated window coordinator if necessary. Do not ship until Save, Discard and Keep Editing work across every exit. |
| Can the queue run while automatic preparation is still pending? | Characterize the existing global and variant-specific checks with a delayed worker. Preserve existing project guards and shared preparation admission. |
| Will settings or queue access from Preview leave it blank on return? | Hiding the scene releases GPU resources. Verify re-entry explicitly before enabling those toolbar routes there. |
| Which Preview state survives a renderer replacement? | Verify same collection and part, new collection, failed upload, hidden completion and reset. Cache only camera values for verified compatible geometry. |
| Does history become costly with many projects? | Measure initial eager reads, per-record file inspection and repeated row filtering. Keep concurrency bounded. Optimize only confirmed bottlenecks. |

## Source issues to characterize independently

These are source-level observations, with no runtime reproduction claimed.

- [Export rename draft](../../MessEarthKit/MessEarthKit/Workflow/EarthExportRenameViewModel.swift) initializes the stem with `dropLast(4)` and removes only a GLB suffix in Auto. A USDZ extension is five characters including its dot. Test initial, automatic and edited stems against `EarthProjectExportRecord.renamed(to:)` for doubled dots or duplicated suffixes.
- [Export result ownership](../../MessEarthKit/MessEarthKit/Workflow/EarthProjectExportViewModel.swift) stores the most recent unrecorded file separately from `variantID`. `addToQueue` changes that ID without clearing the earlier result. A failed history write on A followed by queue submission on B deserves a targeted test. Use the result record's own ID and variant when presenting recovery.
- [Current location editor](../../MessEarthKit/MessEarthKit/Presentation/EarthProjectViewModel.swift) cancels adjustments in `changeLocation` and `selectCapture`. A new navigator that calls these methods directly risks discarding edits. Guard intent first.
- [Queue duplicate comparison](../../MessEarthKit/MessEarthKit/Storage/EarthExportQueueStore.swift) compares the entire optimization settings value for either optimized format. A previously selected USDZ texture edge may remain in memory when changing to Optimized GLB. Verify how equivalent GLB requests should be treated before normalizing any values.
- [Preview input handling](../../MessEarthKit/MessEarthKit/Workflow/EarthRegionPreviewViewModel.swift) rejects loads while manual memory is invalid. Keep an always-reachable path back to Automatic, including with the inspector collapsed. Do not present a nonresponsive part picker as a geometry error.

The lowest-risk first milestone is the selection and restoration case in [Phase 1](05-Implementation-Plan.md). Verify that browsing changes only what is highlighted and preserves both saved references and the target of any work in progress.
