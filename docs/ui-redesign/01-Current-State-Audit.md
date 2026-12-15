# Current-state audit

[Overview](00-README.md) · [Control inventory](04-Feature-Parity-Matrix.md) · [Decisions](07-Open-Questions-and-Decisions.md)

Source references below use [the app source folder](../../MessEarthKit/MessEarthKit/) as their base. Line ranges describe the reviewed working tree. The [app scheme](../../MessEarthKit/MessEarthKit.xcodeproj/xcshareddata/xcschemes/MessEarthKitExample.xcscheme) launches the macOS example with `MTL_HUD_ENABLED=1`. The HUD is a development option. The [project](../../MessEarthKit/MessEarthKit.xcodeproj/project.pbxproj) and [package](../../Package.swift) both require macOS 15.6. The project uses Swift 5 language mode, the package Swift 6 with tools 6.2.

## What the app opens

`MessEarthKitApp.swift` owns `EarthApplicationViewModel` and two unique `Window` scenes. Workspace defaults to 1440 × 900. Exported Model defaults to 1000 × 760 and has suppressed initial launch. Library replacement changes the root view identity. No document opener, multi-project WindowGroup or independent Settings scene participates.

```mermaid
flowchart LR
    App[Application] --> Root[Open library or Retry]
    Root --> Projects[Projects]
    Projects --> Detail[Project Detail]
    Detail --> Preview[Preview]
    Projects --> Settings
    Detail -->|Missing key| Settings
    Projects --> Queue[Queue Manager]
    Detail -->|Entries present| Queue
    Detail -->|View a file| Viewer[Exported Model window]
    Downloads[Session download queue] --> Gate[Shared preparation gate]
    Preview --> Gate
    Detail -->|Immediate export| Gate
    Queue -->|Queued export| Gate
```

- [EarthProjectLibraryView.swift](../../MessEarthKit/MessEarthKit/Presentation/EarthProjectLibraryView.swift) lines 34–124, 315–476 combine the main-actor library owner, retained project owners, deletion coordinator and `NavigationStack`. `EarthAppRoute` has four pushed cases. Both `.project` and `.preview` carry **project** UUIDs. Preview of a different variant calls `selectCapture` and uses a revision ticket to prevent a late push. Back changes visibility. The model viewer uses an independent `openWindow`.
- `EarthProjectStore.library()` opens recorded artifacts, sorts by descending `modifiedAt` with UUID tie break and returns failures separately. `reload()` reuses existing owners. Reloading the library and refreshing one project's artifacts have different effects. The list shows title, saved query and status, plus repair and deletion paths. A title is edited in Detail. No explicit recent-open list, arbitrary project importer, byte total or project search is wired.
- `EarthProjectDetailView.swift` lines 9–83 put a 320/360/440 pt grouped form and a minimum 400 pt map in `HSplitView`. Detail imposes 880 pt minimum width despite the outer 720 × 600 floor. `EarthProjectLocationView` expands independently, shows errors and cancellable work even when collapsed, and renders newest variants first. Only the editing location gets `EarthLocationEditorView`. `EarthProjectCaptureCard` combines detail, source status, commands, delivery controls and output lists.
- The view models are main-actor observable owners. `EarthProjectViewModel.swift` lines 72–117 build capture, preview and export services, restore the selected archive and start history loading even before Detail opens. `EarthSourceDownloadViewModel.restore` serves the active archive. The actual project transfer route is `enqueueDownload`, through the shared queue.

## The central identity problem

[EarthProjectRecord.swift](../../MessEarthKit/MessEarthKit/Storage/EarthProjectRecord.swift) requires a valid `editingLocationID` whenever locations exist and a valid `selectedCaptureID` whenever captures exist. They can belong to different branches. A parent-only visual choice cannot be saved by clearing the latter. [EarthProjectStoreTests.swift](../../MessEarthKit/MessEarthKit/Storage/Tests/EarthProjectStoreTests.swift) lines 208–271 exercise this separation.

| Operation today | Actual effect | Risk of reusing it for a list click |
|---|---|---|
| `setLocationExpanded` | Session set only. Starts with the editing location, expands new locations. | Expansion alone does not switch the editor. |
| `showLocation → changeLocation → editLocation` | Cancels adjustment, flushes pending edits, writes editing ID, adopts editor and issues map focus. | A click can discard an adjustment and move a manually panned map. |
| `selectCapture → store.selectCapture` | Cancels adjustment, opens and validates artifacts, persists selected ID, clears preview and adopts project data. | Can fail, block on work or select a child whose parent differs from the editor. |
| `recordCapture` | Selects a new variant. Its original attempt UUID seeds the stable variant UUID. | Detail and area changes later replace current attempt IDs. |
| `refreshAfterExport → apply(opened:)` | Reopens the project and may adopt the editor. | A worker finishing must never change the visible target. |
| `deleteCapture / deleteLocation` | Repair stored pointers with last remaining records where necessary. History survives. | Highlighting the saved fallback can unexpectedly target an unrelated sibling. |

## Map, names and area ownership

