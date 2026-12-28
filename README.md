# MessEarthKit

MessEarthKit is a Swift package for capturing and processing geographic 3D
models on macOS. Load a local tileset or GLB, acquire Google Photorealistic
3D Tiles into a resumable archive, prepare large models in parts and export
GLB, USDZ, offline `.messearth` packages or lossless
[Compact v1 cities](docs/TECHNICAL_REFERENCE.md#experimental-compact-v1-export).
A caller-supplied [geometry generator](docs/TECHNICAL_REFERENCE.md#package-use)
enables building, heightfield, point cloud and voxel exports. The SDK can
open existing generated USDZ files on its own.

The library returns geometry, materials, images and placement data. Your
application manages file authorization, rendering and the lifetime of each
operation. Offline import, preparation and export require no Google key.
Live acquisition requires a Google Cloud project with billing, the Map Tiles
API enabled and a [Map Tiles API key](https://developers.google.com/maps/documentation/tile/get-api-key).
Review [usage and billing](https://developers.google.com/maps/documentation/tile/usage-and-billing)
before downloading.

By default, acquisition requires the requested detail. For areas with
mixed coverage, see [how to skip gaps or retain coarser tiles](docs/TECHNICAL_REFERENCE.md#missing-detail-during-raw-acquisition).

## SwiftPM

The [1.9.0 package](https://github.com/jvcleave/MessEarthKit/tree/1.9.0)
requires **macOS 15.6+** and **Swift 6.2+**. It exposes the `MessEarthKit` library.
Your app supplies file access and rendering.

### Add the package

In Xcode, choose **File → Add Package Dependencies**, enter
[`https://github.com/jvcleave/MessEarthKit.git`](https://github.com/jvcleave/MessEarthKit.git),
choose **Up to Next Major Version** starting at **1.9.0**, and add the
**MessEarthKit** product to your app target.
See Apple's [package dependency guide](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app).

Add the package to the `dependencies` array in `Package.swift`.

```swift
.package(url: "https://github.com/jvcleave/MessEarthKit.git", from: "1.9.0")
```

Link the library in your target’s dependencies.

```swift
.product(name: "MessEarthKit", package: "MessEarthKit")
```

Use an exact version or Git revision when you need a fixed integration.
The main branch uses [MessEarthAssetKit 3abe56f](https://github.com/jvcleave/MessEarthAssetKit/tree/3abe56fdb4b9239d09d1ff5a8bbfef84116a7e75)
for `.messearth` and `.messearthcompact` export. To read a delivered asset independently, use
[the standalone library](https://github.com/jvcleave/MessEarthAssetKit#installation).
SwiftPM resolves [MessGLBKit](https://github.com/jvcleave/MessGLBKit), which
includes the GLTFKit2 and Draco frameworks in its checkout. See
[`ThirdParty/`](ThirdParty/README.md) for source recovery and meshoptimizer.

### Read a tileset or GLB

Pass the URL of a completed capture's `tileset.json`, an individual prepared
model's `tileset.json`, or a self-contained `.glb` to the importer.

```swift
import Foundation
import MessEarthKit

func loadCapture(_ sourceURL: URL) async throws -> EarthCapture
{
    let importer = EarthCaptureImporter()
    return try await importer.importFile(fileURL: sourceURL)
}
```

The importer follows the tileset's local references and applies tile/node
transforms. `EarthCapture` contains CPU meshes, material descriptions, encoded
images, bounds, geographic origin and attribution. Convert these values into your
app's mesh and texture resources.

Direct import has bounded defaults. Supply `EarthImportLimits` to the importer
for your app's budgets, or use prepared parts for large captures.

### Load prepared model parts

For a ready `prepared/<preparation UUID>/` folder, page the catalog and consume
one model at a time.

```swift
func loadPreparedParts(
    _ directoryURL: URL,
    consume: (EarthCapture) async throws -> Void
) async throws
{
    let collection = try await EarthPreparedCollection.open(directoryURL: directoryURL)
    guard collection.state == .ready else { throw EarthPreparationError.invalidCollection }
    var offset = 0
    while offset < collection.modelCount
    {
        let page = try await collection.models(offset: offset, limit: 50)
        guard !page.isEmpty else { throw EarthPreparationError.invalidCollection }
        for model in page
        {
            let capture = try await collection.importModel(id: model.id)
            try await consume(capture)
        }
        offset += page.count
    }
}
```

The `consume` callback is your app's conversion/upload step. Preserve each part's
shared local coordinates. Loading parts separately bounds decoding work.
Release each part when finished to limit peak memory.

Run import and resource preparation on a worker. Sandboxed apps must retain file
access to the selected folder throughout loading. Local imports run offline and
need no Google key.

Full capture/preparation/export examples, format contracts and verification
commands are in the [technical reference](docs/TECHNICAL_REFERENCE.md#package-use).

## Try the offline example

Run the integration probe from the repository root to import the bundled
[orientation fixture](Tools/IntegrationProbe/Fixtures/Orientation/README.md).

```sh
swift run --arch arm64 \
  --scratch-path "$HOME/Library/Developer/Xcode/DerivedData/MessEarthKit/swiftpm" \
  MessEarthKitIntegrationProbe
```

The probe reports four meshes, 56 vertices and 28 triangles. Initial SwiftPM
dependency resolution needs network access. The bundled example runs offline.

## Next steps

- [Download and resume](docs/TECHNICAL_REFERENCE.md#download-and-resume-raw-sources)
  explains acquisition, checkpoints and source retention. Pass completed
  archives with `reusing:` to reuse verified GLBs when a new selection
  overlaps existing downloads.
- [Model preparation](docs/NATIVE_PREPARATION.md) covers decoder budgets,
  coordinate preservation and texture subdivision.
- [Export GLB](docs/TECHNICAL_REFERENCE.md#export-a-standalone-glb) or
  [USDZ](docs/TECHNICAL_REFERENCE.md#export-a-standalone-usdz) for standalone use.
- [Export a city](docs/TECHNICAL_REFERENCE.md#export-a-complete-city-from-one-capture)
  for paged detail and an overview in the same coordinate frame.
- [Local verification](docs/TECHNICAL_REFERENCE.md#verify-locally) lists the
  fixture tests and other probe modes.
