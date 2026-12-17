# MessEarthKit technical reference

SDK examples, file contracts, supported formats and local verification. Start with
the [app guide](../README.md) for setup, capture, preview and export, or its
[SwiftPM section](../README.md#swiftpm) for package installation.
Commands and source paths below assume the repository root.

- [Package use](#package-use)
- [Capture and output contracts](#capture-and-output-contracts)
- [Current supported subset and limits](#current-supported-subset)
- [SDK offline estimates](#sdk-offline-estimates)
- [Example app storage and lifecycle](#example-app-storage-and-lifecycle)
- [Local request counter](#local-request-counter)
- [Credentials](#credentials)
- [Troubleshooting](../README.md#troubleshooting)
- [Verify locally](#verify-locally)

## Package use

The package requires macOS 15.6+ and Swift 6.2+. It pins
[MessGLBKit 0.2.0](https://github.com/jvcleave/MessGLBKit/tree/0.2.0), which
ships GLTFKit2 and Draco for macOS arm64 and x86_64. The package checkout
includes the decoder binaries, licenses, and recovery sources. MessEarthKit
builds the meshoptimizer subset in this repository for offline simplification.
See [native dependencies](../ThirdParty/README.md) for provenance and recovery.

| Task | API |
| --- | --- |
| Import a local tileset or GLB into CPU values | `EarthCaptureImporter` |
| Download durable raw sources | `EarthSourceAcquisition` and `EarthSourceArchive` |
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
areas from a ready prepared collection. The macOS example exports the
[v3 city profile](#export-a-complete-city-from-one-capture). The other
profiles are available through the SDK. The app has no offline package viewer.

Each exported package includes a [thumbnail and metadata](https://github.com/jvcleave/MessEarthAssetKit/blob/1.1.0/docs/FORMAT.md#optional-preview).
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
and manifest face additional [format limits](https://github.com/jvcleave/MessEarthAssetKit/blob/1.1.0/docs/FORMAT.md).
Smaller preparation units may be necessary. Peak memory during import,
optimization or texture decoding can exceed these file size limits.

Use an existing writable parent outside the acquisition and preparation
folders. Keep the source unchanged. Export regenerates both pages, checks
them against preflight, verifies staged files and source hashes, then publishes
the directory with an exclusive rename. Cancellation before publication
discards staging. Existing destinations are never replaced. Failures propagate
as SDK, codec export (`EarthAssetExportError`) or file errors.

The standalone [MessEarthAssetKit package](https://github.com/jvcleave/MessEarthAssetKit/blob/1.1.0/README.md)
documents the byte layout, bounded reading and reference fixture. The SDK and
its export tests depend on the same 1.1.0 library product.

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

The [version 2 package](https://github.com/jvcleave/MessEarthAssetKit/blob/1.1.0/docs/FORMAT.md#overview-and-detail)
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

In the macOS example, expand **Export & Saved Files → City Package**
for a downloaded variant. **Export City Package…** prepares missing models
offline and writes a new package in the selected folder. Finder displays it
as one item when the example app is registered. Use **Show Package Contents**
to inspect the files inside. The inspector and
Activity show progress and offer cancellation. The package name has its own
per-variant override and a fixed `.messearth` extension. The last successful package name appears only for that variant during the session. **Use Auto Name** uses the configured filename fields except
channel tags and the optimization marker. GLB and USDZ options have no effect
on the package. Folder exports stay outside the queue and model history.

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
[city reader contract](https://github.com/jvcleave/MessEarthAssetKit/blob/1.1.0/docs/FORMAT.md#city-packs)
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
collections; the example app uses durable acquisition and file-backed preparation.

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

Resume reacquires metadata with fresh access and reuses SHA-256-validated payloads.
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

The example app also writes an optional `.glb.info.json` containing a model
summary matched by GLB size/SHA-256, geographic origin, saved capture identity
(name, full-precision centre, dimensions and detail) and an embedded PNG. SDK
callers opt in with `EarthGLBExporter.exportWithInfo`; the existing `export`
method remains GLB-only.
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
of the preparation profile. meshoptimizer 1.3 performs exact vertex remapping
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
footprint and descends until the geometric-error target is met; unavailable
detail fails explicitly. The example preview honors unlit color; lit materials
use simple directional lighting rather than a full PBR environment.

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
headroom, not a confidence interval or guaranteed workload/memory bound. The
example app does not retain a separate calibration history or inspection/recovery UI.

`requestObserver:` on acquisition/session APIs delivers typed `EarthRequestEvent`
starts/finishes for actual transport attempts after cache/budget checks.
`EarthRequestUsageStore(fileURL:)` provides actor-owned local history through
`record`, `snapshot` and `clear`. Hosts stop event/refresh work and call `close()`
before moving its storage; a later operation lazily opens a connection again.
The host supplies the authorized location,
presentation and refresh/retention policy; the store does not query Google.

## Example app storage and lifecycle

The injected `EarthAppFiles` owner centralizes managed roots, small atomic
metadata operations and external authorization lifetimes. SDK workers retain
bounded streaming, hashing, SQLite and artifact publication. See the
[app storage reference](APP_STORAGE.md).

Managed locations are relative to the configured root, initially
`~/Documents/MessEarthKit/`. **Settings → Storage → Move Storage…** moves the
existing library to an empty folder and persists its authorization for later
launches. [Storage relocation](APP_STORAGE.md#moving-storage) describes idle-work
admission, verification, cancellation and retained-copy handling.

| Content | Location |
| --- | --- |
| Raw source archive | `projects/<project UUID>/sources/<capture UUID>/` |
| Prepared job | `projects/<project UUID>/prepared/<preparation UUID>/` |
| GLB/USDZ export | `projects/<project UUID>/output/<export UUID>/` |
| Global export queue | `exportQueue.json` |
| Local request history | `stats/RequestUsage.sqlite` |

**Show Source Files** reveals a recorded archive. The user controls retention.
Reopening verifies the frozen request and source payload identity before exposing
prepared results. Missing/corrupt references fail instead of selecting another folder.

### Project metadata

Projects use strict **schema 5**; settings remain **schema 1**. A project records
independent title/search state, locations with automatic/custom names and
center/dimensions, permanent frozen timestamps, nested detail variants, editing
location ID and an independent active capture ID.

**Add Location**, **Duplicate** and **Edit Area** use an in-memory draft.
Drawing and dragging update the draft. **Save Location** inserts one unfrozen
location with no captures. **Save Changes** checks the original saved location
before replacing its area. **Cancel** leaves the project record unchanged.
An eligible frozen area uses **Adjust Area** and **Apply Area** instead.
Project title and search text still autosave. Decimal latitude and longitude
pairs resolve locally. Choosing a place stores the submitted query and exact
result coordinates independently of any draft.

In **Add Location** and **Rename…**, click **Auto Name** to use the recommended
name. Once the lookup finishes, the button shows the number of distinct names.
Open its menu to choose an alternative or use coordinates. A small footprint
favors a selected place inside it, followed by district, city and region.
Wider areas favor the district or city. When available, alternatives include
the full in-area search title, street, street or district with city, city
alone, city with state or region, and state. These are saved as fixed custom
labels. Automatic city labels show the
city, coordinates rounded to two decimal places and
area rounded to whole square meters, for example
`Chicago (41.88, -87.63), 40,000 m²`. The capture retains full precision.
Choose **Rename…** on the selected location to change its name or restore
automatic naming. A manual name cancels pending suggestions.

Each variant owns its stable ID, current request/source/prepared reference and
earlier source attempts. Registration freezes a location and pins a source
atomically. Applying an area edit updates all pending variants together while
preserving IDs and earlier files; any completed capture locks the area. Confirmed
variant/location deletion includes every recorded attempt. Copies never reuse
source/prepared references. Title/search/location edits serialize, and activation
cannot overwrite a location draft.

A variant can have an optional custom name of up to 256 UTF-8 bytes. Clearing
it restores the detail-based label. The inspector and navigator show the
actual detail and number repeated automatic labels within a location. Renaming
does not change the source, download, preparation or previously submitted jobs.

Projects opens in last-modified order using the date from the saved project
record. The name sort and search filter are temporary. MapKit snapshots frame
the last selected saved location independently of the workspace camera and
unsaved edits. If that location is unavailable, the card uses the saved editing
location or the first remaining location. At most two snapshots run at once.
Map imagery is optional for opening, renaming and deleting projects.

From Projects or an open project, use **⌘N** for New Project and **⌘,**
for Settings. **⌘F** focuses the project search or the location filter.
In a project, **⌥⌘F** focuses place search. The Project menu also opens
Queue Manager and provides actions for the current selection. **Add Variant**
opens the parent location’s inspector. The name and detail stay in memory
when the inspector closes and reset when selection changes. Only **Create
Variant** registers the variant. The View menu controls the inspector and
frames the selected area or resets a loaded model’s camera.

The workspace stores selection, expanded locations, map centre and distance,
and inspector visibility in [library settings](APP_STORAGE.md#managed-locations).
A selected variant uses its parent's footprint. With no saved preference, a
capture under another location leaves the saved editing location selected.
Collapsing or filtering keeps the inspector target and any running jobs.
Activity provides progress and cancellation across projects and retains the ten most recent completions in memory.

The library retains one download queue with two acquisition slots across all
projects and FIFO admission for additional variants. Each queued job pins its
project, variant and source attempt IDs, with its own task, progress, error and
pause/cancel action. A worker's slot is released after it stops. Completion and
preparation validate and update that variant without changing selection or
pending location edits. A cancelled queue entry never starts acquisition.

One preparation slot serves the download queue. A shared worker gate also
serializes native preparation with manual preview and export preparation. A
finished download releases its network slot before waiting for preparation.
The source becomes available for export after download; controls stay disabled
while its automatic preparation remains active. Export is hidden for incomplete
sources. Editing source detail/area and deleting active variants, their locations
or projects are refused; unrelated locations/projects remain usable.

The queue is session-only. Incomplete archives retain SDK checkpoints across
launches and resume only on an explicit action. Starting or resuming clears the
variant's previous job error and suppresses its old archive interruption while
the queued attempt is active. Fresh failures appear normally; other variants
keep their diagnostics. Late progress from earlier attempts is ignored.

Neither format stores credentials. Unknown versions and missing required keys
fail explicitly. The app has no runtime old-format reader, automatic migration
or source-folder inference.

### Export filenames and history

The app exports whole variants. On macOS versions before 26, the app hides
the vertex color option for USDZ and Optimized USDZ and omits that channel
from new exports, queue submissions, metadata and filename tags. It preserves
the GLB color preference across format changes. A saved USDZ queue request
that requires vertex colors remains unchanged and reports an incompatibility
when run on these systems. Submit a new request to export without colors.

Vertex colors are off by default in the app. On macOS 26 and later, all four formats offer them. UV coordinates,
materials and textures remain selectable on all supported systems. New combined GLB,
optimized GLB, USDZ and optimized USDZ files omit normals; internal preparation and previews
retain normal generation. The public SDK retains its configurable normals option
and full defaults. Separate prepared-model folders preserve their source bytes.

**Settings → Export Filenames** controls new automatic names. The default
combines the location label, detail, optional optimized marker and channel
tags with underscores, for example
`Millennium_Park_High_optimized_geom_uv_mat_tex.glb`.
The location field uses the city for an automatic city label. Optional fields
include project, custom variant, coordinates to five decimal places, requested
area in whole square meters and local date. Separators are underscore, hyphen
or space. Channel tags start with `geom`, then include enabled `norm`, `vcol`,
`uv`, `mat` and `tex` in that order. The format supplies the extension.
A manual stem stays with that variant for the session until **Use Auto Name**.
Invalid names block submission. The complete filename is limited to 245 UTF-8
bytes to leave room for the optional GLB companion suffix.

Earlier exports and SDK-authored files may include `norm`; their actual recorded
channels still drive history inspection and automatic rename suggestions.
The GLB scene/root node and USDZ metadata retain the unmodified chosen name; capture identity
metadata restores the authored name on import.

Each export offers **Rename…** and **Delete…** while project work is idle.
Rename accepts letters, numbers, spaces, periods, hyphens and underscores, keeps
the original `.glb` or `.usdz` extension and moves any GLB information companion
alongside it.
Names must fit within 245 UTF-8 bytes including the extension, reserving room for the
companion suffix. Rename preserves the export UUID, captured identity and file
contents. Delete requires confirmation, moves that export's output folder to
macOS Trash and removes its history entry. Missing files can also be removed
from history. Both actions leave the variant's source and prepared models intact.
See [storage lifetimes and failure handling](APP_STORAGE.md#source-preparation-and-export-lifetimes).

The rename sheet's **Use Auto Name** action resolves the city at the export record's
immutable capture centre and fills an editable city/coordinate/area/detail filename.
Area comes from that export's saved capture dimensions.
Content tags come from the exported file's recorded options; older GLBs without
those options omit the tags. Auto only prepares a draft: the current map,
location name, files and export history do not change until Rename is chosen.
Failed lookup retains the existing draft and shows an error. Dismissal or manual
editing cancels the lookup and rejects late results.

Export history retains its schema and texture flag; detailed channel choices
are stored in each new GLB or USDZ. Each history entry lists its recorded geometry,
normals, vertex colors, UV coordinates, materials and textures. The app reads
those choices from the GLB's bounded JSON header through
`EarthGLBExporter.exportedOptions(fileURL:)`, without decoding geometry or relying
on its filename or the current toggle settings. Optimized GLB also reads the
recorded reduction through `exportedOptimization(fileURL:)`, retaining its
settings and counts through rename and reopening. USDZ history reads the embedded
metadata through `EarthUSDZExporter.metadata(fileURL:)` and reports source/output
triangle counts, achieved meter error and whether optimization was selected. Missing files or absent choices
display unavailable contents; malformed output metadata reports a per-file error without
discarding history. The optional information companion is not required.

### Global variant export queue

Each downloaded variant offers **Add to Queue** beside its immediate export
button. Adding captures the current format, included channels, optimization,
source identity, preparation profile and names. The same variant can be queued
with different delivery choices; an identical pending/running request displays
**Already queued**. Subsequent control edits or renames do not modify that entry.

**Queue Manager** on the Projects screen and in the project toolbar
opens the same app-wide queue. Rows identify project, location, variant, format,
settings and status. **Show Source** checks the project, location, variant and
source identity before navigation. **Start Checked** processes checked pending
entries. **Collect Checked…** copies checked completed entries.
Select All/Deselect All and Remove Checked are available. Removing an entry
leaves exported files and project history intact. Up/down controls reorder the
stopped queue. Failed/cancelled rows offer Retry with their original request.
Completed rows offer **Show in Finder** for the saved export, including while
other queued items run. Reveal follows later history renames by export identity
and reports missing files explicitly.

Exports run one at a time and continue across navigation. An individual error
does not discard other results. **Stop Queue** waits for the worker to stop and keeps
completed files; other entries remain pending. Pending rows can be unchecked or
removed before their turn, and the active row stays locked. Newly added or
retried entries wait for a later START. New project work waits until the batch
stops; the existing shared gate still serializes native preparation.

The versioned queue is saved across launches and reopens stopped. An interrupted
running attempt checks only its exact saved export UUID in project history, so
a committed tracked output remains complete. No capture transport or export is
started on launch, and no output directory scan adopts untracked files. Pending
queue saves and active work block storage relocation.

COLLECT selects a destination folder and copies completed output files plus
optional GLB companions into a new batch folder. Repeated filenames gain numeric
suffixes, applied to companions as well. Collection follows later history
renames by export identity, verifies copied bytes and leaves originals in place.
It never overwrites existing destination files. Missing/deleted results fail
explicitly. Cancelling a copy removes its unpublished batch; cancelling after
batch publication retains the completed copy. See the
[storage and collection contract](APP_STORAGE.md#global-export-queue-and-collection).

### Exported model viewer

Each available export-history entry offers VIEW. One dedicated app window uses
`EarthExportViewerViewModel` for selection/job state and
`EarthExportViewerService` for worker reads and GPU preparation. GLB uses
`EarthCaptureImporter`; USDZ uses `EarthUSDZExportReader`. Both feed the existing
Metal preview scene builder and renderer, with source unlit color or the same
simple lit-preview lighting used by capture previews. The viewer is not a
reference for every consuming app's PBR environment.

The picker lists saved files for the requested variant. Format, bytes, vertices
and triangles are cached from the delivered file; current export toggles do not
change an existing view. No source acquisition, preparation or re-export occurs.
Switching exports within the same variant preserves the camera for comparison.
Orbit/pan/zoom and Frame All share one camera; pan is enabled only for this
viewer, leaving capture-preview gestures unchanged.

A replacement clears the prior scene, cancels its job and waits for native work
to finish before starting the latest request. Stale completion cannot publish.
Close cancels work and releases the scene/renderer. An explicit retry rechecks
history and current file availability. GPU admission uses the existing automatic
working-set budget, including prior allocations, viewport and upload headroom;
no implicit decimation or texture reduction is applied to fit the viewer.

Whole-map decoding has viewer-specific source, vertex and decoded-texture
allowances derived from the remaining device budget and physical memory. It
does not apply the SDK's per-capture defaults to a combined exported map. Texture
edges remain bounded to 16,384 pixels and native nodes to 100,000. These are
conservative admission allowances, not a peak process-memory guarantee. File,
decode and GPU admission failures identify the viewer limit and its allowance.

The app-files owner holds an export read lease through decode/upload. Rename,
export deletion and project deletion reject mutations of files still being read;
unrelated metadata work remains available. After upload, GPU resources are
independent of the source file. See [export read ownership](APP_STORAGE.md#export-viewer-read-lifetime).

### Sharing saved models

**Share…** presents the macOS sharing picker with the exact standalone files.
**Share as ZIP…** stages verified copies and packages one temporary flat ZIP
with matching GLB information companions. Both commands are available from
export history and the model viewer. Project-wide history and Queue Manager
support batches. Queue sharing includes only checked completed results.
See [sharing lifetime](APP_STORAGE.md#sharing-saved-exports).

### Preview ownership

The app imports/prepares on a worker and uses event-driven Metal drawing.
A failed memory check exposes the budget, existing allocations, viewport
reserve, upload headroom, partial or complete estimates and available measured
allocations. A new load clears the report. Recovery choices require explicit
action. They leave the export profile and saved files unchanged.
SwiftUI observes prepared presentation values rather than vertex arrays or GPU
resources. File authorization remains active through completion/cancellation.

## Local request counter

Settings shows **Requests — last 30 days**, **Session requests** and
**Clear Counter…**. Counts include actual attempts from this example on this Mac:
download, resume, failures, cancellations and explicit retries. Root/session
attempts are separate from child JSON metadata and GLB payload requests. Cached
downloads and offline preparation, preview, save and reopening add no requests.

History persists across launches in the managed request database above. The
rolling window is exactly **30 × 24 hours**; older entries expire automatically.
The display shows tracking start/clear time. Earlier requests, the CLI probe,
Google Console and other apps/devices are excluded.

**Clear Counter…** asks for confirmation before resetting local statistics,
including during capture. Late completions cannot restore cleared requests. Captures, keys, checkpoints and Google
usage remain intact. **Usage details** separates metadata/GLB requests and
completed, failed, cancelled and pending/interrupted outcomes.

A session count means a root-tileset attempt, not a confirmed charge. Counters do
not report billing-account usage, remaining allowance or a calendar billing month.
History contains no keys, URLs, tokens, addresses or payloads. Storage failures
show incomplete tracking and do not stop downloads.

## Credentials

The optional Keychain generic-password item uses service
`com.jvclabs.MessEarthKit.MapTiles` and account `default`, independently of the
Google Cloud project ID. Save failures are explicit. Keys stay out of
project/settings JSON and source artifacts.

**Check Public IPs** and **Refresh** make independent, ephemeral HTTPS requests
to `api.ipify.org` and `api6.ipify.org`. These checks use no Google credentials
and do not count as tile requests. Results stay in memory until the view closes
or a new check begins. Only an exact match between the observed IPv6 address
and an active interface with a /64 mask enables the subnet copy action. This
cannot establish who controls the network or which route Google sees.

The download recovery sheet is available for IP-restricted and unclassified
HTTP 403 responses, including retained interruption messages. Copy actions
place a single address or CIDR on the system clipboard. The user edits the
rules in Google Cloud and explicitly retries the existing download.

For setup, error messages, IP/subnet restrictions and recovery steps, see the
[README troubleshooting section](../README.md#troubleshooting).

## Verify locally

Run from the repository root, using a stable SwiftPM scratch path outside the
checkout and normal Xcode DerivedData:

```sh
earth_build_root="$HOME/Library/Developer/Xcode/DerivedData/MessEarthKit"
swift test --scratch-path "$earth_build_root/swiftpm"
swift run --scratch-path "$earth_build_root/swiftpm" MessEarthKitIntegrationProbe
xcodebuild -project MessEarthKit/MessEarthKit.xcodeproj \
  -scheme MessEarthKitExample -destination 'platform=macOS,arch=arm64' build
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

Fixture contracts and provenance:

- [Orientation fixture and authoring script](../Tools/IntegrationProbe/Fixtures/Orientation/README.md)
- [Independent Draco fixture and CC-BY-4.0 attribution](../Tests/MessEarthKitTests/Fixtures/DracoBox/PROVENANCE.md)
