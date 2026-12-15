# MessEarthAssetKit

A standalone Swift package for reading and writing versions 1, 2 and 3 of the
`.messearth` directory format. It needs Swift 6.2 and macOS 15.6 or later.
It uses Foundation and CryptoKit and has no package dependencies. The library
works with bytes. The host controls authorization, storage and resource lifetime.

## Read only the requested level

Open the directory as a trusted root. Accept only regular files directly inside
it. Refuse symbolic links and check the actual size while reading. Limit the
manifest before parsing JSON and each payload before allocating its buffer.
Run reads, hashing and validation on a worker.

```swift
import Foundation
import MessEarthAssetKit

func readOverview(
    expectedManifestSHA256: String?,
    read: (String, Int) throws -> Data,
    accept: (Int, EarthAssetPage) throws -> Void
) throws -> EarthAssetCatalog {
    let manifest = try read(EarthAssetCatalog.manifestName, EarthAssetCatalog.maximumManifestBytes)
    let catalog = try EarthAssetCatalog(manifestData: manifest, expectedSHA256: expectedManifestSHA256)
    for region in catalog.manifest.regions {
        let file = region.overview
        let data = try read(file.name, file.byteCount)
        let page = try catalog.decode(data, regionID: region.id, level: .overview)
        try accept(region.id, page)
    }
    return catalog
}

func readDetail(
    catalog: EarthAssetCatalog, id: Int,
    read: (String, Int) throws -> Data
) throws -> EarthAssetPage {
    guard catalog.packs.isEmpty else { throw EarthAssetError.unsupportedFormat }
    let file = try catalog.region(id).detail
    let data = try read(file.name, file.byteCount)
    return try catalog.decode(data, regionID: id, level: .detail)
}
```

The verified page keeps its bytes alive. Each draw's vertex, index and pixel
ranges are relative to the start of the data buffer. Use them inside
`page.bytes.withUnsafeBytes`, or add `page.bytes.startIndex` when indexing a
Data slice. A region's detail replaces its overview for the same coverage.
Each level decodes independently. A host can release a page
after it finishes using the ranges.

## Package preview

Current exporters add `metadata.json` and `thumbnail.png` inside every
package. Both files are optional together. For a quick preview, open the
manifest and these two fixed filenames. Do not read region pages or packs.
Limit the metadata to 16 KiB and the PNG to 1 MiB. Call
`EarthAssetPreview(metadata:thumbnail:catalog:)` to check the version,
manifest digest, thumbnail digest and manifest-derived values. Validate a
single 512 × 320 PNG before decoding. Reject incomplete pairs, stale
metadata or mismatched thumbnails. Neither file controls asset loading.

Version 1 metadata contains the export name, profile, geographic origin,
local bounds in meters, region count, total page bytes across all levels
and both SHA-256 values. The name is the export stem at publication.
The illustrated view uses the overview geometry and its own appearance,
with an oblique orthographic camera, a depth buffer and transparent margins.
The manifest remains the source for attribution and package identity.

## Manifest and index

`manifest.json` is UTF-8 JSON. Version 1 requires the `opaque-unlit-rgba8`
profile. Version 2 requires `opaque-unlit-neighborhood-rgba8` and the
`neighborhood` record described below. Version 3 uses `opaque-unlit-city-rgba8`.
All three use the same binary page layout. The complete schema is defined by
[`EarthAssetCatalog.Manifest`](Sources/MessEarthAssetKit/EarthAssetCatalog.swift).
The SHA-256 of the exact manifest bytes identifies the package including all
payload descriptors. Supply a previously trusted digest when reopening an asset.
Hashes detect changes. Authenticating an unfamiliar publisher requires a separate
trust decision by the host.

- The `origin` array stores WGS84 latitude and longitude in degrees and ellipsoid
  height in meters as doubles. Geometry uses the same local meter frame throughout,
  east +X, up +Y, north -Z. The writer applies source placement and subtracts
  the geographic origin before narrowing coordinates to Float32.
- `sourceSHA256` identifies the source manifest. Each ordinary region records a
  fingerprint of the prepared files for that placement, including their relative
  path and byte length framing. `attributions` contains the selected credits.
  `coversEntireSource` distinguishes a full export from a deliberate subset.
- Root ID zero owns a flat list of unique positive UInt32 region IDs. These can
  be sparse. Every `parentID` is zero. Ordinary region bounds contain both
  levels and equal the extrema of detail vertices. The catalog computes the union.
- Each region has `overview` and `detail` descriptors containing the exact
  basename, byte count and lowercase SHA-256. In versions 1 and 2 the only valid payload names
  are `overview-<id>.bin` and `detail-<id>.bin` with decimal IDs.
- The optional `optimizedOverview` record identifies a complete, approximate
  copy. It contains a positive `sourceTriangleCount` and a
  `detailTextureDimension` from the overview image limit through 1,024.
  Both levels use the same reduced geometry. The writer can simplify
  across internal texture seams and downsizes both image levels directly
  from the source. A detail page in this mode is itself approximate.
  The reader enforces the declared image limit at each level.