[EarthProjectMapView.swift](../../MessEarthKit/MessEarthKit/Presentation/EarthProjectMapView.swift) uses SwiftUI Map and MapReader with flat elevation, pan/zoom, compass, scale, marker and polygon. The camera lives in view state. Continuous changes refresh projected handles and `project.mapCenter`. An initial or new `mapFocus` sets a region with bounded 1.5× spans. Project initialization prefers saved search origin to editing center and uses a 1 km focus default. Full camera restoration across reconstruction is unproven. A fixed header even reserves space for an absent error.

`EarthAddressField` wraps NSTextField to keep left alignment and live text selection. `setAddress` queues a save and clears the cached result. `EarthProjectCaptureService.search` checks saved text, reuses matching results or calls `EarthLocationLookup` for exactly one address. It records the result with a stale-query check. Searching changes project metadata without creating a location. Panning only updates the browsing center.

[EarthProjectStore.swift](../../MessEarthKit/MessEarthKit/Storage/EarthProjectStore.swift) lines 143–318 implement automatic city lookup, rename with expected name and center, editor writes, search, add, copy and registration. `addLocation` immediately appends and selects a 200 × 200 m location after resolving a city unless given a custom name. `EarthLocationName` displays city, two-decimal coordinates and rounded square meters when valid. A custom string replaces automatic naming. `EarthCityLookup` branches between MapKit on macOS 26+ and Core Location earlier. Failed lookups produce errors.

`copyLocation` immediately creates an unfrozen record with fresh ID and date. It copies the area, the next detail seed, and automatic city or a custom display name plus “ Copy” truncated to 100 characters. Its optional capture-specific overload can seed the variant's detail and request area. The current row uses the location form. No variants, attempts, preparations, files, history or queue rows are copied.

`EarthLocationArea` stores strings, including partially entered dimensions. Request creation parses Double values, mapping Height to geographic depth. The [SDK request](../../Sources/MessEarthKit/API/EarthSourceArchive.swift) requires finite positive values within one circumference for width and half for depth. `EarthMapAreaGeometry` has tighter drawing constraints, latitude inside ±85°, less than half a world across and at least 1 m for a drawn side. It preserves ellipsoid height and handles wrapped longitude. `EarthMapAreaEditing` validates the original ID and area, previews a move, eight-handle resize or draw, and returns one value on release. Escape cancels a drag. Done ends interaction. Ordinary edits autosave through `pendingLocations`. An adjustment holds changes until Apply.

### Lock and detail tests

| Question | Source answer |
|---|---|
| When does an area freeze? | At first registration, before any tile request. `frozenAt` survives deletion of the last child. A frozen empty location has no adjustment candidate. |
| Is adjustment possible after partial transfer? | Yes if all surviving variants qualify. Project must be idle, without another adjustment or active job at that location. There must be at least one variant. Each needs no preparation and no downloaded current or prior archive. All requests and journals must validate. Missing or unchecked evidence cannot authorize edits. |
| What does Apply change? | `adjustableLocation` and `applyAreaAdjustment` recheck name, area, variants and archives including after suspension. A changed area creates new paused sources for every pending child, retains previous attempts and stable IDs, resolves moved automatic names and commits the references together. Same area is a no-op. Prior partial files remain attached to the earlier geometry. |
| Can detail change? | `captureStatus` lines 481–502 requires no preparation and every attempt unstarted, meaning paused with zero requests, zero payloads and no interruption. The project also checks busy, adjustment and active variant work. `changeVariantDetail` retains the old source and stable variant ID. |
| Are existing exports a lock test? | No export-list test exists. Completed downloads and preparations already lock the relevant child. Deletion can leave historical deliveries. Never infer permission from an empty export list. |
| How are variants added? | `EarthConfirmedSelection` uses `variantDetail ?? variants.last?.detail ?? .standard`. `start(selection:)` creates a paused archive and registers it offline. The detail picker follows creation. Equal detail values are allowed. Preview, Standard and High request 16, 4 and 1 m maximum geometric error. Title derives from detail. No variant rename or clone action exists. |

## Work, status and delivery

[EarthProjectViewModel.swift](../../MessEarthKit/MessEarthKit/Presentation/EarthProjectViewModel.swift) lines 246–275, 408–457 and 660–800 distinguish foreground operations, asynchronous downloads, preview and export. `isBusy` includes the project phase, preview loading, export work and map drag. It excludes the independent download queue. A location with active download work blocks edits there. Other locations can remain usable. Library `canStartWork` additionally blocks deletion in progress, relocation, queue runs, collection and collection folder choice. `canRunExportQueue` checks project busy and history reads, without globally requiring the download queue to be empty. Individual workers still recheck target availability.

