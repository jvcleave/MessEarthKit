# Proposed user experience

[Overview](00-README.md) · [Verified behavior](01-Current-State-Audit.md) · [Control-by-control requirements](04-Feature-Parity-Matrix.md)

These are proposed interactions. “Keep” means preserve the behavior described in the audit. The main design test is whether a person can name the target of the next action before clicking.

## Native macOS controls

Use standard macOS toolbars, sidebars, inspectors, forms, menus and dialogs. Let the system draw controls, selection, focus and status indicators. Group related actions with native sections and layout. The PDF suggests where information belongs. Its colors, dimensions and decorative details carry no design requirements.

## Projects and global navigation

Keep Projects as the root. Show a searchable, adaptive grid of project cards with a Sort menu, initially ordered by most recently modified. Offer New Project in the toolbar and empty state. Each card is a grid cell with a static geographic thumbnail and standard labels for the title, location and variant counts, modification date when current and a concise activity or error label. Keep the last saved query accessible in card details. Open by clicking a card or pressing Return with focus on it. Use arrow keys to move focus and preserve it by project ID when columns reflow. Put Rename and confirmed Delete in the card menu. Retain the title editor in Detail and reuse its save owner.

Frame the entire saved boundary of the last selected location in the thumbnail. A selected variant uses its parent location. Panning or zooming in the workspace leaves the thumbnail unchanged.

Reserve a consistent image area while the thumbnail loads. Use a neutral map symbol and “No locations yet” for an empty project or “Map unavailable” when imagery fails. Never substitute an unrelated map. Opening a project must remain available without imagery. Preserve map attribution. Expose the project identity, counts and status to VoiceOver independently of the image. Describe this as Last modified. Recently opened would need separate tracking. Defer storage totals until a cancellable, bounded accounting operation is justified.

Separate “No projects”, “No matches”, opening, storage unavailable and failures for specific IDs. Preserve Retry, Reload Projects, Clear Filter and the existing confirmed deletion of an identified failed project. Never turn a failed read into a new empty project. Distinguish an unavailable storage volume from damaged project metadata. Offer reconnect and retry guidance without adopting a different folder.

In the workspace toolbar put Back, project title, pane toggles, Activity, Queue Manager with pending count or running status, and Settings. Keep current route context on Back. Use the same commands from Projects and Detail. If exposed from Preview, first prove re-entry reloads a released scene for the correct capture. Avoid stacking duplicate destinations. The viewer remains an independent, reusable window.

## Project Detail

### Reopening a project

Restore each project’s last selected row, location expansion, map position and zoom, preferred pane widths and visibility, and inspector disclosure sections. Restore the location summary if that was the last selection, even with a previously active variant. A manually panned view can leave the footprint offscreen. Preserve the saved camera and offer Frame Location. Fit a selected footprint on reopen only if no usable camera exists.

When an existing project has no usable workspace selection, start at its saved editing location. If the active capture belongs elsewhere, show the editing location’s summary and boundary. Keep both saved references unchanged. A later valid workspace selection takes precedence.

Return from Preview, Settings or Queue Manager to the live workspace. When reopening a project, clear temporary filters and exclude unsaved drafts. Adapt panes to the available window width while retaining preferred sizes for a larger window. Restoration opens no model and starts no jobs.

### Workspace controls

| Region | Contents and behavior |
|---|---|
| Navigator | Project title and edit affordance, Filter Locations, single-selection list with independent disclosure, Add Location pinned below. Include project file history access even with zero locations. |
| Location row | Full name on focus and help, footprint area or dimensions when valid, count, active/error summary, disclosure and a visible plus labeled Add Variant to [location]. Context menu offers Frame Location, Rename, Auto, Duplicate, eligible Edit Area or Adjust Area, Add Variant and Delete. |
| Child row | Variant name, actual detail, state text plus symbol and compact progress. A name like High (2) already shows the detail. For a custom name, show the detail alongside or below it. Menu offers Rename, Preview Model, Add Variant to [parent], available folder actions and Delete. The parent's disclosure can remain open without a second selection highlight. |
| Map | One full-height Map with compact place and coordinate field, submit action, Frame Location, zoom controls, scale and compass. Contextual Draw Area and Done appear during edits. Reserve clear space for legal labels, scale and map credits. Show handles only in an active area edit. Use a standard lock symbol and a concise explanation of intersecting edge tiles. |
| Inspector | Header stays above the scroll area with location, variant and disambiguator. Group summary, primary action, delivery settings and saved files. Keep a separate project message area for unsaved changes, Retry Save, Refresh Project, project progress and errors. |
| Activity | Collapsed parents expose an activity button listing affected children and applicable stop actions. A global Activity popover exposes hidden, filtered and other-project jobs. Show exact project, location and variant before acting. Keep Export Queue distinct. |

