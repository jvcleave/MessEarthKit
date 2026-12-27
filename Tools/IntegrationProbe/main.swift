import Darwin
import Foundation
import MessEarthKit

do
{
    let option = CommandLine.arguments.dropFirst().first
    if option == "--building-delivery"
    {
        let arguments = CommandLine.arguments
        let ground: EarthBuildingGround
        let usage = EarthImportError.invalidContent("Expected baked-boxes.usdz new-folder [--ground-solid RRGGBB | --ground-textured prepared-folder long-edge gray|extend]")
        switch arguments.count
        {
            case 4: ground = .none
            case 6 where arguments[4] == "--ground-solid":
                let hex = arguments[5]
                guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { throw usage }
                ground = .solid(sRGB: rgb)
            case 8 where arguments[4] == "--ground-textured":
                guard let side = Int(arguments[6]), ["gray", "extend"].contains(arguments[7]) else { throw usage }
                ground = .textured(prepared: URL(fileURLWithPath: arguments[5], isDirectory: true), longEdge: side, extendNearest: arguments[7] == "extend")
            default: throw usage
        }
        let batches = try await EarthBuildingDelivery().write(
            source: URL(fileURLWithPath: arguments[2]),
            destination: URL(fileURLWithPath: arguments[3], isDirectory: true),
            ground: ground
        )
        print("Published batched USDZ, Earth and Compact with \(batches) building \(batches == 1 ? "region" : "regions").")
        exit(0)
    }
    if option == "--export-heightfield"
    {
        let arguments = CommandLine.arguments
        let usage = EarthImportError.invalidContent("Expected prepared-folder identity.json 4|8|16 height-percent gradient|RRGGBB|texture-2048-extend|texture-2048-gray|wire-25-RRGGBB|contours-10-25-RRGGBB|sampled-10-25-RRGGBB new.usdz [--terraced step-meters] [--smooth light|medium|strong]")
        guard [8, 10, 12].contains(arguments.count), let meters = Int(arguments[4]), let spacing = EarthHeightfieldSettings.Spacing(rawValue: meters),
              let percent = Int(arguments[5]) else { throw usage }
        let color = arguments[6]
        var field = EarthHeightfieldSettings(spacing: spacing, heightPercent: percent)
        for i in stride(from: 8, to: arguments.count, by: 2)
        {
            switch arguments[i]
            {
                case "--terraced" where field.terraceStepMeters == nil:
                    guard let step = Int(arguments[i + 1]) else { throw usage }
                    field.terraceStepMeters = step
                case "--smooth" where field.smoothing == nil:
                    guard let smoothing = EarthHeightfieldSettings.Smoothing(rawValue: arguments[i + 1]) else { throw usage }
                    field.smoothing = smoothing
                default: throw usage
            }
        }
        if color.hasPrefix("texture-")
        {
            let parts = color.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let size = Int(parts[1]), parts[2] == "extend" || parts[2] == "gray" else { throw usage }
            field.texture = .init(longEdge: size, extendNearest: parts[2] == "extend")
        }
        else if color.hasPrefix("wire-") || color.hasPrefix("contours-") || color.hasPrefix("sampled-")
        {
            let parts = color.split(separator: "-", omittingEmptySubsequences: false)
            let contours = parts[0] != "wire"
            guard parts.count == (contours ? 4 : 3), let width = Int(parts[parts.count - 2]),
                  let hex = parts.last, hex.count == 6, hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { throw usage }
            let line = EarthUSDZWireframeSettings(widthCentimeters: width, sRGB: rgb)
            if contours
            {
                guard let interval = Int(parts[1]) else { throw usage }
                field.contours = .init(intervalMeters: interval, line: line, surfaceColors: parts[0] == "sampled" ? .init() : nil)
            }
            else { field.wireframe = line }
        }
        else if color != "gradient"
        {
            guard color.count == 6, color.allSatisfy(\.isHexDigit), let rgb = UInt32(color, radix: 16) else { throw usage }
            field.solidSRGB = rgb
        }
        let identity = try JSONDecoder().decode(EarthCaptureIdentity.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[3])))
        let collection = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        let destination = try EarthPreparationProfile(name: "Standalone", maximumVerticesPerModel: Int(UInt32.max) / 3, maximumIndicesPerModel: Int(UInt32.max))
        let exporter = EarthUSDZExporter()
        let plan = try await exporter.preflight(collection: collection, destination: destination, options: field.options, optimization: .init(heightfield: field), identity: identity)
        let file = URL(fileURLWithPath: arguments[7])
        let result = try await exporter.export(plan: plan, fileURL: file)
        // This probe reopens only the file it just wrote. Bound the read by
        // the writer's actual counts, including all terraced layers.
        let limits = EarthImportLimits(
            maximumSourceBytes: result.byteCount,
            maximumVertices: max(result.vertexCount, result.triangleCount),
            maximumNodes: 100000
        )
        let reopened = try await EarthUSDZExportReader(limits: limits).read(fileURL: file)
        guard reopened.triangleCount == result.triangleCount, reopened.identity == identity else { throw EarthUSDZExportError.sourceChanged }
        print("Reopened Heightfield with \(result.vertexCount) vertices, \(result.triangleCount) triangles, \(result.byteCount) bytes.")
        exit(0)
    }
    if option == "--export-voxel-city"
    {
        let arguments = CommandLine.arguments
        guard arguments.count == 7, let meters = Int(arguments[4]), let size = EarthVoxelGridSettings.Size(rawValue: meters),
              let appearance = EarthVoxelGridSettings.Appearance(rawValue: arguments[5])
        else { throw EarthImportError.invalidContent("Expected source-folder prepared-folder 1|2|4|8|16 sampledColors|solid_RRGGBB new.messearthcompact|new.messearth") }
        let source = try await EarthSourceArchive.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        let collection = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[3], isDirectory: true))
        guard try await collection.matchesSource(source) else { throw EarthPreparationError.sourceChanged }
        _ = try await EarthAssetExporter().exportVoxelCity(
            collection: collection,
            request: source.request,
            settings: EarthVoxelGridSettings(size: size, appearance: appearance),
            directoryURL: URL(fileURLWithPath: arguments[6], isDirectory: true)
        )
        print("Published a four-level voxel city.")
        exit(0)
    }
    if option == "--export-earth-compact"
    {
        let arguments = CommandLine.arguments
        guard arguments.count == 4 else { throw EarthImportError.invalidContent("Expected prepared-folder new.messearthcompact") }
        let collection = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        _ = try await EarthAssetExporter().exportCompactCity(
            collection: collection,
            directoryURL: URL(fileURLWithPath: arguments[3], isDirectory: true)
        )
        print("Compact package verified and published.")
        exit(0)
    }
    if option == "--export-earth-city"
    {
        let arguments = CommandLine.arguments
        guard arguments.count == 4 else { throw EarthImportError.invalidContent("Expected prepared-folder new.messearth") }
        let collection = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        let folder = try await EarthAssetExporter().exportCity(
            collection: collection,
            directoryURL: URL(fileURLWithPath: arguments[3], isDirectory: true)
        )
        print(folder.path)
        exit(0)
    }
    if option == "--export-earth-neighborhood"
    {
        let arguments = CommandLine.arguments
        guard arguments.count == 7, let x = Double(arguments[5]), let z = Double(arguments[6])
        else { throw EarthImportError.invalidContent("Expected preview-folder detail-folder new.messearth local-x local-z") }
        let base = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        let detail = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[3], isDirectory: true))
        let exporter = EarthAssetExporter()
        let profile = try EarthAssetOverviewProfile(geometry: EarthMeshOptimizationProfile(triangleFraction: 0.25, maximumErrorMeters: 4))
        let plan = try await exporter.preflightOverview(collection: base, profile: profile)
        let folder = try await exporter.exportNeighborhood(
            overview: plan,
            detail: detail,
            point: SIMD2(x, z),
            directoryURL: URL(fileURLWithPath: arguments[4], isDirectory: true)
        )
        print(folder.path)
        exit(0)
    }
    if option == "--export-earth-areas" || option == "--export-earth-overview"
    {
        let arguments = CommandLine.arguments
        let isOverview = option == "--export-earth-overview"
        guard arguments.count == (isOverview ? 8 : 7), let fraction = Float(arguments[4]), let error = Float(arguments[5]), let side = Int(arguments[6])
        else
        {
            throw EarthImportError.invalidContent(isOverview
                ? "Usage: --export-earth-overview prepared-folder new.messearth triangle-fraction error-meters overview-image-side detail-image-side"
                : "Usage: --export-earth-areas prepared-folder new-folder triangle-fraction error-meters overview-image-side")
        }
        let collection = try await EarthPreparedCollection.open(directoryURL: URL(fileURLWithPath: arguments[2], isDirectory: true))
        let exporter = EarthAssetExporter()
        let progress: @Sendable (EarthAssetExporter.Progress) -> Void = { value in
            let line = "\(value.phase) \(value.completedModels)/\(value.totalModels)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let start = ContinuousClock.now
        let geometry = try EarthMeshOptimizationProfile(triangleFraction: fraction, maximumErrorMeters: error)
        let plan: EarthAssetExportPlan
        if isOverview
        {
            guard let detail = Int(arguments[7]) else { throw EarthAssetExportError.invalidOverview }
            let profile = try EarthAssetOverviewProfile(geometry: geometry, detailTextureDimension: detail, overviewTextureDimension: side)
            plan = try await exporter.preflightOverview(collection: collection, profile: profile, progress: progress)
        }
        else
        {
            plan = try await exporter.preflight(
                collection: collection,
                overview: geometry,
                overviewTextureDimension: side,
                spatial: EarthAssetSpatialProfile(),
                progress: progress
            )
        }
        let ready = ContinuousClock.now
        _ = try await exporter.export(plan: plan, directoryURL: URL(fileURLWithPath: arguments[3], isDirectory: true), progress: progress)
        func seconds(_ duration: Duration) -> Double
        { Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18 }
        let report: [String: Any] = [
            "models": plan.selectedModelCount, "areas": plan.packageCount, "regions": plan.regionCount,
            "coversEntireSource": plan.coversEntireSource, "bytes": plan.outputByteCount,
            "overviewBytes": plan.overviewByteCount, isOverview ? "manifestSHA256" : "inventorySHA256": plan.manifestSHA256,
            "detailTriangles": plan.detailTriangleCount, "detailTextureBytes": plan.detailTextureByteCount,
            "largestPageBytes": plan.largestPageByteCount, "maximumReportedErrorMeters": plan.maximumReportedErrorMeters,
            "preflightSeconds": seconds(start.duration(to: ready)), "publicationSeconds": seconds(ready.duration(to: .now)),
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    }
    let capture: EarthCapture
    var savedRoot: URL?
    if CommandLine.arguments.dropFirst().first == "--capture"
    {
        let arguments = CommandLine.arguments
        guard arguments.count == 8,
              let latitude = Double(arguments[2]), let longitude = Double(arguments[3]),
              let width = Double(arguments[4]), let depth = Double(arguments[5]), let error = Double(arguments[6])
        else { throw EarthImportError.invalidContent("Usage: --capture latitude longitude width depth error new-folder; supply the API key on stdin.") }
        let keyData = FileHandle.standardInput.readDataToEndOfFile()
        guard keyData.count <= 4096, let key = String(data: keyData, encoding: .utf8)
        else { throw EarthCaptureError.missingAPIKey }
        let request = try EarthCaptureRequest(center: EarthGeographicOrigin(latitude: latitude, longitude: longitude), widthMeters: width, depthMeters: depth, maximumGeometricErrorMeters: error)
        let destination = URL(fileURLWithPath: arguments[7])
        capture = try await EarthCaptureSession(apiKey: key).capture(request: request, recoveryDirectoryURL: destination)
        { progress in
            let line = "Capture: \(progress.sourceRequests)/\(request.maximumSourceRequests) requests; \(progress.visitedTiles) tiles checked; \(progress.downloadedTiles) downloaded; \(progress.downloadedBytes) bytes\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        let root = destination.appendingPathComponent("tileset.json")
        let reopened = try await EarthCaptureImporter().importFile(fileURL: root)
        guard reopened.triangleCount == capture.triangleCount,
              reopened.bounds.minimum == capture.bounds.minimum, reopened.bounds.maximum == capture.bounds.maximum
        else { throw EarthImportError.invalidContent("Saved capture did not reproduce its original geometry/bounds.") }
        savedRoot = root
    }
    else
    {
        let sourceURL: URL
        if let path = CommandLine.arguments.dropFirst().first
        {
            sourceURL = URL(fileURLWithPath: path)
        }
        else
        {
            guard let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)
            else { throw EarthImportError.inaccessibleSource("Bundled reference capture.") }
            sourceURL = fixtures.appendingPathComponent("Orientation/tileset.json")
        }
        capture = try await EarthCaptureImporter().importFile(fileURL: sourceURL)
    }
    var report: [String: Any] = [
        "source": capture.name,
        "meshCount": capture.meshes.count,
        "vertexCount": capture.vertexCount,
        "triangleCount": capture.triangleCount,
        "omittedDegenerateTriangleCount": capture.omittedDegenerateTriangleCount,
        "sourceFileCount": capture.sourceFiles.count,
        "sourceBytes": capture.sourceByteCount,
        "boundsMinimum": [capture.bounds.minimum.x, capture.bounds.minimum.y, capture.bounds.minimum.z],
        "boundsMaximum": [capture.bounds.maximum.x, capture.bounds.maximum.y, capture.bounds.maximum.z],
        "attributions": capture.attributions,
        "isPartial": capture.incompleteReason != nil,
    ]
    if let reason = capture.incompleteReason { report["incompleteReason"] = reason }
    if let savedRoot { report["savedRoot"] = savedRoot.path; report["reopened"] = true }
    let output = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: output, as: UTF8.self))
}
catch
{
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    if CommandLine.arguments.count == 8, CommandLine.arguments[1] == "--capture"
    {
        let root = URL(fileURLWithPath: CommandLine.arguments[7]).appendingPathComponent("tileset.json")
        if FileManager.default.fileExists(atPath: root.path)
        {
            FileHandle.standardError.write(Data("Downloaded sources remain at \(root.path)\n".utf8))
        }
    }
    exit(1)
}