- `EarthDownloadQueue` runs at most two transfers, starts offline preparation automatically and queues one preparation at a time. `EarthModelPreparationService` also uses the shared `EarthPreparationGate` across paths. Generation, project, variant, source and revision checks prevent stale results. Pausing waits for worker settlement. Cancellation after source publication can leave a fully usable download.
- `EarthProjectCaptureStatus.title` is a journal summary. In an existing status snapshot, a missing archive means Unavailable. Complete is Downloaded. Otherwise it chooses Not downloaded or Paused by request count. Interruption text is independent. `EarthOpenedProject.status` can instead be Draft, Downloaded, Preparation incomplete or Ready for a ready preparation. `captureStatus` gives active work and errors priority. Inactive cards may say Downloaded for a prepared variant. Queue Complete also displays Ready. None of these proves a GPU scene is resident.
- `EarthProjectExportViewModel` already stores per-variant in-memory choices and captures settings before awaiting saves. A single project owns active export status and any unrecorded result. `EarthProjectExportService` opens an explicit variant, prepares offline if required, validates a queued snapshot if present, preflights the chosen codec, rechecks source and name, publishes and appends history. `exports()` reads size and available file metadata per output. See the [matrix](04-Feature-Parity-Matrix.md) for all options.
- `EarthExportQueue` persists checked requests and phases. START snapshots IDs and rechecks membership before each entry. Successful history publication wins cancellation. A history failure after publication can leave a collectible unrecorded result. Relaunch reconciles running entries against exact export UUIDs and never starts work. COLLECT copies and verifies a batch. Queue removal leaves history unchanged.
- `EarthProjectExportRecord` stores provenance and texture inclusion. The extension identifies the container. Full channel and optimized details come from file metadata where available. An old file, missing companion or failed read can limit Details. `exports(for:)` filters by variant under a downloaded card. This can strand tracked outputs when a child is removed or its journal fails.

## Rendering and lifecycle

[EarthRegionPreviewViewModel.swift](../../MessEarthKit/MessEarthKit/Workflow/EarthRegionPreviewViewModel.swift) retains Wireframe by default, Automatic memory and a manual field initialized to 1 GiB. Display changes call `show`. Memory changes update the next load's limit. Return or Reload forces a load. Any other subsequent load can consume the new limit. Identical visible loads are skipped. Part offset is retained for the same requested collection, including across `clear()`. Choosing Model Parts explicitly starts at offset 0. There is no per-variant camera map.

`EarthRegionPreviewService` verifies the **current** saved capture and preparation repeatedly. `EarthRegionPreviewLoader` requires a ready, full-source collection even for one part. It pages 128 records, checks and uploads in separate passes, one decoded model at a time. Geometry buffers count in all modes. Solid and Wireframe skip preview image upload. Textured uses material filtering, mip chains and sampler settings. See [memory and resource rules](03-SwiftUI-Architecture.md).

`EarthRegionPreviewView` keys the NSView by renderer identity. `EarthMetalView` draws on demand. Source publish resets the camera. The separate viewer reuses comparison camera within a project/variant, enables pan, and decodes the selected file under read protection. Hiding source Preview releases its scene and suppresses hidden publication, without automatically cancelling all worker activity. Viewer replacement cancels and awaits the prior read. Neither scene exposes a user screenshot. `EarthGLBThumbnailRenderer` creates an export companion image.

## Proposal page check

| Pages | Keep | Correct or extend |
|---|---|---|
| 1–2 | Map, pinned target, short file rows and nearby lock explanation | Make Add Variant visible. Avoid two selected rows. Retain collapsed activity, errors and stop actions. Usability costs remain hypotheses. |
| 3 | Existing route responsibilities | Queue and Settings have conditional entry points. Show Source and precise camera return need work. |
| 4 | Explicit creation drafts | Address is already saved. Draft creation and cancel require store work. Adjust applies to the shared location. |
| 5 | Phase-specific actions | The illustrated 62% lacks a denominator. Include auto-preparation, IP recovery and a stopping state. |
| 6–7 | Compact viewport controls and budget recovery | Axis order is X width, Y height, Z depth. The example swaps the last two labels. Retain the Wireframe default and omit the proposed Screenshot control. |
| 8 | Separate submission from history | Preserve four choices, conditional optimization, unrecorded files, companion handling and checked collection. |
| 9–10 | Resizable panes and keyboard fallback | Replace Detail's width floor. Prototype existing split plus inspector inside the stack. Mac sheet fallback needs explicit presentation. |
| 11–12 | Stable targets and staged migration | Reuse existing job ownership. Prove identity and history access before switching layouts. Include queues, Settings and recovery in parity gates. |

## Scope and performance evidence

Reachability matters. `EarthWorkspaceViewModel` and the views for individual model selection, separate model delivery, cost, custom detail, local import and manual preparation have code but no route from the current scenes. Shared helpers still have live callers. The working tree's `EarthAssetExporter.swift` is an experimental SDK directory delivery without a project format, history type, queue entry or viewer. See [scope decisions](07-Open-Questions-and-Decisions.md).

Confirmed work includes eager history reads for retained owners, whole-project status reads including prior journals, repeated flattening of `locations` through `captures` and per-row history filtering, continuous camera conversion and two rendering passes. The existing metadata actors keep heavy file work away from view bodies. No measured bottleneck, leak or frame-rate regression is established. Test these paths before adding caching or concurrency. [Validation](06-Testing-and-Validation.md) covers the evidence still needed.
