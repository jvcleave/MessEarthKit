# Changelog

## Unreleased

- Complete original mesh exports can include [named paths in USDZ](docs/TECHNICAL_REFERENCE.md#named-paths-in-usdz).
  The reader verifies the path layer and exposes the collection alongside
  the capture. Files without paths retain their existing member layout.

- [Textured Heightfield](docs/TECHNICAL_REFERENCE.md#heightfield-usdz)
  supports 3D surface projection on continuous and smoothed sheets.
  Version 18 preserves this choice. Overhead remains the default.

- [Wireframe Grid](docs/TECHNICAL_REFERENCE.md#heightfield-usdz) supports
  sampled surface colors, connected gap filling and a fallback color.
  Read and write version 17 USDZ with a texture per grid layer.

- [Compact generated geometry](docs/TECHNICAL_REFERENCE.md#compact-generated-geometry)
  shares vertices in terraced heightfields, solid contour lines, solid voxels
  and wireframe buildings. USDZ readers can reopen version 16 deliveries.

- [Contour Lines](docs/TECHNICAL_REFERENCE.md#heightfield-usdz) can sample
  captured surfaces before height scaling. Choose a fallback color and
  optionally extend colors along connected lines. Solid remains the default.

- Export and reopen [Point Cloud USDZ](docs/TECHNICAL_REFERENCE.md#point-cloud-usdz)
  with configurable sample spacing, shape, marker size and captured or solid colors.

- Export and reopen a lit [Heightfield USDZ](docs/TECHNICAL_REFERENCE.md#heightfield-usdz)
  with adjustable spacing and vertical scale. Choose a color ramp, a solid
  sRGB color, a projected image with configurable resolution and gap fill,
  an open Wireframe Grid or Contour Lines at regular elevation intervals.
  Both line styles have adjustable width and color.

- Choose a solid sRGB color for USDZ, MESS Earth and Compact voxel grids.
  Older Clay metadata retains its original color.

## 1.9.0

- Pause a metadata check between requests and continue in the same session.
  The new check prioritizes branches near the center of the selection.
- Review a verified crop or keep the original bounds and download only
  checked tiles at the requested detail. Restricted downloads use version 2
  journals so earlier SDKs cannot resume them as unrestricted downloads.

- Export four-level Voxel Grid cities as MESS Earth v4 or Compact v1 with
  Sampled Colors or Clay.

## 1.8.0

- On macOS 15, disable vertex colors for USDZ exports because Model I/O
  can omit them on readback. Use GLB when vertex colors are required.

- Export sparse surface voxel grids to USDZ with sampled colors or clay.
- Export lit wireframes for Building Boxes and Stepped Buildings. Fitted
  box transforms let compatible viewers adjust beam width after import.
- Batch nearby buildings in USDZ and optionally include a separate ground
  plane with its own shading.

- Fixed Xcode 26.3 compilation errors in Building Boxes mesh generation
  and its tests. Exported geometry and vertex order are unchanged.

- Added [Extruded Footprints USDZ](docs/TECHNICAL_REFERENCE.md#extruded-footprints)
  with concave roof silhouettes, courtyard openings, per-wall UVs and all
  four texture coverage choices. Version 3 records footprint counts.

- Added [Stepped Buildings USDZ](docs/TECHNICAL_REFERENCE.md#stepped-buildings)
  with shared podiums, tower setbacks and group IDs across layers.
  All six Building Boxes appearance choices are available.

- Textured Building Boxes can stretch the nearest pixel on each face or
  mask missing coverage with optional repair of small enclosed holes.
  Masked exports use diffuse textures for Quick Look compatibility.
  All choices preserve the original UV layout.

- Added opt-in [Building Boxes USDZ](docs/TECHNICAL_REFERENCE.md#export-building-boxes)
  for complete captures, with named untextured boxes, version 2 metadata
  and reader support. Ordinary and reduced USDZ keep version 1.
- Added UV-only and textured Building Boxes profiles. Textured files embed
  projected roof and wall colors and report faces with limited coverage.
- Building Boxes keeps 0.5 m spacing across large and elongated captures
  by paging sampled tiles to temporary storage. One USDZ can contain
  multiple layers of up to 4,096 individually named boxes each.

## 1.7.0

- Added [experimental single-package Compact v1 export](docs/TECHNICAL_REFERENCE.md#experimental-compact-v1-export)
  from complete preparations. Use `exportCompactCity` or the integration
  probe's `--export-earth-compact` option. Each page is stored losslessly.
  Existing city exports keep their format and defaults.
- Updated the exact MessEarthAssetKit dependency to 1.2.0. Update any
  direct pins to the same version. Clients switching exhaustively over
  `EarthAssetExportError` should handle the new `unsupportedCompactSplit`
  case.

## 1.6.0

- Source acquisition accepts completed archives for incremental downloads.
  It reuses verified matching GLBs across overlapping selections and can
  resume independently after the original archives are removed.

## 1.5.0

- Added explicit Allow Gaps and Best Available detail policies for source
  acquisition. The source journal pins the policy and counts terminal
  placements skipped or retained at lower detail. Strict requests keep
  their existing encoding and behavior.

## 1.4.1

- Reuse the checked root for one matching download or resume for up to
  three hours from the start of an availability check.

## 1.4.0

- Extract a smaller area from a completed source archive offline, retaining
  intersecting whole tiles at the original detail and placement.

- Continue a recent availability check's session on the same acquisition
  actor for one matching download or resume. Verified crops are eligible.
  Request counters record the root once across both operations.

- Traverse availability metadata automatically, report incremental regions
  and reuse repeated JSON documents within a scan. Explicit request budgets
  remain available to hosts that need them.

- Restore Swift 6.2 compatibility for parallel city export tasks.

## 1.3.0

- Check detail availability using tileset metadata, inspect blocking regions
  and verify fixed-angle crop suggestions without downloading models.

- Support clockwise rectangular selection in download and capture requests.
  Preserve the angle in request identity and keep local model axes unchanged.

## 1.2.1

- Separate the macOS application and its tests from the Swift package.
  Keep the library, SDK tests, command-line probe and offline fixtures in
  this repository. This packaging change preserves the 1.2.0 public APIs,
  dependency versions and file formats.

## 1.2.0

- Add offline region, spatial area, neighborhood and city exports through
  `EarthAssetExporter`. Use `assessCity` to check prepared model counts and
  estimate overview size before processing geometry.
- Support one to four concurrent city jobs. Standard city exports use v3.
  Opt in to a single expanded city or a collection of spatial packages for
  v4 delivery. Existing source archives and prepared models stay unchanged.
- Use MessEarthAssetKit 1.1.0 for package validation and delivery. Readers
  need v4 support for the expanded and split layouts.
- Add optional `.glb.info.json` delivery with statistics, export settings,
  attribution, size/SHA-256 matching and a bounded PNG from the example app.
- Include selected GLB contents in app export filenames using `geom`, `norm`,
  `vcol`, `uv`, `mat` and `tex` tags.

## 1.0.0 — 2026-10-29

Initial 1.0 release of the MessEarthKit Swift package and macOS example app.

### Swift package

- Download Google Photorealistic 3D Tiles into resumable, disk-backed capture
  archives with retained source files and request tracking.
- Prepare large captures offline as aligned model parts in a paged catalog.
- Read local `tileset.json` hierarchies and self-contained GLBs, including native
  Draco decoding, into immutable CPU geometry and material/image values.
- Export combined GLBs with Full, Untextured and Minimal presets, or individual
  choices for normals, vertex colors, UVs, materials and texture images.
- Preserve shared geographic placement, capture identity and attribution through
  preparation and export; keep original downloaded assets intact.
- Generate flat normals when missing, retain precision through geographic
  transforms, and report omitted zero-area source triangles.

### macOS example app

- Automatically save projects with named locations, editable capture areas and
  independently registered detail variants.
- Download, pause and resume a selected variant; prepare completed captures
  offline while retaining earlier source attempts.
- Preview entire regions or individual parts in Textured, Solid and Wireframe
  modes with explicit GPU-memory admission checks.
- Export from each variant with progress, cancellation, persistent history and
  Finder actions.
- Support city lookup on macOS 15.6 through Core Location and on macOS 26+ through
  MapKit; preserve manually edited names.

### Integration

- Requires macOS 15.6+ and Swift 6.2+; build the example app with Xcode 26+.
- Add the `MessEarthKit` library product through SwiftPM using version `1.0.0`.
- Captured files can be read through `EarthCaptureImporter`; prepared catalogs
  use `EarthPreparedCollection`. Both return CPU assets through the public library.
- Exported GLBs can be consumed by compatible glTF 2.0 apps without EarthKit.
  The consuming app owns file authorization, GPU resources and rendering.

### Supported scope

The importer supports the documented static triangle, material and 3D Tiles
subset. Animation/skinning, implicit tiling, extra material maps and unverified
extensions remain unsupported. Preparation/import budgets and actual hardware
capacity still apply. USDZ export is not included.

See the [README](README.md) for the app workflow and SwiftPM examples, and the
[technical reference](docs/TECHNICAL_REFERENCE.md) for format contracts and limits.