**Map boundaries.** Show only the selected location’s requested footprint. A selected variant uses its parent’s footprint. While creating, duplicating or editing an area, show only the draft. Cancel restores the previous selection’s outline. With no selection or draft, leave the map free of project boundaries.

Selecting a location always shows its summary, even with a single variant or a previously selected child. The disclosure arrow changes expansion only. Selecting a child reveals and expands its parent and displays the shared footprint. When a user selects a different location, directly or through one of its variants, fit its whole requested rectangle once with padding, even if already in view. Use the visible map bounds after accounting for panes and overlays. Preserve pan and zoom between a parent and its variants, on disclosure, resize, job updates and Back. Project restoration takes precedence over automatic framing. Frame Location repeats the fit on demand. Search and location creation have their own camera actions.

Filtering narrows saved rows locally, matching location and child names with context. Filtering preserves selection and drafts. Show “Selection hidden” with Reveal to clear the filter and expand the parent. Collapsing a selected branch retains the target in the inspector. Expanding via keyboard restores the visible path. A contextual action targets its clicked row. If it must change selection, resolve edits first. Never use a default first child.

### Inspector states

Apply active edit state first. For a variant, combine source, processing, preview and output sections independently. An export error must leave earlier deliveries accessible.

| Selection or activity | Primary content | Commands and safeguards |
|---|---|---|
| Nothing selected | Project summary, recently saved search, start guidance | Search, Add Location once a center exists, project files. No implicit variant commands. |
| New or copied location | Unsaved marker, editable name, Auto, center and dimensions, area and inline errors | Draw, move, resize, Save Location, Cancel. Disable Save during lookup, validation error or commit. |
| Existing unfrozen | Read-only footprint, requested dimensions and saved status | Edit Area, Rename, Auto, Duplicate, Add Variant. Show incomplete values and prevent registration until valid. |
| Editing an unfrozen area | Editable center, width and depth, draft outline and validation | Draw, move, resize, Save Changes or Cancel. Keep the saved footprint intact until Save succeeds. |
| Frozen, all children adjustable | Read-only footprint with eligibility explanation, Variants list | Adjust Area opens one shared edit with Apply Area and Cancel Adjustment. Show how many attempts change. |
| Frozen, locked or checking | Explain active work, completed child, earlier completion, preparation, missing journal, checking or retained freeze after deletion | Frame Location and Duplicate where allowed. Retain Rename and Add Variant when independently eligible. Refresh if eligibility cannot be read. |
| Any saved location | Variants section with all children, statuses and Add Variant | Selecting a child opens its inspector. Empty section explains how to add the first one. |
| New variant draft | Parent, footprint, optional variant name, detail choices and first-registration lock explanation | Create Variant or Cancel. Keep choices transient. |
| Registering | Parent and chosen detail, “Creating variant…” | Suppress repeated clicks. On failure retain the choices and explain how to recover. On success reveal the new child and offer Download. |
| Checking or unavailable source | Checking files or exact file error | Refresh Project, Copy Error and tracked files. Do not start a replacement download for a missing archive. |
| Not downloaded | Detail, requested bounds and key status | Download or Open Settings. Permit changing detail only while eligible. |
| Waiting / transferring | Position as a phase, or file and byte counts | Remove from Queue while queued. Pause Download during transfer. Show Stopping until settled. |
| Interrupted or failed transfer | Recorded counts, reason, details and retained checkpoints | Resume Download or Download by journal request count. Offer qualified IP recovery. On storage failure explain space and access checks before retry. |
| Downloaded, waiting for preparation / preparing | Source complete, waiting or inspection/writing counts | Cancel Preparation preserves source. Gate Preview and delivery until the active job settles. |
| Downloaded, no usable preparation | Downloaded summary and any preparation failure | Preview Model and either export path can prepare offline. Avoid telling the user to download again. |
| Ready preparation / preview loading | Prepared when verified, separate Preview progress | Preview Model or Cancel Preview, Reveal Models, export. Rendering can still exceed the device budget. |
| Exporting | Submitted variant, format, checking/writing or preparation progress | Cancel Export for an immediate job. For queue-owned work label the effect as Stop Queue and offer View Queue. |
| Export complete | Newest file and any companion warning | Open, Show in Finder, Details, Rename or Delete. Keep configuration separate. |
| Export failed / history failed | Distinguish validation, writing, saved but unrecorded, history read and management failures | Retry at the correct layer, Show Unrecorded File in Finder, Reload Export History or queue Retry. Do not duplicate a published file automatically. |

