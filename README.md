# MessEarthKit

Capture geographic 3D models from Google Photorealistic 3D Tiles, preview them on
your Mac, and export self-contained GLB or USDZ files for other apps.

## Requirements

- **macOS 15.6 or newer** to run the app.
- **Xcode 26 or newer with Swift 6.2+** to build the app from source.
- An internet connection for map search, location naming and downloading tiles.
- For downloads, a Google Cloud project with billing enabled and a Map Tiles API
  key. Local preview and export of completed captures do not need a Google key.
- Available disk space for captures and exports, and enough GPU memory for the
  models you want to preview. Larger areas and finer detail need more resources.

To run from source, open `MessEarthKit/MessEarthKit.xcodeproj`, select
**MessEarthKitExample → My Mac**, and Run.

## Get a Google API key

1. Open the [Google Cloud Console](https://console.cloud.google.com/) and create
   or select a Cloud project.
2. Link an active billing account and enable **Map Tiles API** for that project.
3. Open [Credentials](https://console.cloud.google.com/apis/credentials), choose
   **Create credentials → API key**, and create a key dedicated to MessEarthKit.
4. Restrict the key to **Map Tiles API**. For this app's direct HTTPS requests,
   use an **IP addresses** application restriction with your public outbound
   IPv4/IPv6 addresses. For rotating IPv6 addresses, you can allow your assigned
   network subnet in CIDR notation; see [IPv6 troubleshooting](#http-403-and-rotating-ipv6-addresses).
   Update these restrictions if your network or VPN changes.
5. Review the project's Map Tiles API quotas and usage-based charges before
   downloading.
6. In MessEarthKit, open **Settings** and paste the key. Choose **Save Key in
   Keychain** to keep it across launches; otherwise it stays in memory.

Google's [setup guide](https://developers.google.com/maps/documentation/tile/get-api-key),
[key restriction guidance](https://developers.google.com/maps/api-security-best-practices)
and [usage and billing guide](https://developers.google.com/maps/documentation/tile/usage-and-billing)
cover the current Cloud settings. API enablement can take a few minutes.

The Google Cloud project controls API access and billing. Projects inside
MessEarthKit organise your captures.

## Create a project

1. Open MessEarthKit and choose **New Project** in the Projects toolbar.
2. Give the project a name.
3. Search the map or pan to the area you want to capture.

To reopen a project, click its card in **Projects**. Search by project name,
location or saved query. Use the card menu to rename or delete a project.
You can open a project even when its map thumbnail is unavailable.

Project titles save automatically. Projects are stored under
`~/Documents/MessEarthKit/projects/` by default.

To choose another location, open **Settings → Storage → Move Storage…** and
select an empty folder. The app moves your existing projects, captures, prepared
models, exports, settings and request history, then opens them at the new location.
Finish active work and save pending edits before moving. The selected folder is
remembered across launches. See [storage details](docs/APP_STORAGE.md#moving-storage).

## Capture an area

1. Search for a place or enter decimal latitude and longitude, such as
   `41.88, -87.62`. Choose a result or pan to the desired map centre.
2. Choose **Add Location**. Use **Auto Name** for place suggestions, choose coordinates or type a name.
3. Set **Width (m)** and **Depth (m)** or use **Draw Area** and adjust the box.
   **Done** exits drawing. Choose **Save Location** to keep the area.
4. Select the location and choose **Add Variant**. Pick **Detail**, optionally
   enter a name, then choose **Create Variant**.
5. Choose **Download** in the selected variant’s inspector.

Adding a location or variant does not download Google tiles. **Download** starts
acquisition for that variant's saved area and detail. Use **Pause Download** and
**Resume Download** if needed. Up to two variants download at once across all
projects; additional downloads wait in a queue. Each variant has independent
progress and pause/cancel controls, and jobs continue while you navigate.
Completed downloads prepare models offline, one preparation at a time. Queued
jobs stay in memory for this app session; after relaunch, use **Resume Download**
to restart incomplete work.

Add another variant to capture a different detail level. Detail locks once a
variant starts downloading. **Adjust Area** can update all pending variants
before any completes; afterward, use **Duplicate** for a different area.
Whole intersecting tiles can extend beyond the drawn rectangle.

Select a location to edit its area or a variant to inspect its files. Use
**Filter Locations** to find either by name. **Reveal** returns to a hidden
selection. The project remembers the selected row, expanded locations, map view
and preferred pane layout across launches. In a narrow window, use **Locations**
and **Toggle Inspector** to switch panes. **Activity** shows running jobs across
projects, including jobs hidden by a filter or collapsed branch. **Show Source**
opens the matching variant. Recently Completed keeps up to ten shortcuts for
the current session.

## Preview

Choose **Preview** after a downloaded variant finishes preparing. If preparation
was cancelled or failed, Preview can retry it offline.

Choose a display mode in the toolbar.

| Mode | Appearance |
| --- | --- |
| **Wireframe** | Triangle edges; the default. |
| **Solid** | Neutral shaded surfaces. |
| **Textured** | Captured imagery and materials. |

**Wireframe preview**

![Chicago capture displayed as a wireframe in the 3D preview](docs/screenshots/preview-wireframe.png)

**Textured preview**

![Chicago capture displayed with texture imagery in the 3D preview](docs/screenshots/preview-textured.png)

For larger captures, switch from **Entire Region** to **Model Parts** and use
**Previous** / **Next** to view one part at a time. Solid and Wireframe skip
texture uploads. Preview still needs enough memory for the selected geometry.

The Preview inspector shows the applied memory budget and model dimensions.
After a memory failure, check the estimates and measured allocations in the
inspector. Use the suggested display or part controls to retry.
Changing mode or reloading resets the camera. Drag to orbit, Shift-drag to pan
and scroll to zoom. With the viewport focused, use the arrow keys to orbit,
Shift and the arrows to pan, + or − to zoom, and 0 to reset.
Preview choices do not change downloaded files or export options.

## Export

1. Return to the project and select the variant in the sidebar.
2. In **Export & Saved Files**, select **USDZ** (default), **Optimized USDZ**, **GLB** or **Optimized GLB**,
   then choose the included contents with the checkboxes.
   Export appears after the download is complete and becomes available when the
   queued preparation finishes or is cancelled.
3. Review the filename or enter your own name without the extension.
   **Use Auto Name** restores the pattern from **Settings → Export Filenames**.
   Choose the matching **Export** button. Preparation runs offline first if needed.
4. Choose **Show in Finder** beside the completed export.

For a batch, choose **Add to Queue** beside a variant's Export button. Open
**Queue Manager** on the home screen or in the project toolbar to review
exports from all projects. Check the pending items you want and choose **Start Checked**.
After the queue finishes or stops, **Collect Checked…** copies checked completed results
into a new batch folder inside the folder you select. You can uncheck, reorder,
remove or retry entries; saved exports stay in project history. The queue is
saved across launches and always reopens stopped. See the
[queue contract](docs/TECHNICAL_REFERENCE.md#global-variant-export-queue).

Select **Exported Files** in the project sidebar to manage all tracked files,
including files retained after deleting a location or variant.
Use **Share…** for standalone models or **Share as ZIP…** to include available
GLB information companions. Check multiple files here or in Queue Manager
to share them together.
Choose **View** beside a completed export to open it in a separate model viewer.
Use its **Export** picker to switch among that variant's files, including regular
and optimized GLB/USDZ. Drag to orbit, Shift-drag or right-drag to pan, scroll to zoom,
and choose **Frame All** to fit the model. The viewer shows format, file size,
vertices and triangles from the saved file. It does not need the source capture
or preparation folders. Closing the window cancels loading and releases its model.

Vertex colors start off. UVs, materials and textures start on. On macOS versions before 26, the app
omits vertex colors from USDZ and Optimized USDZ. Choose GLB or Optimized GLB
to retain vertex colors on those systems. Switching formats preserves your
GLB color choice. Positions and triangle indices are always included.
Enabling textures enables UVs and materials; disabling either UVs or materials
also disables textures. Placement, capture identity and attribution are always
retained. New combined exports omit normals. The exported-model viewer generates
flat normals from the delivered triangles when loading them.

Default filenames include the selected contents. For example,
`Millennium_Park_Standard_geom_uv_mat_tex.glb` contains geometry (`geom`,
positions and triangle indices), UVs,
materials (`mat`) and texture images (`tex`). Enabling vertex colors adds `vcol` after `geom`. Omitted channels have no tag;
geometry-only exports end in `_geom.glb`.

GLB and USDZ exports are saved in the project's `output/<export UUID>/` folder. Exporting
again creates another file and keeps earlier exports in the history. Export
does not require the whole capture to fit in Preview.

For an offline [city package](docs/TECHNICAL_REFERENCE.md#export-a-complete-city-from-one-capture),
expand **Export & Saved Files → City Package** on a downloaded
variant. Review the package name with its fixed `.messearth` extension, choose **Export City Package…** and select
a folder outside app storage. Finder reveals the completed directory. Keep its
files together. The package includes native detail and three simplified levels
and requires opaque, unlit materials. Queue Manager, project export history
and the model viewer support GLB and USDZ only.

Automatic city labels show the city, latitude/longitude rounded to two decimal
places and capture area (width × height) in square meters, for example
`Chicago (41.88, -87.63), 40,000 m²`. Enable **Requested area** to include `40000m2` in filenames. Capture data and exported metadata retain full coordinate precision.

Choose **Rename… → Auto** to fill a city/latitude/longitude/area filename from that
export's saved capture location and dimensions, including exports with older or custom names.
You can edit the suggestion before choosing **Rename**. The optional information
companion moves with the GLB; its contents and captured identity stay unchanged.

New GLB app exports also include an optional `.glb.info.json` companion with model
statistics, saved location name, full-precision latitude/longitude and ellipsoid
height, capture dimensions/detail, attribution and a small PNG thumbnail. Keep it
beside the GLB for consumers that support it. The GLB works independently. See the
[companion format](docs/GLB_INFO.md) for SDK export and reader details.

Optimized GLB uses the same mesh reduction as optimized USDZ: a target triangle
fraction and maximum geometry error in meters. It writes ordinary GLB, retaining
selected channels, original texture bytes and materials. Existing GLB readers
need no meshoptimizer decoder. The file and optional companion record the
requested settings and achieved counts/error. Original GLB export remains available.

USDZ keeps the selected detail and embeds capture identity, geographic origin,
attribution and export settings. Optimized USDZ adds a triangle target, a maximum
geometry error in meters and an optional texture edge limit. The default keeps
original texture dimensions. Protected mesh borders and appearance can limit
reduction; smaller files are not guaranteed. Omitted output channels do not
constrain optimization. Nearest texture filtering requires
GLB because standard USD materials cannot express it faithfully. The same applies
to textured meshes with varying vertex colors when exporting those colors.
On macOS 26 and later, USDZ also offers untextured vertex colors and constant
texture tint. See the
[USDZ contract](docs/TECHNICAL_REFERENCE.md#usdz-output-and-optimization).

Export choices leave downloaded and prepared sources intact. Omitting images
from an export does not reduce the Google tiles already downloaded.

## Use the output in another app

| Output | What the consuming app needs |
| --- | --- |
| **Exported `.glb`** | A glTF 2.0 importer and renderer supporting static triangle meshes, node transforms and the included material, image and vertex attributes. No EarthKit dependency is required. |
| **Exported `.usdz`** | A USD consumer supporting binary USD geometry, USD Preview Surface materials, PNG/JPEG textures and connected vertex primvars. The file contains its dependencies. No EarthKit or meshoptimizer decoder is required. |
| **Completed capture folder** | MessEarthKit's `EarthCaptureImporter` reads `tileset.json`, referenced GLBs and placement transforms. Another compatible 3D Tiles reader can also be used. Keep referenced files together; source GLBs may require Draco decoding. |
| **Ready prepared collection** | MessEarthKit's `EarthPreparedCollection` opens the catalog and loads aligned model parts. A compatible reader can also use its local `tileset.json`. Preserve the shared placement when combining parts. |

These public Swift APIs return CPU assets for your app to convert and render. See
[SwiftPM](#swiftpm) below for dependency setup and import examples.

For GLB appearance, the consumer should handle embedded PNG/JPEG images, unlit
materials and vertex-color tinting when present. An export without normals needs
normals generated if the app uses lighting. Exports without materials need the
consumer's default surface appearance. See the [glTF 2.0 specification](https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html).

Local importing and rendering do not need a Google key. Once converted to an
app's own geometry, materials and textures, normal rendering does not need the
GLB decoder. The app can retain the original file for reimport or Reset.

Preserve the capture's attribution when displaying it. A small GLB on disk can
still require substantial memory after decoding geometry and images.

## Troubleshooting

Error messages support text selection and an explicit **Copy Error** action
that copies the complete displayed message to the macOS clipboard. Settings
links to Google Cloud credentials for managing key restrictions. The app
distinguishes recognized Google failures without displaying the server body.

| Symptom | What to check |
| --- | --- |
| Google rejects the key | Check IP/API restrictions, API enablement, billing and quota. Check both public IPv4 and IPv6; temporary IPv6 addresses can rotate. |
| HTTP 403: public IP not allowed | Update the same key used by the app to allow the public outbound addresses Google sees, including VPN routing. See [HTTP 403 and rotating IPv6 addresses](#http-403-and-rotating-ipv6-addresses) below. |
| HTTP 429 | Check the project's root-request quota and service rate limits. Changing region/detail does not reset them. |
| Capture vertex count exceeded | Prepare a completed archive offline with a fitting destination profile. A standalone import must fit its supplied vertex budget. |
| Capture decoded texture bytes exceeded | Prepare offline with a fitting texture profile. Standalone import counts base-level RGBA, not compressed file size or total GPU memory. |
| Key field is empty after relaunch | Choose **Save Key in Keychain** in Settings to retain the key across launches. If already saved, check the Keychain item's app access; see [credential storage details](docs/TECHNICAL_REFERENCE.md#credentials). |

### HTTP 403 and rotating IPv6 addresses

In **Settings → Network & IP Restrictions**, choose **Check Public IPs**.
For an IP block or an unexplained 403, **Check IP Restrictions…** on the
failed download opens the same tools. The check contacts [ipify](https://www.ipify.org/)
over HTTPS for each address family. It sends no Google API key. A VPN or proxy
can cause Google to see a different address.

Choose **Copy & Open Google Cloud** beside the address you need. To open a
specific key next time, copy its Google Cloud Console page URL and choose
**Custom Google Cloud link → Paste Console Link** in Settings. Use **Reset Link**
when switching keys.

An IP-restricted key can work over IPv4 while Google rejects requests over IPv6.
Temporary IPv6 addresses can rotate, so allowing an individual address may fix
the error only until the next rotation.

1. Open [Google Cloud Credentials](https://console.cloud.google.com/apis/credentials)
   and select the API key entered in the app.
2. Under **Application restrictions → IP addresses**, allow your current public
   outbound IPv4 and IPv6 addresses. Google checks the addresses it sees, which
   can differ from local addresses or change when using a VPN.
3. To cover IPv6 rotation within a network you control, confirm its assigned
   subnet and prefix length in your network/router settings. Allow that subnet
   in CIDR notation instead of listing each temporary address. For example,
   `2001:db8:1234:5678::/64` covers addresses within that `/64`. This is a
   documentation example; use your own assigned subnet. The rule permits any
   device in that subnet that has the key to use it.
4. Remove obsolete rules only if you no longer need them. Keep the **Map Tiles API**
   restriction, save, then choose **Retry Download** or **Resume Download**.

This covers address rotation within the allowed subnet. If your ISP changes the
network prefix, or you move to another network or VPN, update the allowlist.
See [Google's IP and subnet restriction guidance](https://developers.google.com/maps/api-security-best-practices#restrict_apikey).

## SwiftPM

The [1.1.0 release](https://github.com/jvcleave/MessEarthKit/releases/tag/1.1.0)
requires **macOS 15.6+** and **Swift 6.2+**. It exposes the `MessEarthKit` library.
Your app supplies file access and rendering.

### Add the package

In Xcode, choose **File → Add Package Dependencies**, enter
[`https://github.com/jvcleave/MessEarthKit.git`](https://github.com/jvcleave/MessEarthKit.git),
choose **Up to Next Major Version** starting at **1.1.0**, and add the
**MessEarthKit** product to your app target.
See Apple's [package dependency guide](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app).

For an existing `Package.swift`, add this entry to the package's `dependencies`:

```swift
.package(url: "https://github.com/jvcleave/MessEarthKit.git", from: "1.1.0")
```

Add the library product to the consuming target's `dependencies`:

```swift
.product(name: "MessEarthKit", package: "MessEarthKit")
```

Use an exact version or Git revision when you need a fixed integration.
The SDK uses [MessEarthAssetKit 1.0.0](https://github.com/jvcleave/MessEarthAssetKit/tree/1.0.0)
for `.messearth` export. To read a delivered asset independently, use
[the standalone library](https://github.com/jvcleave/MessEarthAssetKit#installation).
SwiftPM resolves [MessGLBKit](https://github.com/jvcleave/MessGLBKit), which
includes the GLTFKit2 and Draco frameworks in its checkout. See
[`ThirdParty/`](ThirdParty/README.md) for source recovery and meshoptimizer.

### Read a tileset or GLB

Pass the URL of a completed capture's `tileset.json`, an individual prepared
model's `tileset.json`, or a self-contained `.glb`:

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
one model at a time:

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
shared local coordinates rather than centering parts independently. Loading parts
separately bounds decoding work; retaining every part still uses their combined
memory.

Run import and resource preparation on a worker. Sandboxed apps must retain file
access to the selected folder throughout loading. Local imports run offline and
need no Google key.

Full capture/preparation/export examples, format contracts and verification
commands are in the [technical reference](docs/TECHNICAL_REFERENCE.md#package-use).
