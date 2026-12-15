# MessEarthKit macOS workspace review

**Planning only.** The [decision log](07-Open-Questions-and-Decisions.md) records 37 confirmed design choices for the macOS example app. Implementation requires separate approval. Keep changes to saving, rendering and output formats separately reviewable.

**Native macOS interface.** Use the 12-page design proposal (`MessEarthKit-Redesign.pdf`) only as a concept for organizing information and actions. Use native controls with standard system appearance and spacing throughout. Let the content and available space determine layout.

The most useful organizational change is giving one visible variant ownership of the inspector. A user looking at two Standard variants should be able to tell which area will download, which file will be written and which job will stop. The drawing on page 1 helps with the first two. It hides the third when a location collapses or the user moves elsewhere.

## What changes the estimate

| Finding in the checkout | Planning consequence |
|---|---|
| A project can edit location B while its saved capture belongs to A. SwiftPM tests explicitly protect this. | Introduce one visual selection. Preserve both stored references. Do not open a capture or write metadata on each arrow key. |
| Add Location and Duplicate write immediately. An ordinary saved “Draft area” autosaves. Adjust Area already has a different transaction. | Browse by default. Use explicit Save/Cancel for creation and Edit Area. Keep Apply/Cancel for eligible frozen adjustments. Duplicates start unfrozen with no variants. |
| Registration creates an offline source journal and freezes a location. Detail and area have different eligibility tests. | Configure detail in the inspector before Create Variant. Download remains separate. A duplicate detail is legal. |
| Two source transfers may run, with one preparation shared across workflows. The persistent export queue has its own admission and cancellation rules. | Keep row and inspector feedback alongside a global Activity popover for monitoring and recovery across projects. Treat export queue integration as a dependency of the inspector. |
| The project keeps history after location or variant deletion. Existing controls live under downloaded cards. | Give tracked files a project-level way back into the same inspector, even if the source row is gone. |
| Preview starts in Wireframe. Each loaded scene starts framed. A user screenshot command would need new behavior. | Move controls around the existing loader first. Preserve attribution. Omit Screenshot from both model windows. |

## Reading order

See the [Input fields and City Package migration](08-Input-Fields.md) for the current form design and expanded export scope.

1. [Current-state audit](01-Current-State-Audit.md) traces the live routes, storage and workers and compares every proposal page with the checkout.
2. [Proposed experience](02-Proposed-User-Experience.md) specifies the inspector, creation, editing, job recovery, narrow windows and keyboard use.
3. [SwiftUI architecture](03-SwiftUI-Architecture.md) assigns state, asynchronous ownership, and component interfaces.
4. [Feature parity matrix](04-Feature-Parity-Matrix.md) maps controls and conditional states to source and verification.
5. [Implementation plan](05-Implementation-Plan.md) orders small migrations, files, dependencies, exit criteria and rollback.
6. [Testing and validation](06-Testing-and-Validation.md) links current coverage to fixtures, twelve acceptance journeys and performance checks.
7. [Open questions and decisions](07-Open-Questions-and-Decisions.md) records the confirmed choices, deferred topics and technical questions for prototyping.

## Confirmed direction for variant creation

[Decision 1](07-Open-Questions-and-Decisions.md) places detail selection in a temporary inspector. A user adding High to a location with Standard can register High directly, avoiding an extra empty Standard attempt. Cancel leaves the project unchanged. Only Create Variant registers the source and freezes a previously editable area.

## Confirmed direction for area editing

[Decision 2](07-Open-Questions-and-Decisions.md) makes the saved footprint read-only during map browsing. Create a location with Save Location. Update an unfrozen footprint through Edit Area and Save Changes. Cancel discards only the current draft. Rename stays separate. [Decision 3](07-Open-Questions-and-Decisions.md) protects changed areas with Save, Discard or Keep Editing before navigating away.

## Confirmed direction for reopening projects

[Decision 6](07-Open-Questions-and-Decisions.md) restores the selected row, location expansion, map camera, pane layout and inspector sections independently for each project across launches. Exclude temporary filters and unsaved drafts. Save presentation preferences separately from project and capture data. Under [Decision 36](07-Open-Questions-and-Decisions.md), an existing project without saved workspace state opens the editing location’s summary when the active capture belongs elsewhere. Both saved references remain intact.

## Order of work

Baseline → selection and stale-result tests → responsive read-only shell with existing actions → navigator, search and location transactions → variant and download controls → export, history and Queue Manager → Preview and viewer → geographic project cards and Settings → final parity and removal. Keyboard access, data checks and measurement start in the first phase. The [phase table](05-Implementation-Plan.md) distinguishes size from risk.

Start with a two-location fixture whose editing location and selected capture disagree. Add another variant with the same title. Prove that a selection, a delayed action and an export completion all have the intended target, with **zero project record changes from browsing**. This covers the largest uncertainty before rearranging the panes.

## Evidence boundary

Reviewed the working tree based on `65761d5`, including pending credential/IP recovery and offline asset work. The PDF is an optional local reference. The plan stands alone. Current behavior is established from reachable source, tests and [storage](../APP_STORAGE.md) and [technical](../TECHNICAL_REFERENCE.md) contracts. A successful recent Debug build and a launched app were observed separately. No interactive workflow, usability timing or GPU measurement is claimed. Future behavior and sizing are proposals pending review.

Keep the example’s existing window count, navigation path, actors, public package boundary and history format. Plan optional fields for variant names in project metadata, in library settings for workspace restoration and filename preferences, and in queued requests for the exact submitted filename. Preserve existing saved requests. Do not ship regressions in wrong-target actions, edit retention, attribution, file integrity or keyboard reachability.