### Search, create, edit and duplicate

1. **Search places or coordinates** shows live suggestions for addresses, cities, neighborhoods, buildings, parks and landmarks. Use arrows and Return to choose or Escape to dismiss. Distinguish similar results with locality and region. Show choices for ambiguous results. Accept decimal latitude, longitude pairs locally. Only a chosen result or valid coordinate submission moves the map. Typing, clearing, invalid input, no results and cancelled requests leave the camera alone. Preserve the navigator selection and any draft. Keep Filter Locations separate. Frame Location returns to the selected footprint.
2. Add Location takes a snapshot of the current center. Give the draft a 200 × 200 m outline and focus Name. Suggest a name for the actual draft center using the naming rules below. Editing manually cancels late suggestions. Auto reinstates lookup. If lookup fails, show the reason and offer Retry, Use Coordinates or a custom name. A later pan changes the view only. Offer Use Map Center during a draft as an explicit edit.
3. Draw between corners, drag the box or handles, or edit latitude, longitude, width and north–south depth numerically. Preserve full precision outside display formatting. Validate with the existing request and map rules. Accept locale-aware entry through a tested conversion to canonical persisted strings. Keep the last valid outline visibly marked when the text is invalid. Do not round-trip formatted area labels into coordinates.
4. For an existing unfrozen location, choose **Edit Area** to enable numeric changes and map handles. Dragging within the footprint while browsing pans the map. During editing, releasing a drag updates only the draft. Done leaves drawing mode. **Save Location** inserts a new record and selects it. **Save Changes** updates the existing location in place. Cancel restores the saved outline or discards a new draft. On failure retain the input and offer retry. After save, fit the area and invite Add Variant. Rename remains separate from area editing.
5. Duplicate starts with the source location's area, next detail and established naming policy. Resolve automatic naming again if the center moves. Save Location selects an independent, unfrozen location with an empty Variants section and Add Variant. The suggested detail only preselects a choice in a later New Variant inspector. No source files, models, export choices, deliveries, history or queued work carry over. Cancel creates nothing. Shared Adjust Area instead warns that every eligible child gets a fresh attempt and previous partial downloads stay attached to the old requests. If eligibility changes, reject Apply and show the current blocker.
6. Keep one active area edit. If selection, Back, project switch, Show Source, refresh, deletion, storage relocation, window close or normal quit would abandon changed inputs, pause the action and name the location in a native confirmation. **Save** (or **Apply** for a shared adjustment) continues after a successful write. **Discard** drops the draft and continues. **Keep Editing** or Escape cancels the pending action. Revalidate the destination before continuing. On a failed save, keep the draft and selection visible with the error.
7. Skip the prompt for unchanged edits, including edits reverted to their starting values. Preserve drafts without prompting on resize, inspector collapse or compact sheet dismissal. Cancelling a drag restores its pre-drag value. Project title and address autosaves retain their own Retry Save behavior.