- `overviewTriangleFraction` is a target. The writer locks mesh borders.
  `overviewErrorMeters` is the simplifier's reported absolute error for the
  region, bounded by `maximumErrorMeters`. The error excludes texture changes.
  For images exceeding `overviewTextureDimension`, the writer scales the longer
  side to that limit and rounds the shorter side to the nearest pixel, minimum one.
  Each destination texel averages its non-overlapping integer box of source
  samples in encoded RGBA8, rounded to nearest with ties up.

### Version 2 neighborhood

The base is a complete optimized overview. Use the detail image of each
ordinary region for the distant city. One region, named by
`neighborhood.regionID`, replaces a column of this city. Its overview page
contains the optimized base column with the base detail image limit. Its
detail page contains a second capture of that column at native resolution.
The publisher includes short vertical edge skirts in its detail geometry
and bounds. The region's source identifier is the second source digest. The root digest,
coverage flag and optimization counts describe the base source.
`attributions` includes both captures.

Cull against the union of `overviewBounds` and `detailBounds`. The reader
validates exact extrema separately for these two pages. Use one complete
page for the column at a time or give each pixel to exactly one level.
The positive `overviewRequestMeters` and smaller `detailRequestMeters`
are acquisition settings. Neither the settings nor simplification error
bound surface displacement between captures. Silhouettes may differ.

| Limit | Value |
| --- | --- |
| Manifest including index | 4 MiB |
| Regions in one level under the root | 4,096 |
| Sum of overview page bytes | 64 MiB |
| Individual page | 128 MiB |
| Draws per page | 65,536 |
| Maximum side of overview and detail images | 1,024 and 16,384 pixels respectively |

### Version 3 city

A city covers one complete source. Each region includes an `intermediate`
record with `distant` and `medium` descriptors. The `detail` descriptor
identifies the native surface. All four pages must have identical bounds
and mesh IDs in the same order. The city profile disallows the two-source
`neighborhood` and the approximate `optimizedOverview` flags.

Overview pages are individual `overview-<id>.bin` files with 64-pixel image
limits. Their sum is limited to 320 MiB. Each page at any level is limited
to 8 MiB. Distant, medium and native use the EAR1 detail header, with
image limits of 128, 256 and 16,384 pixels respectively. Their descriptor
names are logical identifiers. Only the pack names refer to files on disk.

Walk regions in manifest order and concatenate distant, medium and native
bytes for each region. Start at `levels-0.bin`, moving to the next numbered
pack when the next whole page would exceed 64 MiB. No padding is permitted.
There are at most 96 packs. Validate pack sizes before use. The catalog
derives every byte range from this ordering, including ranges that cross
from one region to the next within a pack.

```swift
func readCityPage(
    _ catalog: EarthAssetCatalog, id: Int, level: EarthAssetCatalog.Refinement,
    read: (String, Range<Int>) throws -> Data
) throws -> EarthAssetPage {
    let slice = try catalog.slice(id, level: level)
    let bytes = try read(catalog.packs[slice.pack].name, slice.range)
    return try catalog.decode(bytes, regionID: id, refinement: level)
}
```

## Packed pages

Each page uses four-byte alignment and little-endian words. No padding or
trailing data is allowed. The 16-byte header contains four UInt32 words in
order, magic `EAR1` (0x31524145), region ID, level (0 overview, 1 detail)
and positive draw count. Each draw follows the previous draw's last pixel or
index. All offsets below are relative to the start of that draw.

| Byte offset | Encoding | Meaning |
| --- | --- | --- |
| 0 | UInt32 | Mesh ID, unique within this page |
| 4, 8 | UInt32 each | Vertex count and index count |
| 12, 16 | UInt32 each | Texture width and height, both zero for a solid factor |
| 20 | UInt32 | Sampler and sidedness flags |
| 24 | 4 Float32 | Linear RGBA base color factor |
| 40 | 9 Float32 per vertex | XYZ position, UV, linear RGBA vertex color, 36-byte stride |
| After vertices | UInt32 per index | Draw-local triangle list in source winding |
| After indices | 4 bytes per texel | Tightly packed straight RGBA8 base level in top-left row order |

Bits 0–1 and 2–3 select U and V wrap (0 clamp, 1 repeat, 2 mirrored repeat).
Bits 4–5 select mip filtering (0 none, 1 nearest, 2 linear). Bits 6 and 7
select nearest magnification and minification respectively when set, linear
otherwise. Bit 8 enables double-sided drawing. Other bits and enum values are
invalid. A draw without a texture clears bits 0–7.

UV (0, 0) addresses the top-left image corner. Sample RGB as sRGB, multiply
linear RGB by the base factor and interpolated vertex color, and render opaque
without lighting. The profile stores alpha samples but opaque drawing ignores
alpha. A consumer generates mip levels when requested by the sampler. This
profile carries no normals, compressed texture blocks or precomputed mip chains.

## Verify

Run `swift test --arch arm64` from this package with an external scratch directory.
The [adjacent-block fixture](Tests/MessEarthAssetKitTests/Fixtures/README.md)
documents the expected file requests, scene bounds, texture corners and identity.
Tests also exercise corrupted input with recomputed hashes so the binary
validation runs independently of the digest check.
