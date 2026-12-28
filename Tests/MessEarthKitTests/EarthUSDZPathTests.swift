import Foundation
import MessEarthAssetKit
@testable import MessEarthKit
import MessUSDZArchiveKit
import Testing

struct EarthUSDZPathTests
{
    @Test func originalMeshAndLargePathsSurviveRename() async throws
    {
        let parent = try preparationParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let raw = try preparationArchive(parent: parent, count: 2)
        let profile = try EarthPreparationProfile(maximumPlacementsPerModel: 1)
        let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
        let identity = try EarthCaptureIdentity(locationName: "Fixture", request: raw.request, detailName: "standard")
        let exporter = EarthUSDZExporter()
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: .minimal, identity: identity)
        let top = try #require(plan.sourceMaximumY)
        let points = (0 ..< 60000).map { SIMD3(Double($0) / 60000, Double(top) + 30, -2.5) }
        let paths = EarthExportPathCollection(assetReference: collection.sourceIdentifier, geographicOrigin: raw.request.center.pathOrigin, paths: [
            .init(id: UUID(), name: "Riverside 西", positions: points),
            .init(id: UUID(), name: "Return", positions: [points[1], points[0]]),
        ])
        let json = try paths.encoded()
        #expect(json.count > 1024 * 1024)
        let ordinary = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("ordinary.usdz"))
        let original = try await EarthUSDZExportReader().delivery(fileURL: ordinary.fileURL)
        #expect(original.paths == nil && original.metadata.paths == nil)
        let exported = try await exporter.export(plan: plan, fileURL: parent.appendingPathComponent("with-paths.usdz"), paths: paths)
        let url = parent.appendingPathComponent("moved.usdz")
        try FileManager.default.moveItem(at: exported.fileURL, to: url)
        let archive = try EarthUSDZArchiveReader(url, maximumBytes: exported.byteCount)
        let descriptor = try #require(await exporter.metadata(fileURL: url)?.paths)
        #expect(descriptor.name == "paths.usda" && archive.members.count == 6)
        let layer = try archive.data("paths.usda", maximumBytes: descriptor.byteCount)
        let expected = "#usda 1.0\n(\n customLayerData = {\n  string messEarthPaths = \"\(json.base64EncodedString())\"\n }\n)\n"
        #expect(layer == Data(expected.utf8))
        #expect(descriptor.sha256 == EarthSourceAccess.digest(layer) && descriptor.byteCount == layer.count)
        let delivered = try await EarthUSDZExportReader().delivery(fileURL: url)
        #expect(delivered.paths == paths)
        #expect(delivered.capture.bounds.minimum == original.capture.bounds.minimum)
        #expect(delivered.capture.bounds.maximum == original.capture.bounds.maximum)
        #expect(delivered.capture.attributions == original.capture.attributions)
        #expect(delivered.metadata.triangleCount == original.metadata.triangleCount)
        #expect(delivered.capture.meshes.map(\.triangleIndices) == original.capture.meshes.map(\.triangleIndices))
        #expect(delivered.capture.sourceFiles.first?.data == (try Data(contentsOf: url)))

        let partial = try await exporter.preflight(collection: collection, selection: .only([1]), destination: profile, options: .minimal, identity: identity)
        let optimized = try await exporter.preflight(
            collection: collection,
            destination: profile,
            options: .minimal,
            optimization: .init(triangleFraction: 0.5, maximumErrorMeters: 0.1),
            identity: identity
        )
        let anonymous = try await exporter.preflight(collection: collection, destination: profile, options: .minimal)
        let target = parent.appendingPathComponent("invalid.usdz")
        for unsupported in [partial, optimized, anonymous]
        {
            await #expect(throws: EarthExportPathCollection.Issue.unsupported)
            { try await exporter.export(plan: unsupported, fileURL: target, paths: paths) }
        }
        let other = EarthExportPathCollection(assetReference: String(repeating: "f", count: 64), geographicOrigin: raw.request.center.pathOrigin, paths: paths.paths)
        await #expect(throws: EarthExportPathCollection.Issue.invalid)
        { try await exporter.export(plan: plan, fileURL: target, paths: other) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func rejectsMalformedArchivesEvenWithRecomputedChecksums() async throws
    {
        let parent = try preparationParent()
        defer { try? FileManager.default.removeItem(at: parent) }
        let request = try EarthDownloadRequest(center: .init(latitude: 0, longitude: 0), widthMeters: 40, depthMeters: 10, rotationDegrees: 90)
        let raw = try preparationArchive(parent: parent, count: 1, requestOverride: request)
        let profile = try EarthPreparationProfile()
        let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: parent.appendingPathComponent("prepared"), profile: profile)
        let identity = try EarthCaptureIdentity(locationName: "Fixture", request: request, detailName: "standard")
        let exporter = EarthUSDZExporter()
        let plan = try await exporter.preflight(collection: collection, destination: profile, options: .minimal, identity: identity)
        func route(_ bend: SIMD3<Double>) -> EarthExportPathCollection
        {
            .init(
                assetReference: collection.sourceIdentifier,
                geographicOrigin: request.center.pathOrigin,
                paths: [.init(id: UUID(), name: "Hill", positions: [[0, 12, 0], bend, [2, 12, 0]])]
            )
        }
        let outlier = route([6, 12, 0])
        let url = parent.appendingPathComponent("source.usdz")
        await #expect(throws: EarthExportPathCollection.Issue.outsideCapture)
        { try await exporter.export(plan: plan, fileURL: url, paths: outlier) }
        let paths = route([0, 12, 15])
        let original = try await exporter.export(plan: plan, fileURL: url, paths: paths)
        let archive = try EarthUSDZArchiveReader(url, maximumBytes: original.byteCount)
        let reopened = try await EarthUSDZExportReader().delivery(fileURL: url)
        #expect(reopened.paths == paths)
        let layer = try archive.data("paths.usda", maximumBytes: original.byteCount)
        let root = String(decoding: try archive.data("scene.usda", maximumBytes: original.byteCount), as: UTF8.self)
        let marker = try #require(root.range(of: "string messEarthKitExport = \""))
        let end = try #require(root[marker.upperBound...].firstIndex(of: "\""))
        let value = marker.upperBound ..< end
        let header = try #require(Data(base64Encoded: String(root[value])))
        let valid = try #require(JSONSerialization.jsonObject(with: header) as? [String: Any])
        let descriptor = try #require(valid["paths"] as? [String: Any])
        let json = try paths.encoded()
        let base = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])

        for defect in Defect.allCases
        {
            var metadata = valid
            var resource = descriptor
            var bytes = layer
            switch defect
            {
                case .missing: break
                case .undeclared: metadata["paths"] = nil
                case .null: metadata["paths"] = NSNull()
                case .unsafe: resource["name"] = "../paths.usda"
                case .oversize: resource["byteCount"] = EarthUSDZPathLayer.maximumBytes + 1
                case .length: resource["byteCount"] = layer.count - 1
                case .digest: resource["sha256"] = String(repeating: "1", count: 64)
                case .extraDescriptorField: resource["camera"] = true
                case .partial: metadata["coversEntireSource"] = false
                case .wrapper: bytes.append(Data("def Camera \"Secret\" {}\n".utf8))
                case .outside, .privateField, .wrongFrame, .wrongSource, .extraCoordinate, .utf16:
                    var content = base
                    if defect == .privateField { content["pins"] = [] }
                    if defect == .wrongFrame { content["pathToAsset"] = [Double](repeating: 0, count: 16) }
                    if defect == .wrongSource { content["assetReference"] = String(repeating: "a", count: 64) }
                    if defect == .extraCoordinate
                    {
                        var entries = try #require(content["paths"] as? [[String: Any]])
                        entries[0]["positions"] = [[1, 2, 3], [4, 5, 6, 7]]
                        content["paths"] = entries
                    }
                    let changed: Data
                    if defect == .outside { changed = try outlier.encoded() }
                    else if defect == .utf16 { changed = try #require(String(decoding: json, as: UTF8.self).data(using: .utf16LittleEndian)) }
                    else { changed = try JSONSerialization.data(withJSONObject: content) }
                    let range = try #require(bytes.range(of: json.base64EncodedData()))
                    bytes.replaceSubrange(range, with: changed.base64EncodedData())
            }
            if bytes != layer
            {
                resource["byteCount"] = bytes.count
                resource["sha256"] = EarthSourceAccess.digest(bytes)
            }
            if defect != .undeclared && defect != .null { metadata["paths"] = resource }
            let replacement = try JSONSerialization.data(withJSONObject: metadata).base64EncodedString()
            let scene = Data(root.replacingCharacters(in: value, with: replacement).utf8)
            let damaged = parent.appendingPathComponent("\(defect).usdz")
            var members: [USDZArchiveWriter.Member] = []
            for name in ["scene.usda", "model1.usdc", "model1.usda", "paths.usda"]
            {
                if name == "paths.usda", defect == .missing { continue }
                let file = parent.appendingPathComponent(name)
                let payload: Data
                switch name
                {
                    case "scene.usda": payload = scene
                    case "paths.usda": payload = bytes
                    default: payload = try archive.data(name, maximumBytes: original.byteCount)
                }
                try payload.write(to: file)
                members.append(.init(name: name, fileURL: file))
            }
            try USDZArchiveWriter.write(members, to: damaged)
            if [.null, .unsafe, .oversize, .extraDescriptorField, .partial].contains(defect)
            {
                await #expect(throws: EarthUSDZExportError.self, "\(defect)") { try await exporter.metadata(fileURL: damaged) }
            }
            await #expect(throws: EarthImportError.self, "\(defect)") { try await EarthUSDZExportReader().read(fileURL: damaged) }
        }
    }

    private enum Defect: CaseIterable
    {
        case missing, undeclared, null, unsafe, oversize, length, digest, extraDescriptorField, partial
        case wrapper, outside, privateField, wrongFrame, wrongSource, extraCoordinate, utf16
    }
}