### Context-aware automatic names

The **Auto** menu beside Name in location creation and Rename marks the recommended choice, lists distinct alternatives supported by the lookup, and offers coordinates last. The user can accept the recommendation, select an alternative or type a custom name. Preview the actual title before saving. Keep the full geographic center independent of display rounding.

Prefer a recognizable landmark when it meaningfully identifies the capture, then a neighborhood or named area, town or city, county or broader local region, and finally decimal coordinates. Show locality as secondary text when helpful. Illustrative titles include **Millennium Park**, **West Loop** and **Cook County**. Keep dimensions, area and precise coordinates in the inspector. Distinguish repeated labels with secondary information.

A chosen landmark is a strong suggestion when the capture still focuses on it. For several blocks containing unrelated landmarks, favor the neighborhood or district around the center. Never infer a landmark from proximity alone. Reevaluate automatic suggestions after drawing, moving or resizing the area. Panning the map alone leaves the name intact. Preserve manual names and avoid changing saved names on reopen.

### Variant creation and distinction

Use the location row plus, location inspector button, location context menu and **Add Variant to [location]** in each child inspector. Each opens the same **New Variant** inspector with the intended parent, requested area and a temporary detail choice. Start with the current suggested detail. Explain that creating the first variant locks direct area editing. If the chosen level already exists, indicate this inline and retain the ability to add it.

**Cancel** restores the prior presentation without writing project data or creating an archive. **Create Variant** revalidates the parent and area, then registers one paused source at the chosen detail. After success expand the parent, clear a hiding filter, scroll to the new child, select it and offer Download. Keep the detail picker editable while existing rules permit.

**Preview (16 m)** is coarser, **Standard (4 m)** is the default for a new location and **High (1 m)** can cost more requests, space and memory. These geometric error thresholds cannot guarantee a particular resolution. Include **Preview Model** as a verb only for downloaded data. Offer Rename and Auto in the inspector, including for downloaded variants. Always show the actual detail alongside a custom name. Label unnamed duplicates Standard, Standard (2), Standard (3) and so on. A permitted detail change updates automatic names and keeps custom ones. Use creation time and a short ID if labels still collide in the list, confirmations or job feedback. Avoid an extra setup sheet or automatic download.

### Global Activity popover

Open Activity from the workspace toolbar without navigating away from the current screen. Include jobs across projects even when the source row is collapsed or filtered. Show project, location, variant name, detail and current phase. Keep phase feedback in the navigator and inspector. Show an idle icon, a count of running operations, a paused indicator when appropriate and an accessible count of issues needing attention. Distinguish waiting work from the running count. Update the Activity indicator silently when jobs finish or fail. Keep recovery visible in Activity and the relevant inspector. Never open the popover automatically, move focus, display a banner or request notification permission. Preserve accessible status descriptions.

- Offer Remove from Queue for waiting downloads, Pause Download for active transfers and Cancel Preparation for offline preparation. Disable repeat actions while stopping.
- Distinguish Cancel Export for an immediate job from Stop Queue for an active queued export. Open View Export Queue for checked membership, ordering, runs and collection.
- Show available recovery for paused or failed jobs. Show Source reveals the exact variant after resolving any unsaved edit. If the source no longer exists, explain why navigation is unavailable.
- Dismissing the popover returns focus to Activity. It leaves selection, map position and running jobs untouched.

### Recently Completed

Below current work and issues, show up to ten successful operations across projects, newest first, with project, location, variant, result and relative completion time. Offer **Preview Model** and **Reveal Models** for ready captures, **Open** and **Show in Finder** for saved exports. Resolve renamed files by export ID. Explain unavailable actions for missing results. Completed items do not increase the running count.

Treat a download and its automatic preparation as one operation. Report success once models are ready. If preparation fails, retain the download and show offline recovery under issues. Keep paused work available for Resume. Remove settled cancellations from active work. **Clear Recent** and relaunch remove only the temporary list. Preserve files, project history, queue records and unresolved recovery actions.

### Download feedback

