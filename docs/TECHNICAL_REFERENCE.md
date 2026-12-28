# MessEarthKit technical reference

Start with [SwiftPM installation](../README.md#swiftpm). Commands and source
paths below assume the repository root.

- [Package use](#package-use)
- [Capture and output contracts](#capture-and-output-contracts)
- [Current supported subset and limits](#current-supported-subset)
- [SDK offline estimates](#sdk-offline-estimates)
- [Verify locally](#verify-locally)

## Package use

The package requires macOS 15.6+ and Swift 6.2+. It pins
[MessGLBKit 0.2.0](https://github.com/jvcleave/MessGLBKit/tree/0.2.0), which
ships GLTFKit2 and Draco for macOS arm64 and x86_64. The package checkout
includes the decoder binaries, licenses, and recovery sources. MessEarthKit
builds the meshoptimizer subset in this repository for offline simplification.
See [native dependencies](../ThirdParty/README.md) for provenance and recovery.

The SDK provides acquisition, preparation, standard and optimized mesh
exports, city encoding, metadata and readers. These work with the default
exporter initializers. Reading an existing export, including one with
generated geometry, requires no generator.

Creating point clouds, voxel grids, heightfields or buildings requires
a caller-supplied [`EarthGeometryGenerator`](../Sources/MessEarthKit/API/EarthGeometryGenerator.swift).
Examples below use `generator` for that implementation. Pass it to
`EarthUSDZExporter(geometry:)` for generated USDZ or
`EarthAssetExporter(geometry:)` for voxel cities. Without one, generated
USDZ preflight reports a missing requirement and voxel city export throws
`EarthAssetExportError.missingGeometryGenerator`.

Each preflight streams prepared meshes into a fresh sampler. The generator
returns an immutable plan with estimated costs. The writer creates a new
renderer for each export, repeats source reads when projection needs them,
and requests layers in order. The SDK checks budgets, packs textures and
writes the archive. The generated styles below describe the conventions
expected by the readers.

| Task | API |
| --- | --- |
| Import a local tileset or GLB into CPU values | `EarthCaptureImporter` |
| Download durable raw sources | `EarthSourceAcquisition` and `EarthSourceArchive` |
| Reuse a contained area offline | `EarthSourceArchive.canExtract(_:)` and `extract(_:directoryURL:)` |
| Prepare and page independently loadable models | `EarthModelPreparer` and `EarthPreparedCollection` |
| Save a source/model folder | `EarthCaptureStore` |
| Check and write a standalone combined GLB | `EarthGLBExporter` |
| Check and write standard or optimized USDZ | `EarthUSDZExporter` |
| Write an offline region package | [`EarthAssetExporter`](#export-an-offline-region-package) |
| Convert a supported static GLB from its delivered bytes | `EarthStaticGLBUSDZConverter` |
| Read this SDK's saved USDZ export into CPU values | `EarthUSDZExportReader` |

Examples run in an asynchronous host context. Keys, observers and destination URLs
are supplied by the host, which owns file authorization, rendering and retention.
Keep source files accessible and unchanged until each operation completes.

For a completed archive, `request.containsSelection(_:)` compares all four
corners in the rotated parent map plane, including longitude wraparound.
Both centers must be below 85° absolute latitude, with matching ellipsoid
height and geometric error. `canExtract(_:)` also checks that at least one
placement intersects. It reads no payloads. `extract(_:directoryURL:)`
copies each selected GLB once, checks its size and hash, and writes each
matching placement with its original Earth-centered transform. The result
uses the requested center as its local origin. Boundary tiles remain whole.
Supply a new directory outside the input archive. The completed archive is
independent of its parent and has zero source requests.

### Import a local tileset or GLB

```swift
import Foundation
import MessEarthKit

let importer = EarthCaptureImporter()
let capture = try await importer.importFile(fileURL: selectedURL)
// Read capture.meshes, materials, bounds, geographicOrigin and sourceFiles.
// Convert the CPU values into the host's mesh and texture resources.
```

Pass a completed capture's `tileset.json`, an individual prepared model's
`tileset.json`, or a self-contained `.glb`. Direct imports use aggregate
[`EarthImportLimits`](#default-limits); use prepared parts for larger captures.
Hosts with their own file-loading boundary can supply immutable
`EarthSourceFile(relativePath:data:)` values to
`importSourceFiles(sourceFiles:rootSourcePath:)`. The same reference, geometry and
resource validation applies without opening source files.

### Download and resume raw sources

```swift
let region = try EarthDownloadRequest(
    center: EarthGeographicOrigin(latitude: 39.1026327, longitude: -84.515172),
    widthMeters: 200, depthMeters: 200, maximumGeometricErrorMeters: 4
)
let acquisition = EarthSourceAcquisition(apiKey: suppliedKey, requestObserver: observer)
let raw = try await acquisition.download(request: region, directoryURL: newArchiveURL)
// raw.state == .downloaded; raw.rootSourceURL references local source tiles.
// The destination must be new and its parent must exist.

// After an interruption or restart:
let saved = try await EarthSourceArchive.open(directoryURL: existingArchiveURL)
let resumed = try await acquisition.download(
    request: saved.request, directoryURL: saved.directoryURL, resuming: true
)
```

`EarthSourceArchive.open` reads a small snapshot without network access or
decoding. To record identity before the first request, call
`EarthSourceArchive.create(request:directoryURL:)`, persist its reference, then
download with `resuming: true`. Creation requires a new destination, emits no
transport events and leaves a paused journal that survives app exit.

To expand a selection, pass completed archives with `reusing`. Retain read
access to their directories through the call. The host can also supply
archives when resuming.

```swift
let expanded = try EarthDownloadRequest(
    center: region.center, widthMeters: 300, depthMeters: 200,
    maximumGeometricErrorMeters: region.maximumGeometricErrorMeters
)
let larger = try await acquisition.download(
    request: expanded, directoryURL: anotherNewArchiveURL, reusing: [raw]
)
```

Acquisition resolves the current hierarchy and uses its placement, detail
and attribution. After checking the destination journal, it looks up each
selected GLB by its session-independent resource identity in a temporary
SQLite index. Every active ancestor tileset must match the candidate's
sanitized metadata hash. New offline extracts inherit these hashes. Older
extracts without them remain usable offline but cannot supply incremental
downloads.

A local copy must match its recorded size and SHA-256 and pass GLB container
validation. A missing or invalid copy allows another source or a normal tile
request. Copies use the same staging and journal commits as downloaded files.
They contribute to completed payload and byte totals without generating
request events. The destination retains no dependency on the other archives.

### Prepare models and save a model folder

```swift
let profile = try EarthPreparationProfile()
let prepared = try await EarthModelPreparer().prepare(
    archive: raw, directoryURL: newPreparedFolderURL, profile: profile
)
let page = try await prepared.models(offset: 0, limit: 50)
if let first = page.first {
    let preview = try await prepared.importModel(id: first.id)
    // Only this model's bounded sources and decoded geometry are loaded.
}
let delivery = try await EarthCaptureStore().save(
    collection: prepared, selection: .all(), directoryURL: newExportFolderURL
)
```

`EarthPreparedCollection.open(directoryURL:)` reopens a catalog offline. Pages
contain at most 256 items; total model count is not capped. Selection can be
`.all(excluding: ids)` or `.only(ids)`, including sparse IDs from saved subsets.
Ready collections record whether they cover the entire raw source. Partial jobs
expose/export only committed models with an explicit incomplete marker.

`raw.sourceIdentifier()` reads the completed manifest's identity offline.
`prepared.matchesSource(raw)` also verifies original payload hashes. Neither
decodes meshes or contacts the service. See the
[preparation contract](#preparation-and-appearance) for profiles and subdivision.

### Prepared-folder display identity

Callers can attach a location and variant label to a committed prepared catalog:

```swift
let identity = try EarthCaptureIdentity(
    locationName: "Downtown", request: raw.request, detailName: "High"
)
try await EarthCaptureStore().recordIdentity(identity, collection: prepared)
```

This metadata-only worker operation writes optional `capture.info.json` files in
the catalog directory and each `models/model-N/` directory. It retains UUID-based
storage identities and preserves raw archives, GLBs, tilesets and placement.
The caller retains write authorization until the operation completes. Preparing
catalogs cannot be annotated; ready and partial catalogs contain committed models.
The identity request's centre must match the catalog's geographic origin.

The companion contains the flat Codable fields of
[`EarthCaptureIdentity`](../Sources/MessEarthKit/API/EarthCaptureIdentity.swift):
`formatVersion` (1), `locationName`, `request` and `detailName`. A model companion
also includes a positive integer `modelID`; the catalog companion omits it.
Each file is at most 16 KiB. Consumers can decode the public identity type and
the optional model ID without opening a project or decoding geometry. For
example, a display label can be `Downtown - High - Model 2`.

File-backed catalog export retains these companions, including original sparse
model IDs in a subset. Supplied invalid metadata or mismatched root/model
identity fails explicitly. Missing companions are allowed. Companion bytes are
separate from model payload estimates and geometry/texture budgets.

Annotation serializes artifact writes and publishes the catalog companion last.
Repeating the same complete identity avoids walking the model catalog. A changed
identity refreshes each model companion; cancellation leaves raw assets intact
and a later call can finish annotation. This API does not change scene- or
library-owned names in consuming applications.

### Export an offline region package

This SDK API writes a `.messearth` package or a set of spatial
areas from a ready prepared collection. For multi-level geographic delivery,
see [v3 and v4 city profiles](#export-a-complete-city-from-one-capture).

Each exported package includes a [thumbnail and metadata](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/docs/FORMAT.md#optional-preview).
The exporter draws the verified overview pages in sequence into a 512 × 320
image and writes both files before publishing the package. The preview uses
nearest texel sampling at the overview resolution. Preflight byte counts
cover the manifest, page payloads and any area inventory. They exclude the
presentation files, which add at most 1 MiB plus 16 KiB per package.

```swift
let exporter = EarthAssetExporter()
let plan = try await exporter.preflight(
    collection: prepared, selection: .all(),
    overview: EarthMeshOptimizationProfile(triangleFraction: 0.5, maximumErrorMeters: 0.1),
    overviewTextureDimension: 256
)
let asset = try await exporter.export(plan: plan, directoryURL: newPackageURL)
```

By default each selected model becomes one region with its original ID.
A deliberate subset is allowed. Only a selection covering the whole source sets
`coversEntireSource`. Empty selections and interrupted preparations fail.
The full-detail page preserves the prepared positions, triangle order,
UVs, colors, sidedness, sampler and base image samples. Only opaque unlit
materials are supported. Normals are unused in this profile. The caller
explicitly authorizes a simplified overview and a maximum image side
between 1 and 1,024 pixels. Border protection and the error budget may
keep additional triangles. Only overview images can be resized.

Preflight encodes one model at a time, retaining fingerprints and a small
catalog in the plan. Inspect `regionCount`, `overviewByteCount` (pages only),
`outputByteCount` and `manifestSHA256` before export. The single-package
profile requires each model to fit one page. Its source bytes and packed
detail estimate must each fit 128 MiB. The encoded detail, combined overview
and manifest face additional [format limits](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/docs/FORMAT.md).
Smaller preparation units may be necessary. Peak memory during import,
optimization or texture decoding can exceed these file size limits.

Use an existing writable parent outside the acquisition and preparation
folders. Keep the source unchanged. Export regenerates both pages, checks
them against preflight, verifies staged files and source hashes, then publishes
the directory with an exclusive rename. Cancellation before publication
discards staging. Existing destinations are never replaced. Failures propagate
as SDK, codec export (`EarthAssetExportError`) or file errors.

The standalone [MessEarthAssetKit package](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/README.md)
documents the byte layout, bounded reading and reference fixture. The SDK and
its export tests depend on the same revision of the library.

#### Export spatial areas

For smaller independent reads, pass a spatial profile and choose a new
**extensionless directory** as the destination. The same staging, source
verification and exclusive publication rules apply to the entire set.

```swift
let spatialPlan = try await exporter.preflight(
    collection: prepared,
    overview: EarthMeshOptimizationProfile(triangleFraction: 0.25, maximumErrorMeters: 4),
    overviewTextureDimension: 64,
    spatial: EarthAssetSpatialProfile()
)
let output = try await exporter.export(plan: spatialPlan, directoryURL: newAreasURL)
```

Each subdirectory, such as `Area-0001.messearth`, is an independent v1
package. All use the same local origin. Open a child package with the standalone
reader. The enclosing directory contains a measurement inventory, `areas.json`.
Its version 1 records the selection's coverage, source digest, origin, spatial
settings, area folders, manifest digests, bounds and byte counts. Each region
identifies its prepared model and mesh indices. Counts distinguish input
vertices, each level's vertices, triangles, draws, images, base RGBA8 bytes
and estimated extra mip bytes. Mips are excluded from encoded size.

- Inspect `selectedModelCount`, `packageCount` and `regionCount` on the plan.
  `manifestSHA256` identifies the inventory for this mode. `outputByteCount`
  includes the inventory, manifests and both levels. Only the full set can
  claim complete source coverage when it has multiple packages.
- Within each mesh the unlit profile shares vertices with bit-identical
  positions, UVs and colors. Each mesh belongs to exactly one region. Bounds
  can overlap. The writer splits at the median along the horizontal axis
  with the widest spread of centers. For the same source and page settings,
  region IDs remain stable across subsets. The ID is
  `(modelID - 1) * 4096 + regionOrdinal` using one-based model IDs and
  ordinals within each model. Area names can change with the selection
  or budgets.
- Defaults target a 96 m horizontal span and cap each page at 8 MiB. A whole
  mesh may exceed the span. An indivisible mesh over the byte budget fails.
  Each area permits 96 MiB of payload by default across both levels, excluding
  its manifest. The combined overview stays within 64 MiB per area. Each
  area permits 8,192 draw records across the two levels. The complete export
  permits 4,096 regions and a 16 MiB inventory.
- The importer still reads a prepared model at a time. Source bytes,
  estimated vertex bytes, estimated index bytes and estimated decoded image
  bytes each have a 128 MiB per-model limit. Spatial splitting takes place
  after import. File size limits do not bound peak working memory.

#### Export a complete distant view

Use `preflightOverview` to build one small, deliberately approximate
`.messearth` copy. Supply the complete, ready prepared collection that
should be visible in the distance. If a coarser capture exists, select
it explicitly. The writer keeps its own source identity, attribution and
origin. It does not search for other captures or associate higher levels.
For separate captures, check the requested footprint, actual geometry
and geographic alignment before using them together.

```swift
let geometry = try EarthMeshOptimizationProfile(triangleFraction: 0.25, maximumErrorMeters: 4)
let profile = try EarthAssetOverviewProfile(geometry: geometry)
let distant = try await exporter.preflightOverview(collection: prepared, profile: profile)
let package = try await exporter.export(plan: distant, directoryURL: newPackageURL)
```

Both pages of a region share simplified geometry. Each image comes directly
from the original pixels. The default maximum side is 160 pixels for detail
and 64 for overview. The source remains untouched. The manifest records
`optimizedOverview` so readers can distinguish an approximate detail page.
No material changes are permitted outside the opaque unlit profile.

The simplifier can collapse across internal UV seams. It gives UVs a weight
of 0.25, locks open edges across coincident positions and protects a triangle
at each mesh extremum. It retains original vertex attributes at surviving
vertices. Thin surfaces and texture islands can lose detail. The reported
error is the optimizer's absolute error estimate relative to the chosen
input. It does not bound image differences, displacement of every visible
point or the error of a separate capture.

Preflight targets 512 m horizontal regions and limits each page to 8 MiB.
Defaults cap the entire package at 64 MiB including both levels and the
manifest, 250,000 triangles per level and 32 regions. If a budget cannot be
met, preflight fails without dropping meshes or weakening the error setting.
Inspect `detailTriangleCount`, `detailTextureByteCount`, `largestPageByteCount`,
`maximumReportedErrorMeters` and `outputByteCount` before publication.
These byte counts exclude runtime mipmaps and GPU allocation overhead.

### Add one higher-resolution neighborhood

Pass the complete overview plan and a second prepared collection to the
two-source export. Select a point in local X and Z meters.

```swift
let mixed = try await exporter.exportNeighborhood(
    overview: distant, detail: finerCollection, point: SIMD2(-310, -18),
    directoryURL: newMixedPackageURL
)
```

The collections need distinct source digests, matching geographic origins,
matching request dimensions, capture metadata and a finer second request.
The supported prepared layout has flat direct GLB placements and near-axis-
aligned boxes in the local tangent plane, with vertical, east and north
half axes. Select a point in the central 98% of a single coarse footprint along each axis.
Each of its 4 by 4 finer cells must be present. Selection includes every
stacked tile across model boundaries. The exporter rejects unsupported
layouts or an empty selected tile before publication.

The [version 2 package](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/docs/FORMAT.md#overview-and-detail)
keeps a complete distant view. One region pairs the reduced base column
with the compacted native detail. The native triangles keep their positions
and textures. A short vertical skirt along exposed outward edges reduces
oblique cracks where the captures meet. It extends down by half the
finer request error, repeats the edge texels and stays in the same draw.
The exporter matches boundary edges by position within each mesh across
UV splits. It tests a band 1% of the smaller column half extent and an
axis deviation of at most a tenth of that band. This rule assumes near-axis-
aligned tiles. The skirt does not repair gaps inside either source or
guarantee a watertight join at arbitrary angles and heights.

The exporter validates the staged pages
and enforces 128 MiB including the manifest and 8,192 combined draws.
The original overview plan's size and triangle estimates apply to the
base alone. This is a resident experiment. Consumers should inspect
transitions for differences in surface shape and source tile coverage.

### Export a complete city from one capture

Use a complete, ready prepared collection with opaque unlit surfaces. Supply
a new directory outside the source. The SDK stages the export, reads back
every page, rechecks the source and publishes the directory atomically.

```swift
let city = try await EarthAssetExporter().exportCity(
    collection: prepared,
    directoryURL: outputURL,
    maximumJobs: 4
)
```

The SDK defaults to `maximumJobs: 1` for serial export. Values outside
`1 ... 4` throw `EarthAssetExportError.invalidMaximumJobs` before staging.
One job imports and partitions one prepared model and writes all four
levels of its regions. The exporter can run fewer jobs based on remaining
models, source bytes, geometry, texture estimates and available memory.
A model that exceeds the parallel memory target runs alone under the
same import and page limits.

Region IDs and package order follow the preparation index regardless of
completion order. Progress counts a model after all its pages are staged.
When the count reaches the total, assembly, thumbnail drawing, verification
and publication still remain. Wait for the returned URL before opening the
result. Cancellation or a worker failure stops the other jobs and waits for
them before removing staging.

The integration probe accepts `--export-earth-city <prepared-folder> <new.messearth>`.
This path partitions the native surfaces once with the default spatial
profile. Each region has four interchangeable levels from the same capture.

| Level | Target triangles | Error limit | Image side limit |
| --- | ---: | ---: | ---: |
| Native | Original topology | No simplification | Source size |
| Medium | 65% | 0.4 m | 256 px |
| Distant | 35% | 1.25 m | 128 px |
| Overview | 15% | 3 m | 64 px |

Each mesh texture is decoded once. Each reduced copy starts from the native
mesh and original pixels. The
simplifier uses the full UV weight, preserves borders and spatial extrema
and disables permissive seam crossing. Small islands and open boundaries
can keep many more triangles than the target. Native pages retain the
spatial writer's exact vertex compaction, indices, UVs and decoded pixels.
The standard v3 budget allows 4,096 regions, 8,192 source draws, 320 MiB
of overview pages, 96 detail packs and a 4 MiB manifest. See the
[city reader contract](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/docs/FORMAT.md#city-packs)
for byte limits, packing order and random access.

#### Large cities and v4

The SDK checks the preparation index before importing geometry.
It estimates overview size from one third
of the uncompressed geometry and one 64 × 64 image per tile, capped at
the declared source image bytes. It also checks model and tile counts and
uses the original geometry and decoded texture bytes to flag possible pack
pressure. Material splits, texture sizes, vertex sharing, pack boundaries
and preserved mesh borders affect the actual result.

With a choice callback, a large capture prompts for a layout. Cancellation leaves the source intact.
A smaller capture proceeds as v3. If the measured pages exceed the v3
budget later, the same choice appears before publication. Already encoded
pages stay in staging, so choosing a layout does not repeat simplification.
Without a choice callback or explicit delivery, SDK callers retain the
single v3 behavior and receive a capacity error on overflow.

```swift
let exporter = EarthAssetExporter()
let assessment = try await exporter.assessCity(collection: prepared)
let result = try await exporter.exportCity(
    collection: prepared,
    directoryURL: outputURL,
    delivery: .multiplePackages
)
```

Pass a proposed `.messearth` URL for either layout. To let the caller
choose only when needed, omit `delivery` and supply `chooseLargeCity`.
This asynchronous callback receives the limiting resource, tile count,
model count, overview bytes and an `isEstimate` flag. Return a delivery
or throw `CancellationError()`. Run any UI on the main actor.

- **Multiple Packages** (`.multiplePackages`) creates `<name> Parts/`.
  The exporter groups complete regions by the widest horizontal spread of
  their centers, subdividing until each group fits. A single indivisible
  region can use the larger v4 page allowance. `collection.json` contains
  version 1, `sourceSHA256`, `origin` and `parts`. Each part records
  `folder`, `manifestSHA256`, `bounds` and `regionCount`. Open each
  `Area-0001.messearth` style package independently with the same placement.
  A proper subset has `coversEntireSource` false. Each region appears once.
- **Unrestricted** (`.unrestricted`) writes one complete v4 city at the
  requested URL. It removes the v3 aggregate overview, region, draw and pack
  budgets. The preparation profile, UInt32 IDs, 64 MiB manifest and 64 MiB
  whole-page and pack limits still apply. Prefer separate areas if the
  viewer cannot hold the full overview or retain all pack files.

Both layouts require a v4 reader such as MessEarthAssetKit 1.1.0. They
preserve the original geographic frame, credits and all four page levels.
The same validation and exclusive publication rules apply to the entire
result. GLB and USDZ settings do not change this export.

#### Voxel Grid cities

Use an explicit voxel export for a complete preparation and the matching
capture request. Only the destination extension changes between ordinary
v4 and lossless Compact v1. The original city workflows are unchanged.

```swift
let city = try await EarthAssetExporter(geometry: generator).exportVoxelCity(
    collection: prepared,
    request: archive.request,
    settings: EarthVoxelGridSettings(size: .four, appearance: .sampledColors),
    directoryURL: destination
)
```

Pass a new `.messearthcompact` or `.messearth` directory outside the source.
The exporter checks the request center against the prepared geographic
origin. The caller supplies the matching dimensions and rotation. To
validate a saved archive against the preparation, use `matchesSource(_:)`.

One worker samples the same opaque or masked surfaces as [Voxel Grid
USDZ](#voxel-grid-usdz) into a sparse grid across all source parts.
Native sizes are 1, 2, 4, 8 and 16 m. Each occupied 32 by 32 by 32 block
of cells becomes one independently streamable region. Overview, Distant,
Medium and Native target 8, 4, 2 and 1 times the native size respectively.
Each coarse cell includes occupied children and combines their linear
colors by surface area. The first and last cells can be narrower, and
rotated regions bisect edge bands to keep exact world bounds. A sparse
or narrow region can retain fine detail even at a coarse level.

Pages contain one opaque draw with no images. Sampled Colors uses linear
vertex colors. Solid uses the selected linear base color. The writer removes
shared faces within each region and retains boundary faces to close each
region independently. These faces can increase Native triangle counts over
USDZ. Adjacent levels can show steps where they meet. The manifest uses
the measured overview triangle fraction capped at one and one overview
cell diagonal as its spatial error allowance. It carries the source
identifier, origin and credits. Existing city pages contain mesh geometry,
so original cell occupancy and export settings cannot be recovered from them.

Both formats use single-package delivery. All four levels use the same
mesh ID per region and must pass decoding before publication. The source
grid, region keys, page staging and GPU residency each have a cost.
A smaller stored package does not guarantee a smaller decoded page.

#### Experimental Compact v1 export

The opt-in `EarthAssetExporter.exportCompactCity` workflow writes one
`.messearthcompact` directory from a ready preparation. It uses the
[Compact format](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/docs/FORMAT.md#mess-earth-compact-v1)
from MessEarthAssetKit 1.2.0.

```sh
scratch="$HOME/Library/Developer/Xcode/DerivedData/MessEarthKit/swiftpm"
swift run --arch arm64 --scratch-path "$scratch" \
  MessEarthKitIntegrationProbe --export-earth-compact "$prepared" "$output"
```

Set `prepared` to the prepared directory and `output` to a new path ending
in `.messearthcompact`. The probe uses standard v3 limits. In Swift, use
a file URL for the new directory and keep access to both locations until
the export returns.

```swift
let compact = try await EarthAssetExporter().exportCompactCity(
    collection: prepared,
    directoryURL: outputURL,
    maximumJobs: 2
)
```

The default uses the same v3 limits as `exportCity`. Pass
`delivery: .unrestricted` for a v4 logical city with up to 65,536
regions and a 64 MiB embedded manifest. Both reject capacity overflow
with `EarthAssetExportError.capacityExceeded`. Requesting
`.multiplePackages` throws `EarthAssetExportError.unsupportedCompactSplit`
before staging. A partial preparation or a saved subset cannot be exported.
A completed Allow Gaps or Best Available capture can be exported. Its
manifest reports coverage of the selected source, exactly as the ordinary
city does. It does not assert full requested detail or add a policy field.

The same 1–4 job limit, partitioning, mesh order, simplification profiles
and thumbnail renderer apply. The exporter stages individual EAR1 pages
privately until it knows the logical manifest and preview. Allow temporary
space for the uncompressed pages. Assembly consumes those files one at a
time, storing each independently with LZFSE or verbatim when compression
does not help. No intermediate `.messearth` package is required. The
output contains `compact.bin`, numbered packs and `thumbnail.png`.

Progress counts staged models. Before returning, the SDK reopens the
manifest, thumbnail and packs, validates each decoded page and rechecks
the preparation. An exclusive rename publishes only the complete result.
Cancellation and errors discard this attempt's staging. An existing output
is never overwritten.

### Export a standalone GLB

```swift
let exporter = EarthGLBExporter()
let combined = try await exporter.preflight(
    collection: prepared, selection: .all(), destination: profile,
    options: .untextured // .full is the default; .minimal or custom options also work.
)
if combined.canExport {
    let glb = try await exporter.export(plan: combined, fileURL: newGLBFileURL)
}
// Otherwise show combined.issues and retain separate-model export.
```

The destination profile applies to the **combined selection**, independently of
the collection's per-model profile. Keep source and destination authorization
alive through preflight and export. A plan captures selected input fingerprints,
options and the exact output byte count when export is possible; changed inputs
require a new preflight. See [combined GLB output](#combined-glb-output) for
attribute choices and metadata.

For an explicitly reduced standard GLB, pass
`optimization: try EarthMeshOptimizationProfile(triangleFraction: 0.5, maximumErrorMeters: 0.1)`
to the same preflight. Nil preserves ordinary output. Reduction respects the
selected output channels, protected borders and transparent triangle order, using
the same offline meshoptimizer path as USDZ. Textures are not resized or re-encoded.
The requested target may be unreachable; the error is an algorithmic bound, not
a complete photometric or independent Hausdorff guarantee. No runtime compression
extension or meshoptimizer decoder is required.

`EarthGLBExportPlan.optimization` records the profile, source/output vertex and
triangle counts and achieved maximum error. Preflight fingerprints both source
and reduced geometry; writing repeats reduction per bounded model and checks the
same output before atomic publication. `exportedOptimization(fileURL:)` reads the
recorded result from bounded JSON without decoding binary geometry. It returns nil
for ordinary deliveries. Omitted-normal thumbnail parts use regenerated flat
normals, matching a standalone import. Acquisition/preparation sources stay intact.

### Export a standalone USDZ

```swift
let exporter = EarthUSDZExporter()
let optimization = try EarthUSDZOptimizationProfile(
    triangleFraction: 0.5, maximumErrorMeters: 0.1,
    maximumTextureDimension: nil // Keep original texture dimensions.
)
let plan = try await exporter.preflight(
    collection: prepared, selection: .all(), destination: profile,
    options: .full, optimization: optimization // nil for regular USDZ.
)
if plan.canExport {
    let result = try await exporter.export(plan: plan, fileURL: newUSDZFileURL)
    // result reports source/output counts, bytes and achieved maximum error.
    let metadata = try await exporter.metadata(fileURL: result.fileURL)
}
```

`EarthExportOptions` supplies the same five channel flags for GLB and USDZ.
`EarthGLBExportOptions` remains its public source-compatible spelling. Retain
source and destination authorization through checking and writing. USDZ plans
capture input fingerprints but compute final bytes/counts during writing.
Preflight conservatively admits original selection estimates against the
destination profile before optimization; a reduction target does not authorize
oversized input decoding.

The export worker reopens the binary geometry through Model I/O and checks
the requested attributes before publishing. On macOS 15.8, Model I/O can
omit the vertex color attribute on readback even when the USD layer contains
`primvars:displayColor`. A request that includes vertex colors then fails
validation with a storage error. Use GLB when those colors are needed and
USDZ validation fails. The SDK validates the channels requested by its caller.

### Named paths in USDZ

Import `MessEarthAssetKit` for the shared path types. Convert an EarthKit
origin with `pathOrigin`. The V1 file representation has not changed.

A complete, original mesh export can carry an ordered collection of named
routes. Provide a capture identity during preflight and supply local coordinates
in the prepared frame. For example, given two in-bounds points and a saved ID,
the following places the path 30 meters above the highest prepared vertex.

```swift
let exporter = EarthUSDZExporter()
let plan = try await exporter.preflight(
    collection: prepared, destination: profile, options: .minimal, identity: identity
)
if plan.canExport, let top = plan.sourceMaximumY {
    let height = Double(top) + 30
    let paths = EarthExportPathCollection(
        assetReference: prepared.sourceIdentifier, geographicOrigin: prepared.geographicOrigin.pathOrigin,
        paths: [.init(id: savedID, name: "East", positions: [[0, height, 0], [2, height, 0]])]
    )
    let output = try await exporter.export(plan: plan, fileURL: newUSDZFileURL, paths: paths)
    let delivery = try await EarthUSDZExportReader().delivery(fileURL: output.fileURL)
    // delivery.capture, delivery.metadata and delivery.paths describe the same file.
}
```

The writer and strict reader check each horizontal position against the
request's rotated rectangle. Optimized, generated, partial and converted
deliveries cannot declare paths. Omitting the collection preserves the old
member set. Earlier strict readers reject a path-bearing archive.

The optional `paths` descriptor in version 1 `messEarthKitExport` contains
only `name` (`paths.usda`), `byteCount` and lowercase `sha256`. The size and
digest cover the entire stored layer. Its exact UTF-8 text uses LF lines
and a final LF. Replace `BASE64` with one canonical Base64 string.

```text
#usda 1.0
(
 customLayerData = {
  string messEarthPaths = "BASE64"
 }
)
```

This layer defines no prim and has no composition arc. Its decoded payload
is at most 8 MiB of UTF-8 JSON, with at most 100,000 positions in total.
It counts toward archive admission separately from the 1 MiB root metadata
budget. The [collection codec](https://github.com/jvcleave/MessEarthAssetKit/blob/98f6ba9b163767926b55bbffef454933f22c7d5b/Sources/MessEarthAssetKit/EarthExportPathCollection.swift)
accepts only these fields.

| Field | V1 value |
| --- | --- |
| `formatVersion` | Integer 1 |
| `assetReference` | Lowercase source SHA-256 equal to `sourceIdentifier` |
| `geographicOrigin` | Matching WGS84 `latitude`, `longitude` and `ellipsoidHeight` |
| `pathToAsset` | Identity matrix as 16 column-major numbers |
| `paths` | Nonempty array of objects with `id`, `name` and `positions` |

Each path has a unique UUID, a trimmed nonempty name of at most 512 UTF-8
bytes without control characters, and at least two finite XYZ triples with
positive total length. Names are unique after lowercasing. Coordinates are
Double meters with east along +X, up along +Y and north along −Z. Y already
includes altitude. No camera, playback or route-planning state is stored.

`metadata(fileURL:)` checks only the root and its descriptor. Both
`read(fileURL:)` and `delivery(fileURL:)` verify the declared bytes, frame
and geometry. A missing, extra, malformed or mismatched layer fails the
whole read. Use `delivery` to access the validated paths.

### Compact generated geometry

Pass `compactGeometry: true` to `EarthUSDZExporter.preflight` to share
identical vertices inside each generated mesh. Standard storage is the
default. Check `profile.supportsCompactGeometry(buildingSettings: settings)`
for wireframe Building Boxes and Stepped Buildings. Omit the building
settings for terraced heightfields, solid contour lines or solid-color
voxel grids. Other combinations throw `invalidOptions`.

```swift
let field = EarthHeightfieldSettings(spacing: .four, terraceStepMeters: 5)
let plan = try await exporter.preflight(
    collection: prepared, destination: profile, options: field.options,
    optimization: .init(heightfield: field), identity: identity,
    compactGeometry: true
)
```

Positions, normals and exported UVs must match exactly. The writer keeps
triangle order, material boundaries, images, ground layers and box runs.
Adjacent faces can share a vertex when edited in another tool. Savings
depend on the geometry. Preflight budgets the full generated mesh, and
writing uses a temporary lookup per mesh. No simplification or texture
resizing takes place.

Compact deliveries use metadata version 16. `unsharedVertexCount` is the
generated count before sharing, `vertexCount` is the delivered count and
`sourceVertexCount` describes the input capture. The plan, result and
metadata expose `compactGeometry`. The reader checks generated counts
against the style and validates the stored mesh using its indices and
delivered vertex count. Earlier readers can reject version 16.
The version numbers for individual styles below describe Standard storage.

### Export Building Boxes

For a ready preparation covering the entire source, supply the original
capture identity, select all models and request the fixed channels below.
The worker checks the original selection against the destination profile,
then fits the boxes during preflight.

```swift
let exporter = EarthUSDZExporter(geometry: generator)
let channels = EarthExportOptions(
    includeVertexColors: false, includeTextureCoordinates: false,
    includeTextures: false
)
let plan = try await exporter.preflight(
    collection: prepared, destination: profile, options: channels,
    optimization: .buildingBoxes, identity: identity
)
if plan.canExport, let count = plan.buildingBoxCount {
    // Each box has 12 triangles and a separate mesh.
    let result = try await exporter.export(plan: plan, fileURL: newUSDZFileURL)
}
```

The grid follows the requested footprint and rotation at fixed 0.5 m
spacing. Each 256 by 256 tile covers 128 m per side. Unobserved tiles
occupy no sample storage. The worker caches 128 tiles (40 MiB of height
and visitation arrays). It pages other tiles through an anonymous temporary
file reclaimed when the worker releases the grid, including on cancellation.
Allow temporary space of up to 320 KiB per observed tile. This cache
excludes source decoding, the tile directory, connected spans and fitted
boxes. Horizontal spans join across tile edges and prepared parts.
The worker estimates a single street level from the lower fifth of observed
heights, ignores gaps and looks for connected surfaces at least 13 m above
that level. It filters out regions below 95 m² and boxes narrower than 4 m.
For tall connected regions it looks for distinct upper roofs. A rectangle
fitted at one-degree intervals and a 96th-percentile roof height approximate
each mass. Adjoining roofs can merge, and trees or sloping ground can affect
the estimate. The fitted rectangle can extend beyond the sampled footprint.
An empty result fails explicitly.

Choose one of these profiles and pass its `buildingOptions` as the channels.

| Profile | Appearance |
| --- | --- |
| `.buildingBoxes` | Neutral material without UVs or images, as above |
| `.uvMappedBuildingBoxes` | Neutral material with six separate UV islands per box |
| `.texturedBuildingBoxes` | Unlit PNG per box with light gray missing areas |
| `.extendedBuildingBoxes` | Stretch the nearest observed color across gaps |
| `.transparentBuildingBoxes` | Same UVs with unobserved pixels cut out |
| `.transparentBuildingBoxesFillingSmallHoles` | Fill small enclosed holes before masking |

The four walls run upright across the first row. The roof and underside
occupy the second. Each box uses its own UV space. Padding extends each
edge by two pixels. The target is two pixels per meter, scaled down to fit
within 512 pixels per dimension. Identical PNGs can share an archive entry.
The bake projects nearby surfaces onto the walls and roof, keeping the
closest accepted sample to each face. It combines prepared base colors,
vertex colors and image samples. Nearest or linear magnification and wrap
modes apply at the source level without mipmaps. Blended source materials
in the projection area are unsupported. Masked samples below cutoff drop out.
A completely empty bake fails. Only textured exports report
`lowCoverageFaceCount`, the number of walls and roofs with samples for
less than half their pixels before any repair.

The extended profile copies the nearest measured pixel by squared
Euclidean distance in each face's own pixel grid. Ties favor the first
pixel in row-major order. Empty faces and undersides remain light gray.
The result is stylized and can stretch distant features into streaks.

Both transparent profiles use straight-alpha PNGs with binary coverage
and a USD opacity threshold of 0.5. They connect color to diffuse and
opacity to the same texture's alpha for Quick Look compatibility.
The two solid textured profiles remain unlit. Unobserved surfaces, including the
underside, are transparent. RGB extends two pixels into the mask within
each island to limit dark fringes. Optional repair also makes gaps of
at most nine pixels opaque if they have no path to the island edge,
including diagonals. It copies the closest surrounding colors in two
one-pixel passes. Large voids remain open and may reveal other surfaces
from some angles. Triangle counts, bounds and the UV layout stay fixed.

Baking holds up to 32 depth and color buffers in memory, paging others
to the temporary export directory. Allow up to 2 MiB per spilled box
in addition to the staged output.

Individual solid boxes without ground use version 2 metadata. Source selections,
origin and attribution describe the entire input. The plan stores fitted
dimensions, orientation and placement. During writing, the worker expands up
to 4,096 boxes per output layer, numbered consecutively from model 1 in a
single USDZ. Each box has flat face normals. Mesh
display names are unique across the file. Original single-layer deliveries
remain readable. Earlier readers may reject files spanning multiple layers.
The destination profile, ZIP32 package and viewer resource checks still
apply. `buildingGroundMeters` is the estimated local Y of the base.
`incompleteBoxCount` counts regions touching the grid boundary or missing
samples. For profiles with `usesBuildingBoxes`, ignore the reduction fields
and the zero error placeholder. Building fitting has no measured error bound.

#### Stepped Buildings

To keep changes in roof height, use the corresponding stepped profile
with its fixed `buildingOptions`. The original profiles above keep their
single-height fitting behavior.

| Appearance | Stepped profile |
| --- | --- |
| Untextured | `.steppedBuildings` |
| UV mapped | `.uvMappedSteppedBuildings` |
| Textured with gray gaps | `.texturedSteppedBuildings` |
| Extend nearest pixel | `.extendedSteppedBuildings` |
| Transparent gaps | `.transparentSteppedBuildings` |
| Transparent with small enclosed holes repaired | `.transparentSteppedBuildingsFillingSmallHoles` |

The worker reuses the same grid, street estimate and connected components.
It searches for lower roof peaks with substantial horizontal area at least
about 8 m apart. Each accepted peak supplies the contact height for the
upper components. Connected towers share their podium's axes. Up to eight
passes separate heights, merging similar outlines and rejecting thin or
sparse regions. When opposite corners recede at the same height, up to
three adjoining boxes can describe one level. Complex roofs may merge or
lose detail. Each box remains a separate closed mesh, so adjacent tiers
have internal faces. UVs and texture filling are independent per box.

Both styles set `usesBuildingBoxes`. Only stepped profiles set
`usesSteppedBuildings` and record `buildingGroupCount` in version 2 metadata.
This counts inferred stacks, not property boundaries. Each mesh display
name has the form `Building 3 - Box 7`, with a one-based group ID followed
by the one-based box index across the whole file. Matching IDs identify
the parts of a stack even across layers. There is no new transform hierarchy.
The reader checks group order, box numbers and the declared group count.
Older readers may reject the new profiles.

#### Extruded Footprints

Use `.extrudedFootprints`, `.uvMappedExtrudedFootprints`,
`.texturedExtrudedFootprints`, `.extendedExtrudedFootprints`,
`.transparentExtrudedFootprints` or
`.transparentExtrudedFootprintsFillingSmallHoles` with the profile's
`buildingOptions`. These profiles set `usesExtrudedFootprints`.
The plan reports `footprintCount` separately from `buildingBoxCount`.

Each connected elevated outline gets a single roof at the 96th percentile
of its samples. As with Building Boxes, for a mass taller than 38 m the
worker first looks for distinct upper regions above the greater of 24 m
or 37% of the height. This can separate towers while omitting a shared
podium. Outlines estimate roof silhouettes and can differ from street-level
property boundaries. Use Stepped Buildings for changes in height.

The worker cancels common run edges across the grid, bevels diagonal
contacts and ignores enclosed voids smaller than 4 m². It simplifies
rings with an initial 1.5 m tolerance, reducing it if area changes by
more than 15% or triangulation fails. Courtyards have inward-facing walls
and openings through both caps. An invalid contour fails the export.
Each wall, roof and underside gets a separate island when UVs are requested.
Wall strips share rows above both caps. The footprint mask excludes empty
corners and courtyards from roof samples and coverage counts.

Version 3 metadata records `footprintCount` and `incompleteFootprintCount`.
Each mesh has a consecutive name such as `Building Footprint 3`.
An outline with n corners across all rings and h holes uses 6n vertices
and 4(n − 1 + h) triangles. The reader verifies the profile, labels,
layer counts and geometry counts. Older readers may reject these profiles.

### Organization and ground in USDZ

For any Building Boxes or Stepped Buildings appearance, pass
`buildingSettings` after `identity` in `EarthUSDZExporter.preflight`.
Omitting it preserves individual meshes, no plane and version 2 metadata.

```swift
let settings = EarthUSDZBuildingSettings(
    spatialBatches: true,
    ground: .textured(longEdge: 2048, extendNearest: true)
)
```

Spatial batches keep stacks together and remap UVs into regional sheets
up to 2048 × 2048. Each mesh is one batch, with up to 16 batches per layer.
Batching trades individual selection for fewer meshes and materials.
Each solid box uses 24 vertices and 12 triangles. Its grouping and ground
choices use version 4 metadata. `buildingSettings` records the choices.
For batches, `buildingBatches` lists the one-based box and group IDs in
triangle order per mesh. Use `buildingBoxCount` to count boxes.
Older SDK readers may reject version 4 files.

Ground can be `.none`, `.solid(sRGB: 0x303742)` or a texture with a
long edge of 256, 512, 1024, 2048 or 4096 pixels. A separate final layer
adds a single upward-facing Ground mesh with two triangles. Its rectangle
follows the request rotation and the fitted street height. Building
channels and mask choices are independent of ground. The texture samples
upward-facing surfaces near street level during the same checked pass.
Gaps use light gray or the closest sampled color. The projection may show
low roofs or stretched colors. A complete lack of samples fails the export.

### Lit wireframe USDZ

Use the plain `.buildingBoxes` or `.steppedBuildings` profile with its
`buildingOptions` and pass these settings to preflight.

```swift
let settings = EarthUSDZBuildingSettings(
    spatialBatches: true,
    ground: .solid(sRGB: 0x303742),
    wireframe: .init(widthCentimeters: 25, sRGB: 0xFFFFFF)
)
```

The optional wireframe replaces the six panels of each box with twelve
joined square beams. Width is 5–200 cm, limited to one third of the
shortest box side to leave openings. Beams sit inside the fitted bounds.
Each tier keeps its own edges, including shared boundaries. The frame
uses an opaque lit material with flat normals, no UVs and no images.
Optional solid or textured ground uses its own lit material. Other
building appearances retain their previous lighting. The viewer controls
lights, shadows and any replacement materials.

Versions 5 and 6 record the width and sRGB color, with 288 vertices and 144
triangles per box. The optional ground adds four vertices and two
triangles. Batch references follow the same box order as version 4.
Standard wireframe exports use version 6. The JSON field `wireframeBoxes`
is Base64 of one 32-byte record per fitted box in ascending one-based
box ID order. Each record contains eight little-endian Float32 values
giving center XYZ and half-size XYZ in local meters, then the unit
horizontal axis XZ. Up is +Y and the third axis is the first crossed
with up. The 1 MiB metadata limit includes these records. Use
`buildingBatches` to recover triangle order within each mesh. Ordinary
viewers can use the baked surfaces directly. Version 5 has no records.
Older SDK readers may reject version 6. Allow for the increased geometry
when setting import limits.

### Point Cloud USDZ

Request a complete prepared selection and supply its matching capture identity.

```swift
let cloud = EarthPointCloudSettings(spacing: .four, sizeCentimeters: 150, shape: .diamond)
let plan = try await exporter.preflight(
    collection: collection, destination: destination, options: cloud.options,
    optimization: .init(pointCloud: cloud), identity: identity)
```

A sparse grid follows the rotated selection in meters. Clip the prepared
triangles to cells, including partial boundary cells. For each occupied cell
choose the visible clipped triangle centroid nearest its center, breaking
ties by position and color. Sample the source tint and texture at that
position. Masked samples below the alpha cutoff contribute nothing.
Blended sources are unsupported. Sampling does not recover hidden surfaces.

Spacing can be 1, 2, 4, 8 or 16 m. Marker width can be 5–800 cm.
A diamond uses 8 triangles, a round icosahedron 20 and a cube 12.
Markers can overlap and extend past the boundary. Each group of at most
16,384 samples uses a single lit triangle mesh. The default material uses
one sRGB texel per sample on a 128 × 128 PNG. Pass a packed 24-bit
`solidSRGB` color to omit the palette and UVs. Version 14 metadata stores
`optimization.pointCloud` and `pointCount`. The reader validates the
layer topology counts, material, options and palette dimensions. Each
marker is baked into the mesh. There is no native USD Points primitive.

### Heightfield USDZ

Use a complete preparation and the matching capture identity. The explicit
profile replaces the original surface with a lit mesh in local meters.

```swift
let field = EarthHeightfieldSettings(spacing: .eight, heightPercent: 100)
let exporter = EarthUSDZExporter(geometry: generator)
let plan = try await exporter.preflight(
    collection: collection, destination: destination, options: field.options,
    optimization: .init(heightfield: field), identity: identity)
let result = try await exporter.export(plan: plan, fileURL: output)
```

The sampler keeps the highest triangle at each 0.5 m sample across source
parts. A centered grid follows the selection rotation with 4, 8 or 16 m
spacing. Each node takes the median of observed heights in its neighborhood.
The outermost nodes can fall up to half a spacing inside the selection.
Quads require four observed nodes. A fully empty result fails explicitly.
On the continuous sheet, vertical walls become slopes. Overhangs and lower surfaces under bridges
cannot be represented. Source opacity and imagery do not affect the heights.

Scale relief above the lowest sampled elevation from 0 to 150 percent.
At 100 percent no additional vertical scale is applied. The default gradient
maps the original minimum and maximum to a five-texel PNG, even when flat
at 0 percent. Set `solidSRGB: 0x0080FF` for one opaque sRGB color without
a texture.

Optional smoothing applies to every Heightfield appearance.

```swift
let smoothed = EarthHeightfieldSettings(spacing: .four, smoothing: .medium)
```

Omit `smoothing` to keep the original medians. Choose `.light`, `.medium`
or `.strong` for 1, 4 or 16 simultaneous averaging passes. Each pass
moves a node one eighth of the way toward each of its four neighbors,
summing the changes before updating any elevation. Only edges of complete
cells participate. Missing connections contribute no change. Flat regions
remain flat away from transitions. Smoothing can lower peaks, raise valleys
and remove narrow features. The same strength covers a wider area when
grid spacing increases.

The filter keeps horizontal positions and the original triangle diagonals.
Normals and gradient colors follow the filtered heights. The gradient range
and the reference elevation for scaling and terraces stay tied to the raw
medians. The projected image and planar UV mapping stay fixed. Contour
tracing and terrace slicing use the filtered elevations before scaling.
These appearances can gain or lose geometry as their crossings change.

Set at most one of `solidSRGB`, `texture`, `wireframe` and `contours`.
For the gradient, solid or projected surface, optionally specify
`terraceStepMeters` to turn the slopes into steps.

```swift
let terraces = EarthHeightfieldSettings(
    spacing: .eight, heightPercent: 60, terraceStepMeters: 10)
```

Choose 1, 2, 5, 10, 20 or 50 meters. The SDK rounds the continuous
surface to the nearest step above the sampled minimum, rounding ties
up. It clips triangles at the half-step boundaries and joins the level
faces with vertical walls. A shared edge exactly at a boundary gets
one wall only if the faces lie in different bands. Missing cells stay
open. Grid spacing controls horizontal sampling independently of the
step height. Scaling happens last, so the example produces 6 m rises.
At 0% the walls disappear and the gradient retains its elevation bands.

Each layer contains up to 1,048,576 vertices. Preflight counts the
generated vertices and indices across all layers. Each layer uses the
same lit material and shares the ramp or projected PNG when present.
The overhead projection repeats edge colors down the vertical walls.
Smaller steps increase geometry on steep slopes. Omit `terraceStepMeters`
for a continuous sheet or when selecting a line style.

For a projected color image, use the following settings.

```swift
let textured = EarthHeightfieldSettings(
    spacing: .four, texture: .init(longEdge: 2048, extendNearest: true))
```

The PNG spans the centered grid in its rotated orientation. Its longer
edge can be 256, 512, 1024, 2048 (default) or 4096 pixels. The other
edge follows the grid aspect ratio. UVs stay fixed as height changes.
This overhead projection can stretch colors across steep slopes.

With the default `overhead` projection each pixel takes the highest visible
source sample across parts, including
the material tint, vertex colors and base color image. Alpha masking
can reveal lower samples. Blended materials are unsupported. By default
the nearest observed color fills unsampled pixels. Set `extendNearest`
to `false` to leave them light gray. Neither choice creates geometry
at missing cells. A projection with no visible colors fails explicitly.

For wall colors on slopes, select 3D surface projection on a continuous
sheet. The generator matches each pixel to a nearby captured triangle
at the sheet elevation after optional smoothing and before vertical
scaling. A flattened export retains the same colors. The texture size,
UVs and missing pixel choices are the same as for overhead projection.
The search is local, so displaced or missing walls can leave gaps.
Extending colors can stretch them across those gaps. Terraced sheets
support overhead projection only.

```swift
let surface = EarthHeightfieldSettings(
    spacing: .eight,
    texture: .init(longEdge: 1024, projection: .surface3D),
    smoothing: .light)
```

For an open Wireframe Grid, choose the line width in centimeters and a
packed sRGB color. The defaults are 25 cm and white.

```swift
let grid = EarthHeightfieldSettings(
    spacing: .eight, heightPercent: 60,
    wireframe: .init(widthCentimeters: 75, sRGB: 0xEF8844))
```

Each complete cell contributes its four perimeter edges. Adjacent cells
share a single run. The grid has open centers and no diagonal beams.
Solid grids omit UVs and textures. The lit, opaque beams meet at square joints. The width
(5–200 cm) is measured from above and the same thickness is applied
vertically. On steep slopes the perpendicular thickness is smaller.
The outer beams project half a width beyond the outer grid nodes.

Preflight counts six quads per joint plus two per unique edge. Each
edge replaces two joint faces with four beam faces. The SDK stores
connections and positions in memory and generates meshes in layers of
up to 16,384 joints. A run crossing a layer boundary belongs to its
west or north joint. Choose wider spacing to reduce file size.

For colors sampled along the rows and columns, supply `wireframeColors`
alongside `wireframe`. Use the field's `options` when calling preflight.

```swift
let sampledGrid = EarthHeightfieldSettings(
    spacing: .eight, heightPercent: 100,
    wireframe: .init(widthCentimeters: 75, sRGB: 0xC6C6C6),
    wireframeColors: .init(extendNearest: true))
```

Each beam uses eight samples including the shared ends. Colors follow
the smoothed grid before vertical scaling. Extension fills missing samples
along connected grid edges. The wireframe sRGB color fills disconnected
areas with no samples, or all gaps if extension is off. Each layer uses
UVs and a lit 512 × 512 PNG (1 MiB decoded). Triangle counts stay the same.

Contour Lines follow horizontal slices of the filled heightfield. Choose
an interval of 1, 2, 5, 10 (default), 20 or 50 meters. Line width and color
use the same units and defaults as Wireframe Grid.

```swift
let contours = EarthHeightfieldSettings(
    spacing: .four, heightPercent: 100,
    contours: .init(intervalMeters: 5,
                    line: .init(widthCentimeters: 65, sRGB: 0x7EEBFF)))
```

Levels are multiples of the interval in unscaled local Y coordinates.
They are relative to the model's coordinate system and carry no survey
datum. Height scale moves their centers vertically above the sampled
minimum. Zero percent produces a flat map with the same outlines.

The SDK slices each triangle above its minimum through its maximum.
Flat triangles and point contacts produce no segments. Adjacent triangles
share intersection points. A ridge at an exact level is included once.
Only complete cells contribute. The SDK reports a requirements error if
the selected area and interval produce no lines.

Lit rectangular beams meet at bends. Sharp or very short turns shorten
the joins. Branches and open ends have caps. Nearby contours may overlap
at large widths or low height scales. The paths remain in memory while
the SDK writes layers of up to 16,384 segments. Preflight counts four
quads per segment and one per cap. Solid lines omit textures and UVs.

For colors sampled from the original 3D mesh, set `surfaceColors`.

```swift
let sampled = EarthHeightfieldSettings(
    spacing: .eight,
    contours: .init(intervalMeters: 5,
                    line: .init(widthCentimeters: 75, sRGB: 0xC6C6C6),
                    surfaceColors: .init(extendNearest: true)))
```

Each joint searches nearby source triangles before height scaling.
Distance is measured in grid spacings horizontally and meters vertically,
with a maximum combined distance of one. The closest eligible point supplies
material tint, interpolated vertex color and the original texture sample.
Masked samples below cutoff are skipped. Blended materials are unsupported.
A coarse or smoothed contour can miss the wall or pick up a neighbor.
With extension enabled, missing colors come from the nearest sampled joint
by distance along connected segments. Otherwise, or when the whole run
lacks samples, the joint uses `line.sRGB`.

Each layer has a lit material and a 256 × 128 PNG. Two adjacent texels
per segment interpolate the joint colors along the beam. The geometry and
triangle count are unchanged. Preflight charges 128 KiB of decoded image
memory per layer. The joint index and gap filling also use working memory.

The destination budget includes the output mesh and the decoded ramp
or projected PNG when present. The fine grid uses temporary storage as
needed. The coarse grid, mesh and projection canvas must fit in memory.

Version 8 retains the gradient and solid profiles. Version 9 records the
projected texture settings under `optimization.heightfield.texture` and
checks the PNG dimensions on reopen. Version 10 stores the wire settings
under `optimization.heightfield.wireframe` and the intersection count in
`heightfieldWireNodeCount`. Version 11 stores the interval and line style
under `optimization.heightfield.contours` and the total segment count in
`heightfieldContourSegmentCount`. Version 12 stores
`optimization.heightfield.terraceStepMeters` and
`heightfieldTerraceLayerCount`. Version 13 adds
`optimization.heightfield.smoothing` with `light`, `medium` or `strong`
and retains the selected appearance's settings and counts. Sampled Contour
Lines use version 15 with or without smoothing and record
`optimization.heightfield.contours.surfaceColors.extendNearest`.
Sampled Wireframe Grid uses version 17 with or without smoothing. It
records `optimization.heightfield.wireframeColors.extendNearest` and
retains `heightfieldWireNodeCount`. Neither sampled line style supports
Compact geometry. Version 18 identifies a filled sheet with
`optimization.heightfield.texture.projection` set to `surface3D`, with
or without smoothing. Omitting that key selects overhead projection
and retains the existing version.
Other Standard appearances without smoothing keep versions 8–12.
All store the source identity, credits and
delivered counts. The zero optimization error field does
not estimate sampling error. Older SDK readers may reject newer versions.

When reopening a generated file, supply import limits appropriate to the
available memory and the delivered geometry and texture counts.

### Voxel Grid USDZ

Use a complete prepared capture with its matching identity. Both styles
produce lit surfaces. Choose `.solid(sRGB: 0x0080FF)` for a uniform opaque
color without textures. Appearance is stored as `solid_0080FF` in this
example. Existing `clay` values keep their original material.

```swift
let grid = EarthVoxelGridSettings(size: .four, appearance: .sampledColors)
let exporter = EarthUSDZExporter(geometry: generator)
let plan = try await exporter.preflight(
    collection: collection, destination: destination, options: grid.options,
    optimization: .init(voxelGrid: grid), identity: identity)
let result = try await exporter.export(plan: plan, fileURL: output)
```

Cell edges measure 1, 2, 4, 8 or 16 meters. Whole cells are centered in
the requested rectangle and follow its rotation. A narrow remainder
at each edge is omitted. Vertical steps start at local zero. Intersect
triangles with cells across prepared model boundaries and remove faces
between touching cells. This samples the surface and leaves unseen
interiors empty. Walls, trees and terrain participate. Separate objects
may merge within a cell. There is no building detection or ground plane.

Sampled Colors averages surface samples in linear light by clipped area.
Each visible cell maps to one texel on a 128 × 128 PNG. Solid converts the
selected 24-bit sRGB value to linear light. Masked surfaces use the sampled alpha cutoff.
Blended source materials are unsupported. Version 7 metadata retains
`optimization.voxelGrid` and `voxelCount` (cells with exposed faces).
Each layer contains one mesh for up to 16,384 such cells. The optimization
error field does not measure the displacement introduced by voxelization.
Older readers may reject this version.

Finer cells increase face count, working memory and archive size. The
sparse grid estimates 256 bytes per occupied cell and budgets one eighth
of physical memory. Larger selections can also reach the selected
destination limits or ZIP32 capacity. Increase cell size or reduce the
selection if preflight fails.

### Compare building deliveries offline

Use `EarthBuildingDelivery` with an existing, complete SDK version 2
USDZ of Building Boxes or Stepped Buildings baked with Light Gray or
Extend Nearest Pixel. Supply a new folder in an existing writable
directory and keep the input unchanged during the operation.

```swift
let batches = try await EarthBuildingDelivery().write(
    source: buildingsURL, destination: comparisonFolder
)
```

For a folder named `Comparison`, the writer publishes these files together after validation.

- `Comparison.usdz` has one mesh per spatial region. Its shared atlases
  are cropped to their used extent within 2,048 px. Each tile contains
  the original box image with its baked gutters. The new UVs address
  the same pixels. The experimental archive uses `messEarthBuildingIndex`
  in the root layer instead of the SDK's individual mesh schema. Use a
  standard USDZ viewer. `EarthUSDZExportReader` accepts the original.
- `Comparison.messearth` and `Comparison.messearthcompact` contain the
  same v4 city. They keep geometry fixed at all four levels. Native uses
  512 px sheets with replicated tile borders. Overview, Distant and
  Medium average the native pixels to 64, 128 and 256 px respectively.
  City materials are opaque and unlit. Fine details may blend at a distance.
- `building-index.json` preserves source metadata and the mapping from
  each spatial region to its source boxes and groups. This is also the
  payload of the Base64 USDZ marker. Region IDs start at 1 and correspond
  to USDZ mesh ordinals starting at 0. For each region, `usdz` lists
  boxes in triangle order and `city` lists the same boxes by one-based
  page mesh ID. Each entry spans 12 triangles and records its top-left
  pixel offset at full resolution. Keep this file with the packages if
  individual box identification matters.

This experiment admits up to 512 MiB of source data and 1 GiB of decoded
input textures. Padding can increase memory use. A whole building must
fit one region. Each region must fit one USDZ atlas, up to 48 city sheets
and the city page byte limits. The writer uses temporary files and hard
links in the destination parent. It fails if the output already exists,
a stack cannot fit, or the input uses cutouts or another unsupported profile.

#### Optional ground for the comparison

To include a ground plane, create `EarthBuildingDelivery(geometry: generator)`
and pass one of these `ground` arguments to `write`. The default is `.none`.

- `.solid(sRGB: 0x303742)` uses a packed 24-bit color.
- `.textured(prepared: folder, longEdge: 4096, extendNearest: true)`
  reads the matching complete preparation offline, one model at a time.
  The long edge accepts 256 through 4,096 pixels. Set `extendNearest` to
  false for light gray gaps. A mismatched source or an entirely unobserved
  plane fails the export.

Both modes place an opaque, unlit surface at the estimated street
elevation across the original rotated selection. The sampled version
projects surfaces with at least 0.7 upward facing cosine and elevations
from 8 m below to 12 m above street level. For double-sided surfaces
the test uses the absolute cosine. The closest surface to street level
wins. This heuristic can show low roofs, vegetation, bridge decks and
aerial imagery embedded in source textures. The surface stays flat.
An observed texel indicates a projected sample, not a verified road.

The USDZ adds one named **Ground** mesh and material after the building
batches. Its four vertices and two triangles do not affect the building
index. Both city encodings use separate, matching ground regions. Large
images split into tiles with at most 1,024 pixels per side before adding
a 16-pixel filtering border from adjacent samples. A single tile needs
no border. All levels keep the same placement and geometry.

With ground enabled the embedded index and `building-index.json` use
version 2. The `ground` record holds the style, zero-based USDZ mesh
ordinal, city region IDs and pixel dimensions. Solid ground records
the packed sRGB integer and zero dimensions. Textured ground records
the observed pixel count before filling. The unchanged `source` fields
describe the original building delivery. Ground disabled retains version 1.

### Building identity in a standalone city

New building deliveries include `buildingLayout` inside the v4 city manifest.
Compact includes the same manifest bytes. The existing manifest size limit
and digest cover the entire layout. No neighboring files are needed to
interpret the city. The comparison folder's separate index also describes
the USDZ and texture placements.

Layout version 1 declares fixed geometry. The `regions` array lists building
regions in catalog order, each with its numeric `id` and a `city` array.
Entry zero corresponds to mesh ID 1. Each entry lists ordered integer
`box` and `group` pairs, one per 24 vertices and 12 triangles. Both ID
spaces start at one and are contiguous. Each box occurs once. A building
group may span sheets within one region. The remaining regions are
ground, in `groundRegionIDs` order. Each contains one horizontal quad.
Within a region, draw order, vertex bytes and index bytes stay identical
across all levels. A missing layout makes no claim about building identity.

### Convert a delivered static GLB

Call `EarthStaticGLBUSDZConverter.write(_:name:destination:)` on an import
worker with a new USDZ destination. The result reports the partition, surface
and triangle counts and the attributions. Keep the original GLB for editing
its authored graph or accessing source-specific metadata.

The converter accepts a single static mesh with an optional translated parent,
or a complete, unoptimized combined Earth GLB with full export channels. The
profile requires triangles, authored normals and first-set UVs, and one opaque
unlit material per primitive. It supports embedded base-color images with matching
wrap axes and linear filtering. A texture combined with vertex colors requires
a uniform effective tint per surface. The converter uses the default
`EarthImportLimits` budgets. A source outside this profile throws
`EarthStaticGLBOutsideProfile`. Invalid input, failed writes and cancellation
propagate separately. The destination appears only after the archive is complete.

Combined conversions preserve selection IDs, spatial partitions, capture identity
and attribution in the Earth USDZ metadata. `sourceProfile` describes preparation
and `glbDestinationProfile` records the delivery profile embedded in the GLB.

### Read an exported USDZ

```swift
let reader = EarthUSDZExportReader()
let delivered = try await reader.read(fileURL: exportedUSDZURL)
// Convert the immutable meshes/materials into host GPU resources.
```

The caller owns authorization and keeps the file unchanged until the worker
returns. This reader supports the current USDZ dialect written by
`EarthUSDZExporter`, including optimized deliveries. It is not a general USD
importer. It reads actual archive geometry, embedded images and appearance;
it does not look up the original capture, preparation or an external native SDK.
Returned `EarthCapture.sourceFiles` retains the complete original USDZ bytes.

The root and dependency inventory, stored/aligned ZIP32 headers and CRCs are
checked. The known shader/property/primvar contract is validated explicitly;
unknown graphs fail without placeholder materials. Native Model I/O geometry
never leaves the worker. UVs return to the SDK's top-left convention. Raw RGBA,
base factors, unlit/sidedness, alpha masks/blending, wraps and mip intent survive.
The reader also accepts optional USD `displayName` metadata on mesh and material
prims. It keeps those source labels while using the prim paths for binding. A
scalar `inputs:metallic` authored on the unlit zero-specular shader is retained
as an editable source value.
The scalar appearance arrays are scanned without a per-scalar substring array.
When normals were omitted, the reader generates flat face normals in double
precision and admits the expanded vertex count against `maximumVertices`.
Positions, corner order, colors and UVs stay intact. Zero-area faces without
normals fail explicitly.

Default SDK reader admission is 512 MiB source, 2m decoded vertices, 2m triangles,
100,000 native nodes, 8192px textures and 256 MiB base texture pixels. The first
root text is bounded to 8 MiB, each appearance layer to 32 MiB and each encoded
image to 128 MiB. Callers can select other source, geometry, node and texture
ceilings through `EarthImportLimits`.
Native scratch, original bytes, material arrays and host/GPU copies add memory;
these limits are not a peak-RSS promise. Oversized, corrupt or unsupported exports
fail explicitly and the file remains intact. Cancellation is cooperative around
native loading and within Swift loops.

### Bounded capture and in-memory collections

`EarthCaptureSession` combines acquisition and decoding under explicit aggregate
budgets. These older APIs remain available for clients choosing immutable byte
collections. For large captures, use durable acquisition and file-backed preparation.

```swift
let center = try EarthGeographicOrigin(latitude: 39.1026327, longitude: -84.515172)
let request = try EarthCaptureRequest(
    center: center, widthMeters: 200, depthMeters: 200,
    maximumSourceRequests: 1024, maximumSelectedTiles: 512
)
let limits = EarthImportLimits(
    maximumVertices: 4_000_000, maximumDecodedTextureBytes: 512 * 1024 * 1024
)
let session = EarthCaptureSession(apiKey: suppliedKey, limits: limits)
let capture = try await session.capture(request: request) { progress in
    // Deliver throttled presentation updates to the host's UI actor.
}
let rootFile = try await EarthCaptureStore().save(
    capture: capture, directoryURL: newFolderURL
)
```

For inspection before native mesh decoding:

```swift
let check = try await session.precheck(
    request: request, recoveryDirectoryURL: newRecoveryFolderURL
)
// Compare selectedTileCount, plannedSourceRequests and optional geometry with host budgets.
if check.hasReusableSources {
    let capture = try await EarthCaptureImporter(limits: limits)
        .importPrechecked(precheck: check)
    // No further network requests.
}
```

Precheck starts a Google session and consumes metadata requests. Geometry
inspection downloads complete GLBs, reads declared scene/accessor counts and
embedded image headers, and accounts for repeated placements and flat-normal
expansion. Incomplete counts are lower bounds. Estimates do not replace full
validation or guarantee peak memory: geometry estimates cover CPU vertices and
indices; texture estimates cover base-level RGBA, excluding mipmaps, decoder
scratch space and GPU copies.

Hosts retain snapshots and optional recovery directories explicitly.
`matchesSelection` permits reuse when only budgets change. A completed precheck
retains complete sources even if estimated geometry exceeds the import budget;
an interrupted one retains its last completed checkpoint and interruption reason.

For durable recovery, also pass `recoveryDirectoryURL:` to `capture`. Its parent
must exist and the folder must be new. Each selected GLB is written before an
atomic `tileset.json` checkpoint. The original error still throws; import the
checkpoint offline to recover completed tiles. `capture.incompleteReason`
survives source-folder save/reopen. Traversal completion clears the marker before
decoding, so later budget failures or decoding cancellation leave complete sources.

For source-only sections, call `EarthCaptureImporter.prepareCollection(fileURL:)`,
`prepareCollection(precheck:)` or `prepareCollection(sourceFiles:rootSourcePath:)`.
Decode with `importSection(_:)`; save all or a `collection.selecting(ids)` subset
with `EarthCaptureStore.save(collection:directoryURL:)`. Planning precedes aggregate
mesh decoding, but these byte-backed APIs retain their source/collection bounds.

## Capture and output contracts

### Raw acquisition and geographic selection

`EarthSourceAcquisition` selects sources from a geographic center, footprint and
requested geometric error. Selection and output preparation are separate; a
download never silently lowers requested detail to fit an output budget.

Both `EarthDownloadRequest` and `EarthCaptureRequest` take `rotationDegrees`
between 0 inclusive and 360 exclusive, clockwise from north. For example,
at 90° the width runs north–south. The default is zero. North-up downloads
omit this field when encoded, and requests without it decode as north-up.
Rotation participates in resume identity, prechecks and paired detail selection.
For local boxes and spheres the SDK projects bounds onto the two selection
axes. Geographic regions and large surface bounds use the rotated footprint
in a Mercator plane scaled at the center, with conservative coverage near
poles. Model axes, origin, raw payloads and placement stay unchanged.

### Missing detail during raw acquisition

`EarthDownloadRequest.detailPolicy` defaults to `.strict`. Always scan at
the desired geometric error. `EarthDetailAvailability.status` describes this
target even when the request permits exceptions. Use `report.supports(_:)`
to decide which choices to offer after the scan. Require explicit consent
before choosing either partial policy.

- `.allowGaps` omits terminal GLB placements above the target error. It
  requires usable target detail when blockers are present.
- `.bestAvailable` retains those terminal placements at their native detail.
  It cannot fill areas with no source content.

Both policies preserve ADD content and the normal REPLACE traversal, source
coordinates and original GLBs. Empty selections, incomplete evidence, access
failures and corrupt payloads remain errors. A partial request can continue
the checked root at the same target when the scan supports that policy.

The journal records each exception by sanitized placement, including its
bounds and transform. `EarthSourceArchive.detailExceptionCount` counts those
placements in the current traversal. A resume recomputes exceptions. A
subset filters the ledger to intersecting bounds. The same policy is
required for resume and extraction. A complete archive may intentionally
contain gaps. Its completion state describes the transfer.

Strict requests retain their original wire format. Partial requests
encode `partialDetail` with `target` and `policy` in place of
`maximumGeometricErrorMeters`. Strict-only readers reject these requests.
The flattened source manifest includes the policy and exception count in
its extras. A host should retain the chosen policy alongside exported
assets because downstream viewers need not display capture metadata.

### Pausing a metadata check

Use `checkPausableAvailability(request:continuing:pauseRequested:updates:)`
for interactive checks. The scan visits siblings near the center first.
Return true from the pause callback to stop opening new branches after
the current request. Cancellation still discards the scan. A scan that
finishes before another branch is needed returns a completed report.

A paused report has `isPaused` set and status `.incomplete`. Regions with
zero placements mark unchecked branches. They block crop candidates but
do not count toward `verifiedPlacementCount`. Preview `suggestedCrop()`
and require `rechecking(_:)` to return `.available` before accepting it.
The bounded search may miss a larger crop or find none.

To continue, pass the same request to the same acquisition with
`continuing: true` within three hours of the original start. Replace the
previous drawing as updates replay. The request count is cumulative.
The cache retains the root within the 64 MiB budget. Evicted child
documents may require another request. Changed fingerprints fail the scan.

For a paused report with verified placements, call
`createVerifiedArchive(directoryURL:)` and use the returned archive’s
request and directory with `download` and `resuming: true`. This keeps the
original bounds with `.allowGaps`. The version 2 journal pins sanitized
metadata fingerprints. Each transfer revalidates the hierarchy and skips
unchecked branches and coarser placements. The exception count includes
skipped metadata references, not a count of their unknown descendants.
Older readers reject these journals. Ordinary checks and downloads still
use the existing APIs and version 1 journals.

### Metadata-only availability

Use an authorized acquisition session to check a single download target.

```swift
let report = try await acquisition.checkAvailability(request: region)
if report.status == .available {
    let archive = try await acquisition.download(request: region, directoryURL: newFolder)
    // Keep archive for local preparation.
} else if report.status == .detailUnavailable,
          let suggestion = try report.suggestedCrop() {
    let preview = try report.rechecking(suggestion)
    // Present the proposal for approval before changing the requested area.
}
```

The scan uses the request observer and loads only JSON. It creates no archive.
By default it follows all relevant branches without a request-count cutoff.
Callers with an explicit usage policy can supply a positive
`maximumMetadataRequests` including the root. Unloaded branches that need
additional requests make the affected selection incomplete. Cache hits
consume no requests. Each scan retains up to 64 MiB of JSON in memory,
evicting oldest entries first. Each reference uses its own placement and
refinement. The document cache ends with the scan.

The `updates:` overload awaits ordered batches of newly discovered regions
and a cumulative request count. A batch may contain only a count update.
Region bounds can overlap. Discard provisional results on error or
cancellation and use the returned snapshot for the final status.
Cancellation, transport errors, invalid metadata and exceeding 100,000
visited nodes throw.
An acquisition actor accepts one scan or download at a time.

Keep the same `EarthSourceAcquisition` actor from the check through the
next download or resume. It holds one decoded root tileset in memory for
up to three hours from scan start, measured on a continuous clock. This
continues the [Google 3D Tiles session](https://developers.google.com/maps/documentation/tile/create-renderer)
without requesting the root again. The public report contains no session
tokens. The check must support the chosen policy for the transfer area, directly or by
local reevaluation at the same detail, including an approved crop.

A new check discards the old root. Incomplete, uncovered, failed and
cancelled checks leave no root to reuse. A transfer consumes the root once,
including when interrupted. A different acquisition actor, an expired root
or an incompatible selection uses the normal fresh-root path. Child JSON
is requested again and all source and journal checks still apply. A failed
child request follows normal interruption handling without an automatic
retry. Request observers count the root during the check. The archive's
`sourceRequests` counts only requests made during acquisition.

A complete traversal reports no coverage when no GLB placements were selected.
Available means the selection passes the detail rule. This cannot establish
continuous ground coverage, visual quality or future network success. Region
bounds are approximate geographic envelopes in degrees and may overlap.
Additive parent content can exceed the target without blocking refinement.
Use `blocksDetail` for blockers. A west longitude greater than east wraps.

Keep the snapshot transient. On a worker, use `status(for:)` or
`rechecking(_:)` for edits at the same target. The latter returns updated
regions with zero new requests. Entering a previously skipped branch yields
incomplete. Check another target separately. The snapshot contains no access
URLs. A fresh download always uses current metadata.

For a blocked selection below 85° absolute center latitude, the optional
crop search considers up to 128 rectangles in the original local Mercator
plane, retaining rotation and detail. It checks dimensions rounded inward to
centimeters, with a minimum of one meter per side. It favors retained area,
then smaller center shifts and less aspect ratio change. A nil result gives
no guarantee that all possible crops would fail.

### Raw acquisition limits

Raw acquisition has no aggregate request, tile, source-byte, vertex, texture,
node-count or model-count ceiling. Payloads stream serially to disk, are hashed
and atomically published. Metadata has a separate **16 MiB JSON limit** with
bounded nesting, endpoint, cycle, structural and GLB-container checks. Disk
space, connectivity, service quotas and available source detail can interrupt it.

Dimensions above 5 km are supported using a conservative WGS84 surface footprint,
including wrapped longitude and poles. Intersecting tiles are retained whole, so
edge geometry can extend past the requested rectangle. Mesh clipping and exact
building boundaries are not implemented. Width must fit within one Earth
circumference and depth within half a circumference; dimensions and geometric
error must be positive and finite.

Archives retain original GLBs, sanitized hierarchy metadata, a SQLite job journal
and, on completion, a local `tileset.json`. Keys, service URLs and session tokens
are excluded. An OS lock prevents concurrent writers. Depth-first traversal keeps
one bounded metadata tree per active hierarchy level; the final manifest streams
from journal rows.

Resume uses the checked root when eligible, otherwise it requests a fresh
root. It revalidates the hierarchy and reuses SHA-256-validated payloads.
Interrupted files restart from byte zero. Changed hierarchy or advertised source
versions require a new archive, preserving earlier files. Unadvertised server
changes at an identical URI cannot be inferred locally. Completed archives are
immutable; preparation writes separate results.

### Preparation and appearance

`EarthModelPreparer` inspects one payload at a time, sorts placement records on
disk, and writes/releases each bounded model through a paged catalog. There is no
whole-capture source-byte/node or 64-model ceiling on this path.

A versioned `EarthPreparationProfile` freezes geometry/index, texture, source
working-set and placement targets. Reaching a packing target starts another
model. [Defaults](#default-limits) include **2,000,000 vertices** and **256 MiB
base-level RGBA textures per model**. A different profile creates a new offline
result. Failed/cancelled jobs retain completed models and the entire raw download;
unsupported source decoding leaves acquisition **Downloaded**.

When one source exceeds geometry/index targets, preparation partitions triangles
into derivative GLBs. It retains material assignments, original image bytes and
sampling when no texture split is needed, normals, baked UV/node transforms and
tile placement. Repeated placements reuse source parts. Parts share one origin;
derivatives remain inside the preparation folder, separate from standalone delivery.

Geometry subdivision admits at most **128 MiB source GLB**, **2,000,000 prepared
source vertices** (including flat-normal expansion) and **6,000,000 source
indices**. These source working-set limits are independent of destination budgets.
Compressed topology is checked before native decoding using encoded counts.
Edgebreaker uses a conservative three-corners-per-face point bound, so it can
reject a mesh whose final merged point count would fit. Admission does not bound
every Draco allocation or isolate native decoder failures.

Oversized textures can split into full-resolution lossless PNG crops. Triangles
are clipped in baked UV space; repeat, mirrored-repeat and clamp are handled per
axis. Bilinear crops have one-pixel gutters, including wrapped image neighbors.
The path preserves material factors, straight alpha, interpolated colors and
placement. JPEG samples are decoded then encoded as PNG without resizing.

Texture subdivision admits **8-bit RGB/grayscale samples**, at most **16,384 pixels
per edge** and **256 MiB decoded RGBA**. Unsupported pixel layouts, insufficient
room for gutters, and excessive repeat/clip work fail explicitly. The crop cache
is bounded. Exact nearest-sampling ties at texel edges remain subject to Float UV
precision.

The profile's `EarthPreparationAppearancePolicy` controls cropping behavior:

| Appearance policy | Texture cropping and lighting |
| --- | --- |
| `.preserveAppearance` (default) | Supports non-mipmapped nearest/bilinear crops for unlit or constant-normal lit triangles. Rejects cropped mipmaps and changed lit-normal interpolation. |
| `.optimizedCopy` (explicit opt-in) | Retains the requested mipmap filter while renderers regenerate mipmaps per crop. New clipped normals use normalized interpolation, with a geometric-normal fallback for a zero interpolant. Seams, distant filtering and smooth lighting can change. |

Both policies retain full-resolution decoded base pixels and leave originals
untouched. Unusable degenerate clipped surfaces still fail. Optimization grants
permission when subdivision needs it; it does not assert every model changed or
promise a smaller encoded file.

New profiles use v2. Existing v1 profiles decode with `.preserveAppearance` and
cannot declare optimization. The policy survives derivatives, model folders and
combined GLBs; imported captures/collections expose `preparationProfile` so hosts
can display the recorded notice. See the
[native and texture preparation reference](NATIVE_PREPARATION.md)
for implementation limits.

### Coordinates and generated normals

Local coordinates use meters: **East +X, Up +Y, North -Z**. Geographic origin
subtraction and transforms use Double precision before conversion to float
vertices. Parts must retain their shared placement rather than being centered
independently.

Aligned model manifests store `messEarthKitSharedOrigin`. The importer validates
and uses that exact Double frame instead of reconstructing it through an
ECEF/geographic round trip. Invalid declared origins fail; third-party tilesets
derive their frame from bounding volumes.

When source normals are absent, flat normals use double-precision source edges
before output-position rounding and the inverse-transpose node transform.
Exactly zero-area source triangles are omitted individually during this step;
small nonzero triangles remain. A tileset payload containing only such omitted
triangles contributes its omission count without blocking usable geometry in
other payloads. Standalone GLBs and tileset imports without usable
triangles still fail, as do empty scenes and malformed or non-finite attributes.
Raw GLBs remain unchanged.

`EarthCapture.omittedDegenerateTriangleCount` reports omissions, also retained in
derivative/combined GLB extras as `messEarthKitOmittedDegenerateTriangleCount`.
Subdivision records the source count once across its parts; repeated placements
count independently. The integration probe includes it in JSON output.

### Combined GLB output

`EarthCaptureStore` saves aligned model folders. `EarthGLBExporter` writes one
standalone GLB for a selected collection, retaining independent meshes/materials,
embedded images, sampler/mipmap settings, vertex colors, normals, UVs and shared
placement by default. It streams one prepared model at a time. Geometry uses
ordinary uncompressed glTF; output can be larger than compressed downloads.
The exporter does not weld meshes or resize images.

| `EarthGLBExportOptions` | Included data |
| --- | --- |
| `.full` (default) | Positions, triangle indices, normals, vertex colors, UVs, materials and images. |
| `.untextured` | The same vertex data and materials, without images. |
| `.minimal` | Positions and triangle indices. |
| Custom value | Select normals, colors, UVs, materials and images individually. Textures require UVs and materials; inconsistent choices fail. |

Placement, capture identity when supplied, and attribution survive all options.
Omitted vertex channels occupy no binary space; omitting textures makes the output
texture estimate zero. Source loading still uses the collection's original bounded
profile. Omitting normals, colors or materials can change shading, tint or sidedness.

The output records these keys under GLB `extras`:

| Key | Contents |
| --- | --- |
| `messEarthKitCombinedAsset` | Origin, source/profile identifiers, selected model IDs, individual attribution and full/subset/partial coverage. Optimized GLB also records `optimization` with profile, source/output counts and maximum error. |
| `messEarthKitCaptureIdentity` | Chosen name, full-precision request (center, ellipsoid height, dimensions, geometric error) and detail name. Supply `EarthCaptureIdentity` to preflight; reopen through `EarthCapture.identity`. |
| `messEarthKitExportOptions` | Included attributes/materials/images, alongside the texture-mode marker. |

Preflight checks aggregate geometry, textures, objects/accessors, encoded size and
JSON working set before output. It enforces the
[GLB container's 32-bit length](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#glb-file-format-specification)
and the importer's 16 MiB JSON bound. Use separate models if a combined selection
exceeds the consumer's limits.

### Destination safety and retention

The SDK can write an optional `.glb.info.json` containing a model
summary matched by GLB size/SHA-256, geographic origin, saved capture identity
(name, full-precision centre, dimensions and detail) and an optional PNG.
Use `EarthGLBExporter.exportWithInfo` for the pair or `export` for just the GLB.
See [the companion contract](GLB_INFO.md) for fields, resource limits and consumer
behavior. Companion failures retain the published GLB and report a warning.

Prepared-collection save/export requires a new destination outside its raw/prepared
archives. Existing destinations are never replaced. Model-folder exports copy
original files rather than hard-linking them. Failed/cancelled saves remove their
own incomplete output; GLB writes remove their staging file. Acquisition
checkpoints and committed prepared models have separate retention and survive
interruption.

### Isolation and cancellation

One importer is a serial actor. Imports return immutable Sendable CPU values,
throw a typed `EarthImportError`, or throw `CancellationError`. Native decoder
objects stay on the worker. MessGLBKit's Objective-C++ bridge installs GLTFKit2's
stateless decoder plugin once per process; instances and output remain request-owned.

Cancellation is cooperative. An active native decode finishes before the next
check; Swift traversal and vertex loops also check cancellation. Hosts retain
file authorization until work finishes or observes cancellation.

### USDZ output and optimization

`EarthUSDZExporter` writes selected prepared models in their shared local meter
frame (East +X, Up +Y, North -Z), with no recentering. Geographic subtraction has
already occurred at double precision during preparation. Ordinary USDZ does not
simplify, quantize or resize. It verifies source triangle order, positions,
normals, UVs and RGB after public Model I/O conversion. Vertex storage may be
reordered; triangle corner correspondence remains intact.

The package writes binary Crate `.usdc` geometry through public Model I/O,
worker-confined native objects, standard `.usda` appearance/dependency layers and
PNG/JPEG images. The [MessUSDZArchiveKit](https://github.com/jvcleave/MessUSDZArchiveKit)
streaming ZIP32 writer uses stored members, CRC verification and 64-byte
payload alignment. There is no ZIP deflate, ZIP64, meshopt extension
or runtime meshoptimizer decoder. Archive bytes including directories must fit
below 4 GiB and the archive supports at most 65,534 members. Binary geometry and
optional offline reductions provide size savings, which depend on the source;
varying appearance primvars remain text and textures often dominate file size.

On macOS 15, Model I/O can omit the vertex color attribute when reopening
USD geometry. Set `includeVertexColors` to `false` for USDZ exports on that
system, or choose GLB to retain vertex colors. The SDK checks requested
channels during export and rejects a missing attribute.

The standard USD Preview Surface graph represents source metallic/roughness,
base factor, supported vertex tint, opacity/mask, sidedness and source images.
Unlit surfaces use zero diffuse/specular plus emissive color. USD bottom-left
UVs are written once from the SDK's top-left convention. `UsdUVTexture.scale`
is interface-only: a textured mesh can retain a constant vertex tint, multiplied
into its uniform scale. Textured meshes with varying RGB or effective alpha
fail preflight while vertex colors are selected. Choose GLB to retain that
appearance, or explicitly omit textures/colors. Untextured varying colors use
standard primvar readers. Materials are emitted per mesh so different constant
tints never overwrite a shared source material. Material omission is an
explicit neutral surface, while geometry and requested vertex channels remain.
Opaque sources ignore alpha; a zero mask cutoff is effectively opaque.
Texture bytes are copied exactly unless explicit resizing is requested.
Independent repeat/mirror/clamp axes are standard wrapS/wrapT. Nearest min/mag or
nearest mip filtering fails preflight when textures are included, because
standard USD Preview Surface does not preserve that contract. None versus linear
mip intent is retained in the exporter marker for readers supporting it; generic
USD viewers choose their own mip generation/filtering. Validate the intended
viewer when exact sampling is required.

Optimization requires an explicit `EarthUSDZOptimizationProfile`, independently
of the preparation profile. For [Building Boxes](#export-building-boxes),
[Stepped Buildings](#stepped-buildings) and [Extruded Footprints](#extruded-footprints)
the worker fits new geometry. For ordinary reduction, meshoptimizer 1.3
performs exact vertex remapping
over positions and selected output attributes, cache and fetch ordering, and
attribute-aware edge collapse. Omitted normals, UVs and vertex colors do not
create seams or contribute to the simplification error metric; in particular,
generated preview normals do not obstruct exports that omit normals.
Its target triangle fraction is in `(0, 1]` and its error bound is absolute local
meters. Selected normal/UV/color attributes participate in error and discontinuity
checks; mesh, material, tile and open UV borders are protected. No permissive seam
collapse, overdraw sorting, quantization or vertex updates are selected. Blended
meshes keep their topology and triangle order, using only lossless vertex
remapping/fetch. A zero error or fraction 1 skips simplification. The optimizer
removes exactly zero-area output triangles after nontransparent simplification
and before vertex compaction, using Double precision with no area cutoff. An
empty result fails export. The requested target may be unreachable. The reported
meshoptimizer error is an algorithmic
bound, not a complete photometric or independently measured Hausdorff guarantee.

An optional maximum texture dimension in `1...16384` resamples larger images to
fit their aspect ratio and writes PNG, preserving alpha. This is a selected
appearance change. Nil leaves image bytes/dimensions intact. The profile is saved
with the achieved counts/error; original acquisition and preparation files are
never replaced. The public exporter does not alter the source preparation policy.

The first root layer contains `customLayerData.string messEarthKitExport`, a
Base64-encoded JSON object bounded to 1 MiB. `EarthUSDZExportMetadata` version 1
records source identifier, double-precision geographic origin, optional capture
identity, source preparation profile, selected model IDs, coverage/completeness,
attribution, five channel flags, optional optimization profile, source/output
vertex and triangle counts, and achieved error. It contains no private paths or
credentials. `metadata(fileURL:)` reads only the bounded first stored root layer
and validates the marker; nil denotes an unrelated USDZ without the marker.
No separate information companion is required.

The per-model appearance layers add standard `displayOpacity` and untextured
shading primvars `earthDiffuseColor` and `earthOpacity`. Standard primvar readers
drive untextured color/opacity. Textured color uses a constant scale, never a
varying connection to an interface-only input. Surface
`messEarthKit:baseColorFactor` and `messEarthKit:unlit`, plus texture
`messEarthKit:vertexColorScale`, let a cooperating reader retain raw vertex
colors and separate material factors without double application. The reader
checks that the marker agrees with the standard scale and bound vertex colors.
Texture `messEarthKit:mipmap` records `none` or `linear`. These markers do not
replace the standard graph visible to other USD consumers.

A writer pages one prepared model at a time, rechecks fingerprints, stages only
its own output and atomically publishes a new file. It never overwrites an
existing destination. Cancellation before publication removes staging; completed
outputs remain durable. A decoded model, native conversion/readback, source
images and optimization buffers can coexist. Delivery file size is not an import
or peak-memory budget; consumers must define their own admission limits.


## Current supported subset

Raw acquisition validates hierarchy and GLB containers without decoding content.
Offline import/preparation supports:

| Format or feature | Supported behavior |
| --- | --- |
| glTF 2.0 `.glb` | Self-contained files; default scene or one unambiguous scene; triangle primitives, interleaved accessors, unsigned indices, normalized vertex components, node transforms and vertex colors. Missing normals generate flat normals; reflections reverse winding. |
| Materials and images | Embedded PNG/JPEG base-color images, UV set selection/transforms, sampling/wrap settings, color and metallic/roughness factors, unlit flags, sidedness and opaque/mask/blend alpha. Omitted filters use linear sampling with linear mip selection; unknown explicit filters fail. |
| 3D Tiles 1.0/1.1 | Explicit Earth-centered hierarchies, box/sphere/region root bounds, nested transforms, ADD/REPLACE refinement and external local JSON tilesets. Direct GLB content in 1.0 requires `3DTILES_content_gltf`. |
| Draco | Native `KHR_draco_mesh_compression` decoding. The independent Khronos/Cesium Box fixture checks against an uncompressed reference, allowing geometry/normal quantization. |
| Source preservation | Original GLB/JSON bytes, relative paths and attribution are retained; remote manifests are sanitized as described above. |

Local import reads hierarchy leaf content. Remote acquisition intersects the
footprint and descends toward the geometric-error target. Strict requests
fail on unavailable detail. See [missing detail](#missing-detail-during-raw-acquisition). The host renderer controls lighting for lit materials.

Hosts can decode an `EarthTexture` with
`decodedRGBA8(maximumDecodedBytes:)` on their worker. It returns top-left,
straight-alpha RGBA8 samples without color conversion or premultiplication,
including RGB stored in zero-alpha pixels. The default output-byte budget is
256 MiB; callers can select another positive budget. The 16,384-pixel edge limit
still applies. Common RGB/RGBA layouts use Accelerate byte conversion or reuse
already packed immutable RGBA storage. Nonopaque premultiplied samples remain
unsupported because unpremultiplication would alter quantized RGB values.
Unsupported pixel layouts throw `EarthImportError.unsupportedContent`;
dimensions or output bytes exceeding admission throw `EarthImportError.limitExceeded`.
This output budget does not bound ImageIO's transient allocations. See the
[native preparation reference](NATIVE_PREPARATION.md#base-level-texture-subdivision).

An importer configured with `glbSkinning: .bakeReferencePose` evaluates the
default joint transforms of standalone GLBs without animation clips and returns
static geometry. It applies all paired joint and weight sets and retains the
original source bytes. The default policy and 3D Tiles imports require static
source geometry. Joint transforms follow the
[glTF skinning specification](https://github.com/KhronosGroup/glTF/blob/main/specification/2.0/Specification.adoc#skinning).

Unsupported content includes Meshopt, other unverified extensions, sparse
accessors, animation clips, GPU instancing, extra material maps, implicit
tiling, legacy tile containers and external GLB resource URLs. The importer
rejects these explicitly without substituting geometry or materials. Local tile
references must stay within the selected directory after symlink resolution.

### Default limits

Direct import and per-model preparation share these defaults, with different scope:

| Resource | `EarthImportLimits` (aggregate import) | `EarthPreparationProfile` (per model) |
| --- | --- | --- |
| Prepared vertices | 2,000,000 | 2,000,000 |
| Triangle indices | Bounded by source/accessor validation | 6,000,000 |
| Base-level decoded RGBA | 256 MiB | 256 MiB |
| Texture edge | 8,192 pixels | 8,192 pixels |
| Source bytes | 128 MiB | 128 MiB |
| Nodes | 4,096 | 4,096 per payload |
| Placements | Bounded by aggregate validation | 64 per model |

Node/accessor/primitive and metadata bounds also apply. Texture accounting counts
each imported material/placement's base-color RGBA storage, including repeated
images. These limits describe working sets, not compressed file size or total
process/GPU memory. Supply consistent `EarthImportLimits` to bounded capture and
reimport; use a destination profile to freeze preparation requirements.

The older `EarthCaptureRequest` adds per-attempt defaults of **512 source
requests** and **256 selected placements**. Cached reuse adds no request; a reused
GLB still counts each placement. It also retains 64 hierarchy levels, 16 MiB per
response and configured node/total-byte bounds. Interrupted metadata records the
chosen request, placement, vertex and texture budgets. These ceilings do not
apply to `EarthSourceAcquisition`.

Google transport stays on the HTTPS 3D Tiles endpoint, refuses redirects, uses no
persistent cache and reports status errors without credential-bearing URLs.
Rewritten manifests retain transforms and bounds while removing keys, sessions
and service URLs. See the
[3D Tiles tile schema](https://github.com/CesiumGS/3d-tiles/blob/main/specification/schema/tile.schema.json)
and [glTF accessors](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html#accessors)
for format definitions.

## SDK offline estimates

Retain `await session.lastObservation` after capture/inspection and pass observations
to `EarthCaptureOfflineEstimate(request:observations:)`. It performs no I/O or
network requests. Nearby measurements at matching detail provide broad area-based
headroom. Actual workload and memory requirements vary.

`requestObserver:` on acquisition/session APIs delivers typed `EarthRequestEvent`
starts/finishes for actual transport attempts after cache/budget checks.
`EarthRequestUsageStore(fileURL:)` provides actor-owned local history through
`record`, `snapshot` and `clear`. Hosts stop event/refresh work and call `close()`
before moving its storage; a later operation lazily opens a connection again.
The host supplies the authorized location,
presentation and refresh/retention policy; the store does not query Google.

## Verify locally

From the repository root, keep the SwiftPM scratch directory outside the
checkout and reuse it across runs.

```sh
earth_build_root="$HOME/Library/Developer/Xcode/DerivedData/MessEarthKit"
swift test --arch arm64 --scratch-path "$earth_build_root/swiftpm"
swift run --arch arm64 --scratch-path "$earth_build_root/swiftpm" MessEarthKitIntegrationProbe
```

If an enclosing workspace defines a build-cache location, set `earth_build_root`
to its package-specific directory. Use a distinct directory for concurrent
checkouts. The tracked [`.swiftformat`](../.swiftformat) defines formatting;
scope linting to changed Swift files and avoid broad formatting passes.

Normal tests use local fixtures without network access or an API key. Coverage
includes format/placement/material fidelity, bounded decoding and subdivision,
large disk-backed acquisition/preparation, restart and cancellation, destination
safety, credential privacy and request-counter lifecycles. See
[SDK tests](../Tests/MessEarthKitTests/) and the
[native preparation reference](NATIVE_PREPARATION.md#verification-and-limits)
for detailed cases and native-decoder coverage limits.

For an [optimized distant copy](#export-a-complete-distant-view), use
`--export-earth-overview prepared-folder new.messearth 0.25 4 64 160`.
The four trailing values specify the triangle fraction, maximum reported
error in meters, overview image side and detail image side.
For the two-source experiment use
`--export-earth-neighborhood base-folder finer-folder new.messearth local-x local-z`.
The experiment uses those same four overview settings.

For offline spatial export, pass `--export-earth-areas prepared-folder new-folder
triangle-fraction error-meters overview-image-side` to the probe. It exports
all models using the [spatial defaults](#export-spatial-areas), reports progress
on standard error and writes counts, sizes, elapsed times and the inventory
digest as JSON on standard output.

The probe uses the bundled reference by default or accepts a local GLB/tileset
path. JSON output includes source bytes, meshes, triangles, local bounds,
`omittedDegenerateTriangleCount`, `isPartial` and optional `incompleteReason`.
Explicit live mode accepts `--capture latitude longitude width depth error new-folder`
and reads the API key from stdin. It verifies saved/reopened triangle counts and
bounds; the new destination doubles as a recovery folder on failure.

The following notes document the fixtures and their provenance.

- [Orientation fixture and authoring script](../Tools/IntegrationProbe/Fixtures/Orientation/README.md)
- [Independent Draco fixture and CC-BY-4.0 attribution](../Tests/MessEarthKitTests/Fixtures/DracoBox/PROVENANCE.md)