Show indeterminate transfer progress plus real downloaded files and bytes. Keep inspection counts separate from model writing counts. The SDK exposes requests and visited tiles, but neither is a known total. Omit transfer percentage, estimated total size, throughput and time remaining in the first release. An estimate would need a separate, labeled data source. Keep controls available after changing selection. On restart restore journal facts and explicit Resume. Include Copy Error and the existing restriction sheet only for matching errors. A stopped job must release its slot before a replacement starts.

### Delivery and files

- Show Format, conditional optimization, channels, then **Export [format] Now** and **Add to Queue**. Show an editable filename stem, format-controlled extension, Auto and the managed destination. Preview the exact filename before submission. Update automatic names as options change. Preserve each variant’s manual stem until Auto is chosen or the session ends. On relaunch reset export controls to their existing defaults and generate names from the saved global filename preferences. Submitted queue entries retain their names and options. Surface invalid names inline and block submission until corrected. Reflect active flags before submission. Confirm queue membership with the captured path, format and View Queue. Distinguish saving the queue from successful persistence.
- Standard GLB and USDZ preserve the current delivery policy. Optimized GLB and Optimized USDZ expose target triangles from 5% through 100% by 5%, default 50%, and maximum geometry error in meters, default 0.1. Validate finite nonnegative error through the appropriate profile. Only Optimized USDZ offers Original size, 8192, 4096, 2048 or 1024 px. Explain that borders and error limits can preserve additional triangles. Resizing can change appearance. Keep options reversible and sources immutable.
- Default GLB with vertex colors off and UVs, materials and textures on. Textures enables UVs and materials. Disabling either clears textures. Vertex colors are independent. Positions, indices, placement and attribution remain. Keep generated normals omitted. Validate at submission, surface preflight issues and leave configuration visible.
- Show newest first, three recent rows and **Show All** with name/type filtering in the same inspector. Offer **View All Project Exports** and a permanent **Exported Files** item with count in the navigator footer. Both open the project-wide inspector while keeping the map visible. This works without a selected variant. It uses recorded location, detail and variant ID, including retained files whose source no longer exists. Returning restores selection. Use a lazy list and measure before adding paging.
- Each row shows name, known format, size or unavailable state, Open and an actions menu. Details provides selectable full name, date, source identity, verified channels, measured triangle counts and error when available. Missing metadata is unknown. A missing or moved file stays tracked. Recheck availability, offer history reload, removal with confirmation or a separate new export when a valid source exists. Never search the disk or silently relink. A viewer limitation must leave Finder available.
- Offer **Open**, **Share…**, **Show in Finder**, **Show Details**, **Rename…** and **Delete…** in both file lists. Share opens the native macOS picker for the selected saved GLB or USDZ, including optimized formats. Show the actual filename. Users select a destination explicitly. Disable sharing when the file is unavailable. A missing source variant or a viewer memory limit alone does not prevent sharing a valid output. Cancelling leaves the inspector, selection and file intact. Report failures inline. Share… sends the standalone model. The model itself can contain geographic metadata.
- Offer **Share as ZIP…** for every available model in both lists. Package the saved model and its optional GLB companion if present. For one model, use its stem for the ZIP name. Make the included files clear, including any companion with location and model information.
- Allow multiple selections in the project-wide Exported Files inspector, independent of navigator selection. Show the selected count and total size when known. **Share…** hands the selected models to the native picker. **Share as ZIP…** prepares one temporary archive with all selected models and available GLB companions. Keep all files at the archive root. For duplicate names, use matching suffixes such as `Park_2.glb` and `Park_2.glb.info.json`. Show progress and Cancel before opening the picker. Report missing or changed inputs and storage failures inline. Never silently omit an expected file.
- Rename with Auto preserves extension, identity and optional GLB companion. Reject collisions, invalid characters and oversized names. Confirm Delete with filename and the scope of Trash. Explain that removing a queue entry, deleting a file, deleting a variant and deleting the entire project have different effects.

## Preview and Exported Model

Keep project, location, variant and Back above the largest practical viewport. Offer Entire Region / Model Parts only for multiple parts. Entering Model Parts starts at Part 1. Keep Previous, a read-only Part N of M label and Next in the toolbar. Disable Previous on the first part and Next on the last. Keep Reset View available when loaded. Show the same hint in both 3D windows, “Drag to orbit · Shift-drag, right-drag or middle-drag to pan · Scroll to zoom”. Keep help and selectable attribution visible even with the inspector hidden. Preserve optimized appearance notices.

Place **Textured / Solid / Wireframe** in a segmented toolbar control next to the region selector. At narrow widths, use a compact menu showing the active mode. Keep Display accessible with the inspector closed. Start each project in Wireframe. Retain its selected display mode when revisiting Preview or changing variants during the same session. Relaunch resets the starting mode to Wireframe. Changing the mode reloads the scene. Changing toolbar layout preserves the loaded scene and camera.

Open the Preview inspector on every entry, even if it was collapsed on the previous visit. Remember its preferred width independently of Project Detail. Respect a temporary collapse through display changes, part changes and reloads. Back restores the previous Project Detail layout. Offer **Show Memory Settings** on memory errors.

The Preview inspector contains memory, Reload Preview, active bounds and Reveal Models including single-part collections. If invalid memory input blocks a display change while the inspector is closed, show a visible explanation and an action to reopen the memory controls. Automatic is initial memory each launch. Turning it off shows GiB entry with inline validation. Mark changes “Applies on next load”, including display or part changes. Return and Reload force the load. Use separate labels for region and part. X is east–west width, Y is vertical height and Z is north–south depth. The map's requested rectangle is independent.

Keep cancellation, Refresh Preview for source or preparation recovery and actionable budget errors in the viewport. Offer Try Wireframe or Try Solid when skipping textures could help a Textured load, and View Model Parts when a whole region has multiple parts. Avoid promising a mode change can solve geometry pressure. Include Show Memory Settings and Copy Error. Explain that downloaded and prepared files remain safe and an eligible export can still proceed. Never reduce export quality or switch profiles silently. Each successful scene load fits the active region or part, including display changes, explicit reloads and returning to Preview. Toggling the inspector leaves the live camera alone. Omit Screenshot from both model windows.

**Preview memory details.** During normal use, show the applied budget separately from pending edits, with no diagnostic disclosure. Only a memory-related load failure reveals the breakdown. Clear it on the next load. Report estimated geometry and textures, existing GPU allocations at load start, viewport reserve and largest-part upload allowance. Label measured app GPU allocation separately from estimates. If checking stops early, show how many parts contributed, label the figures partial and leave the full requirement unknown. Do not extrapolate or present an overflow as a real byte count. Distinguish invalid input, budget rejection and Metal allocation failures.

### Exported Model window

Show the saved file with its available appearance using the existing rendering behavior. Keep display modes exclusive to Preview.

Use a compact toolbar with the saved-file picker, Frame All and inspector toggle. Open the inspector whenever the window opens. Keep its current visibility when switching files in that window. Restore the preferred width independently of Preview. Toggling the inspector leaves the model and camera unchanged. The collapsible, read-only inspector shows filename, format, size, vertex and triangle counts. Include recorded location and variant identity, origin, actual model dimensions, delivered channels, source and result triangle counts, reduction and measured geometry error when verified. Mark unknown values clearly. Keep attribution visible when the inspector is closed. Offer Show in Finder, Share… and Share as ZIP… for the selected file. Leave rename, deletion and export configuration in Project Detail.

Give Exported Model the same visual hierarchy, help placement, keyboard camera equivalents and attribution. Preserve the actual-file picker, format, size, vertex/triangle summary, Frame All, orbit, scroll, Shift/right/other drag pan, cancel and retry. Retain camera comparison within the same variant. Keep viewer choices and resource limits independent of Preview. Closing it returns focus to the invoking file when possible.

## Queue Manager and Settings

Use a flexible list with checkboxes, project / location / detail, duplicate disambiguator, format, settings summary, phase, active counts, result name and error text. Keep Start Checked, Cancel, Collect Checked, Share…, Share as ZIP…, select/deselect all, Remove Checked, up/down, individual remove, failed/cancelled Retry, Finder and collection reveal. During a run, lock active membership and order. Pending items can still be unchecked or removed. Label Cancel as stopping the batch or collection. Show Source validates current IDs before routing. A missing source disables this action with an explanation while any valid result stays available. For sharing, count only checked completed results. Disable the actions when none qualify. Recheck availability before handoff and identify any missing results so the user can adjust the selection. Preserve checked states and queue order. Collect still creates a permanent folder. Queue retry returns to pending. No pause/resume or new bulk deletion in this scope.

Add **Export Filenames** to Settings with a live example and Restore Defaults. Offer location name, optional variant name, project name, coordinates, requested area, detail, optimization indicator, channel tags, date and a separator choice. Default to location name, detail, the optimization marker for optimized files and included channel tags, separated by underscores. A standard geometry-only file could be `Millennium_Park_Standard_geom.glb`. Restore Defaults reinstates this pattern. Changing preferences affects automatic drafts and future exports. Existing files, manual edits and queued filenames stay unchanged.

Keep grouped Settings sections for Storage, API key, Network & IP Restrictions, and Request history. Show move readiness, progress, cancellation and prior-folder cleanup, secure entry and explicit Keychain save, on-demand network lookup and copy controls, validated optional console link with reset, and local usage counts with disclosure. Explain the lookup provider and limitations before contact. Confirm Clear Counter as local-only. Keep settings read and save recovery distinct. Export drafts, preview budgets and project identities stay out of global preferences.

## Layout and accessibility

Proposed measurements in points, to verify against real controls. Use available content width after chrome and dividers. Preserve the 720 × 600 outer minimum only after every affected view works there.

| Pane | Minimum | Ideal | Maximum |
|---|---:|---:|---:|
| Navigator | 200 | 240 | 320 |
| Map | 400 in constrained layouts | 520 or more | remaining width |
| Inspector | 280 | 320 | 420 |

At about 1100 and above show both sides when they fit. At 800–1099 collapse the inspector first, swapping the navigator out if opening it would crowd the map. At 720–799 use a Locations chooser and explicit inspector sheet, one at a time. Dismiss the sheet for drawing, retaining the draft and an Edit Details action on the map. Avoid opening a second sheet over the first. Restore preferred visibility on widening. Apply the same width checks in full screen and stack queue and optimization controls when needed.

Follow Apple's [sidebar guidance](https://developer.apple.com/design/human-interface-guidelines/sidebars) and [layout guidance](https://developer.apple.com/design/human-interface-guidelines/layout). Use system text styles, native selection and focus rings, familiar SF Symbols with labels and help, semantic foregrounds and adequate contrast in both appearances. Wrap long headings, truncate filenames in the middle with full text available and allow vertical scrolling. Pair status color with text and shape. Honor increased contrast and reduced motion. Announce meaningful phase changes once, never each transfer tick. VoiceOver should expose parent path, dimensions, current center, selection, progress and disabled reasons.

Use Tab and Shift-Tab across regions, arrows for list selection and disclosure, Return for the focused default action and Space for controls. Escape cancels a live drag first, then leaves drawing, then invokes protected draft cancellation. Restore focus after Back, sheets, deletion and failed submissions. Provide labeled zoom, rotate, reset, pan in both 3D windows and map center controls reachable without a pointer. Keep keyboard focus visible over the map.

The source defines local Return/Escape actions and map Escape, with no custom app-wide commands. Propose ⌘N New Project, ⌘, Settings, ⌘F Filter and ⌥⌘F Place Search within Detail. Keep ⌘W, ⌘Q, ⌘C, ⌘Z and ⌃⌘F for their system meanings. Check the [Mac shortcut list](https://support.apple.com/en-us/102650) and verify generated menus, text editing, input sources and VoiceOver on device. Provide View and Project menu commands for pane visibility, queue, Add Location, Add Variant, Frame Location, Preview Model and camera actions. Leave destructive and costly submissions unbound globally.
