import Foundation
@testable import MessEarthKit
import ModelIO
import Testing

private func projectExportService(files: EarthAppFiles, store: EarthProjectStore, projectID: UUID, cityLookup: @escaping EarthProjectStore.CityLookup = { _ in throw EarthLocationNamingError.cityUnavailable }) -> EarthProjectExportService
{
    EarthProjectExportService(projectID: projectID, files: files, store: store, prepare: { archive, profile, progress in
        let directory = try await files.newArtifactDirectory(projectID: projectID, kind: .prepared)
        return try await EarthModelPreparer().prepare(archive: archive, directoryURL: directory, profile: profile, progress: progress)
    }, cityLookup: cityLookup)
}

@MainActor private func settleRename(_ draft: EarthExportRenameViewModel) async throws
{
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while draft.isResolving, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(!draft.isResolving)
}

@MainActor private func settleExport(_ export: EarthProjectExportViewModel) async throws
{
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(10))
    while export.isBusy || export.isLoadingHistory, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(!export.isBusy && !export.isLoadingHistory)
}

@Test func optimizedGeometryErrorRequiresACompleteMeasurement()
{
    let locale = Locale(identifier: "fr_FR")
    #expect(EarthExportOptimizationSettings.geometryErrorMeters("0,25", locale: locale) == 0.25)
    #expect(EarthExportOptimizationSettings.geometryErrorMeters("0") == 0)
    for invalid in ["", "-1", "1xyz", "2 m", "nan", "1e100", "0.5.2"]
    {
        #expect(EarthExportOptimizationSettings.geometryErrorMeters(invalid) == nil)
    }
}

@Test func projectExportCityPreparesOfflineAndKeepsPackagesOutsideProjectStorage() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root.appendingPathComponent("Managed"))
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let source = try await projectSourceFixture(files: files, projectID: project.id)
    let record = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: source)
    let id = try #require(record.selectedCaptureID)
    let service = projectExportService(files: files, store: store, projectID: project.id)
    await #expect(throws: EarthAppFilesError.invalidLocation)
    { try await service.exportCity(variantID: id, stem: "City", parent: files.storageRootURL, revealInFinder: false) { _ in } }
    await #expect(throws: EarthAppFilesError.invalidExportName)
    { try await service.exportCity(variantID: id, stem: "../City", parent: root, revealInFinder: false) { _ in } }
    let package = try await service.exportCity(variantID: id, stem: "City", parent: root, revealInFinder: false) { _ in }
    #expect(package.lastPathComponent == "City.messearth")
    let data = try Data(contentsOf: package.appendingPathComponent("manifest.json"))
    let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(manifest["version"] as? Int == 3)
    #expect(try await store.openVariant(id: project.id, variantID: id).prepared?.coversEntireSource == true)
    #expect(try await service.exports().isEmpty)
}

private enum ProjectExportChoice: CaseIterable, Sendable
{
    case full, untextured, minimal, custom
}

// Existing authored fixture covers naming, exact identity and shared placement.
// Exercise toggle/dependency choices through the real job and immutable output;
// changing controls mid-job and cancellation cannot alter the published export.
@Test(arguments: ProjectExportChoice.allCases)
@MainActor private func projectExportPreservesNamedCaptureAndOptions(choice: ProjectExportChoice) async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let center = try EarthGeographicOrigin(latitude: 41.87811347, longitude: -87.62980539, ellipsoidHeight: 123.456789)
    let raw = try await projectSourceFixture(files: files, projectID: project.id, placements: 3, origin: center)
    let registered = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: raw)
    let variantID = try #require(registered.selectedCaptureID)
    let capture = try #require(registered.currentCapture)
    let locationID = try #require(registered.editingLocationID)
    var edit = try #require(registered.editingLocation).edit
    edit.title = "Chicago / Downtown · 41.87811, -87.62981"
    _ = try await store.updateEditor(id: project.id, locations: [locationID: edit])
    let directory = try await files.newArtifactDirectory(projectID: project.id, kind: .prepared)
    let profile = try EarthPreparationProfile(maximumPlacementsPerModel: 1)
    let collection = try await EarthModelPreparer().prepare(archive: raw, directoryURL: directory, profile: profile)
    _ = try await store.recordPreparation(id: project.id, variantID: variantID, preparation: .init(
        id: #require(UUID(uuidString: directory.lastPathComponent)),
        captureID: capture.id,
        profile: profile
    ))
    let other = try await projectSourceFixture(files: files, projectID: project.id)
    let record = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: other)
    let otherID = try #require(record.selectedCaptureID)
    let original = try Data(contentsOf: #require(collection.rootSourceURL))
    let service = projectExportService(files: files, store: store, projectID: project.id)
    let export = EarthProjectExportViewModel(service: service)
    export.setFormat(.glb, variantID: variantID)
    switch choice
    {
        case .full: export.setOption(.vertexColors, included: true, variantID: variantID)
        case .untextured: export.setOption(.textures, included: false, variantID: variantID)
        case .minimal, .custom:
            for field in EarthProjectExportField.allCases { export.setOption(field, included: false, variantID: variantID) }
    }
    if choice == .custom
    {
        export.setOption(.textures, included: true, variantID: variantID)
        export.setOption(.materials, included: false, variantID: variantID)
        #expect(!export.options(for: variantID).includeTextures)
        export.setOption(.textures, included: true, variantID: variantID)
        export.setOption(.textureCoordinates, included: false, variantID: variantID)
        #expect(!export.options(for: variantID).includeTextures)
        export.setOption(.textures, included: true, variantID: variantID)
    }
    let options: EarthGLBExportOptions
    switch choice
    {
        case .full: options = .init(includeNormals: false)
        case .untextured: options = .init(includeNormals: false, includeVertexColors: false, includeTextures: false)
        case .minimal: options = .minimal
        case .custom: options = .init(includeNormals: false, includeVertexColors: false)
    }
    #expect(export.format(for: otherID) == .usdz)
    #expect(export.options(for: otherID) == EarthExportOptions(includeNormals: false, includeVertexColors: false))
    export.export(variantID: variantID, saveEdits: {}, onFinished: {})
    export.setOption(.vertexColors, included: !options.includeVertexColors, variantID: variantID)
    #expect(export.isLoading && export.options(for: variantID) == options)
    try await settleExport(export)
    try #require(export.errorMessage == nil && export.historyError == nil)
    let item = try #require(export.exports(for: variantID).first)
    let saved = item.record
    let target = try await files.exportFileURL(projectID: project.id, record: saved)
    #expect(item.fileIsAvailable && saved.source == capture && saved.includeTextures == options.includeTextures)
    #expect(item.exportedOptions == options && item.contentsError == nil)
    #expect(export.exports(for: otherID).isEmpty)
    let suffix: String
    switch choice
    {
        case .full: suffix = "_geom_vcol_uv_mat_tex"
        case .untextured: suffix = "_geom_uv_mat"
        case .minimal: suffix = "_geom"
        case .custom: suffix = "_geom_uv_mat_tex"
    }
    #expect(target.lastPathComponent == "Chicago_Downtown_41.87811_-87.62981_Standard\(suffix).glb")
    let info = try EarthGLBInfo.decode(Data(contentsOf: EarthGLBInfo.companionURL(target)))
    #expect(info.name == edit.title && info.geometry.triangleCount == 42 && info.exportOptions == options)
    let output = try await files.projectLocations(id: project.id).outputURL
    #expect(target.deletingLastPathComponent().deletingLastPathComponent() == output)
    let imported = try await EarthCaptureImporter().importFile(fileURL: target)
    #expect(imported.name == edit.title && imported.triangleCount == 42)
    if options.includeTextures { #expect(imported.materials.contains { $0.baseColorTexture != nil }) }
    else { #expect(imported.materials.allSatisfy { $0.baseColorTexture == nil }) }
    #expect(imported.identity == (try EarthCaptureIdentity(locationName: edit.title, request: raw.request, detailName: "standard")))
    #expect(info.geographicOrigin == center && info.captureIdentity == imported.identity)
    let json = try EarthGLBDecoder(limits: EarthImportLimits()).preflight(data: Data(contentsOf: target))
    for mesh in try #require(json["meshes"] as? [[String: Any]])
    {
        for primitive in try #require(mesh["primitives"] as? [[String: Any]])
        { #expect(try #require(primitive["attributes"] as? [String: Any])["NORMAL"] == nil) }
    }
    let extras = try #require(json["extras"] as? [String: Any])
    let recordedOptions = try JSONSerialization.data(withJSONObject: #require(extras["messEarthKitExportOptions"]))
    #expect(try JSONDecoder().decode(EarthGLBExportOptions.self, from: recordedOptions) == options)
    let scenes = try #require(json["scenes"] as? [[String: Any]])
    let roots = try #require(scenes[0]["nodes"] as? [Int])
    let nodes = try #require(json["nodes"] as? [[String: Any]])
    #expect(scenes[0]["name"] as? String == edit.title && nodes[roots[0]]["name"] as? String == edit.title)
    #expect(abs(imported.bounds.maximum.x - 25) < 0.001)
    let publishedBytes = try Data(contentsOf: target)
    let cancelled = Task
    {
        try await service.export(variantID: variantID, options: .untextured)
        { progress in
            if case let .exporting(value) = progress, value.phase == .writing, value.completedModels == 1
            { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    let retained = try await files.artifactDirectories(projectID: project.id, kind: .output)
    #expect(retained.map { $0.url.resolvingSymlinksInPath() } == [target.deletingLastPathComponent().resolvingSymlinksInPath()])
    let reopened = projectExportService(files: files, store: EarthProjectStore(files: files), projectID: project.id)
    #expect(try await reopened.exports().map(\.record) == [saved])
    #expect(try Data(contentsOf: target) == publishedBytes)
    #expect(try await store.record(id: project.id) == record)
    #expect(try Data(contentsOf: #require(collection.rootSourceURL)) == original)
}

// Missing preparation must be recorded on the requested variant without moving
// selection. Repeated exports remain separate and missing files retain provenance.
@Test @MainActor func projectExportPreparesVariantOfflineAndRestoresSeparateHistories() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let rawA = try await projectSourceFixture(files: files, projectID: project.id)
    let first = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: rawA)
    let a = try #require(first.selectedCaptureID)
    let rawB = try await projectSourceFixture(files: files, projectID: project.id)
    let before = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: rawB)
    let b = try #require(before.selectedCaptureID)
    let service = projectExportService(files: files, store: store, projectID: project.id)
    #expect(try await files.readMetadata(.exports(project.id)) == nil)
    let initial = try await service.export(variantID: a, options: .full, progress: { _ in })
    let prepared = try await store.record(id: project.id)
    #expect(prepared.selectedCaptureID == b && prepared.editingLocationID == before.editingLocationID)
    #expect(prepared.captures.first { $0.id == a }?.preparation == initial.output.preparation)
    #expect(prepared.captures.first { $0.id == b }?.preparation == nil)
    let again = try await service.export(variantID: a, options: .untextured, progress: { _ in })
    #expect(again.output.id != initial.output.id && again.output.preparation == initial.output.preparation)
    #expect(try await store.record(id: project.id) == prepared)
    let other = try await service.export(variantID: b, options: .untextured, progress: { _ in })
    let restored = EarthProjectExportViewModel(service: projectExportService(files: files, store: EarthProjectStore(files: files), projectID: project.id))
    restored.reloadHistory()
    try await settleExport(restored)
    #expect(restored.historyError == nil && Set(restored.exports(for: a).map(\.id)) == [initial.output.id, again.output.id])
    #expect(restored.exports(for: b).map(\.id) == [other.output.id])
    try FileManager.default.removeItem(at: initial.fileURL)
    restored.reloadHistory()
    try await settleExport(restored)
    #expect(restored.history.count == 3 && restored.history.first { $0.id == initial.output.id }?.fileIsAvailable == false)
    #expect(restored.history.filter(\.fileIsAvailable).count == 2)
    try Data([0]).write(to: again.fileURL)
    restored.reloadHistory()
    try await settleExport(restored)
    let damaged = try #require(restored.history.first { $0.id == again.output.id })
    #expect(restored.historyError == nil && damaged.contentsError != nil && damaged.exportedOptions == nil)
    #expect(restored.history.first { $0.id == other.output.id }?.exportedOptions == .untextured)
}

private enum ExportHistoryCorruption: CaseIterable, Sendable { case malformed, version, project }

// Pending names/areas must save before any source lookup or output publication.
@Test @MainActor func projectExportStopsWhenPendingEditsCannotBeSaved() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let export = EarthProjectExportViewModel(service: projectExportService(files: files, store: store, projectID: project.id))
    var finished = false
    export.export(variantID: UUID(), saveEdits: { throw EarthAppFilesError.storage }, onFinished: { finished = true })
    try await settleExport(export)
    #expect(finished && export.errorMessage == EarthAppFilesError.storage.localizedDescription)
    #expect(try await files.readMetadata(.exports(project.id)) == nil)
    #expect(try await files.artifactDirectories(projectID: project.id, kind: .output).isEmpty)
}

// Independent history must reject corruption without erasing it or adopting
// untracked output folders; a bad history blocks export before file publication.
@Test(arguments: ExportHistoryCorruption.allCases)
private func projectExportRejectsInvalidHistoryWithoutReplacement(corruption: ExportHistoryCorruption) async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let data: Data
    switch corruption
    {
        case .malformed: data = Data("{".utf8)
        case .version: data = try JSONSerialization.data(withJSONObject: ["version": 2, "projectID": project.id.uuidString, "exports": []])
        case .project: data = try JSONSerialization.data(withJSONObject: ["version": 1, "projectID": UUID().uuidString, "exports": []])
    }
    try await files.writeMetadata(data, location: .exports(project.id))
    let service = projectExportService(files: files, store: store, projectID: project.id)
    await #expect(throws: EarthAppFilesError.invalidMetadata) { try await service.exports() }
    await #expect(throws: EarthAppFilesError.invalidMetadata) { try await service.export(variantID: UUID(), options: .full, progress: { _ in }) }
    #expect(try await files.readMetadata(.exports(project.id)) == data)
    #expect(try await files.artifactDirectories(projectID: project.id, kind: .output).isEmpty)
}

// Publication and metadata are separate atomic writes. A late metadata failure
// must retain the completed GLB and report it explicitly rather than claim success.
@Test private func projectExportRetainsPublishedFileWhenHistoryCannotBeSaved() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let raw = try await projectSourceFixture(files: files, projectID: project.id)
    let registered = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: raw)
    let variantID = try #require(registered.selectedCaptureID)
    let metadataURL = try await files.projectLocations(id: project.id).directoryURL.appendingPathComponent("exports.json")
    let damaged = Data("{".utf8)
    let service = projectExportService(files: files, store: store, projectID: project.id)
    do
    {
        _ = try await service.export(variantID: variantID, options: .untextured)
        { progress in
            if case let .exporting(value) = progress, value.phase == .writing, value.completedModels == 1
            {
                do { try damaged.write(to: metadataURL) }
                catch { Issue.record("Could not install the local metadata-failure fixture.") }
            }
        }
        Issue.record("Expected explicit history-persistence failure.")
    }
    catch let EarthProjectExportError.historyNotSaved(record, _)
    {
        let url = try await files.exportFileURL(projectID: project.id, record: record)
        #expect(try await files.exportFileIsAvailable(projectID: project.id, record: record))
        let imported = try await EarthCaptureImporter().importFile(fileURL: url)
        #expect(imported.identity?.request == raw.request)
        #expect(try await files.readMetadata(.exports(project.id)) == damaged)
    }
}

// Renaming preserves immutable bytes/provenance and survives reopening. Reject
// traversal/collisions and roll back both files when history cannot be written.
@Test @MainActor private func projectExportRenamePreservesCompanionAndRollsBackFailure() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files, cityLookup: { _ in "Chicago" })
    let project = try await store.create()
    let center = try EarthGeographicOrigin(latitude: 41.87811347, longitude: -87.62980539)
    let raw = try await projectSourceFixture(files: files, projectID: project.id, origin: center)
    let registered = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: raw)
    _ = try await store.restoreAutomaticLocationName(id: project.id, locationID: #require(registered.editingLocationID))
    let service = projectExportService(files: files, store: store, projectID: project.id, cityLookup: { point in
        #expect(point == center)
        return "Chicago"
    })
    let result = try await service.export(variantID: #require(registered.selectedCaptureID), options: .untextured, progress: { _ in })
    #expect(result.fileURL.lastPathComponent == "Chicago_41.88_-87.63_40000m2_Standard_geom_norm_vcol_uv_mat.glb")
    #expect(result.output.source.request == raw.request)
    let other = try await store.addLocation(id: project.id, center: EarthGeographicOrigin(latitude: 40.7, longitude: -74), title: "Elsewhere")
    var otherArea = try #require(other.editingLocation).edit
    otherArea.area.widthMeters = "300"
    otherArea.area.heightMeters = "500"
    _ = try await store.updateEditor(id: project.id, locations: [#require(other.editingLocationID): otherArea])
    let before = try await store.record(id: project.id)
    let metadata = try #require(try await files.readMetadata(.exports(project.id)))
    let bytes = try Data(contentsOf: result.fileURL)
    let infoBytes = try Data(contentsOf: EarthGLBInfo.companionURL(result.fileURL))
    let export = EarthProjectExportViewModel(service: service)
    let draft = export.renameDraft(for: result.output)
    draft.useAutomaticName()
    try await settleRename(draft)
    #expect(draft.name == "Chicago_41.88_-87.63_40000m2_Standard_geom_norm_vcol_uv_mat")
    #expect(try await files.readMetadata(.exports(project.id)) == metadata)
    #expect(try Data(contentsOf: result.fileURL) == bytes)
    let unavailable = EarthExportRenameViewModel(record: result.output, automaticName: { throw EarthLocationNamingError.cityUnavailable })
    unavailable.useAutomaticName()
    try await settleRename(unavailable)
    #expect(unavailable.errorMessage != nil && unavailable.name == String(result.output.fileName.dropLast(4)))
    await #expect(throws: EarthAppFilesError.invalidExportName)
    { try await service.rename(result.output, to: "../Escaping") }
    let collision = result.fileURL.deletingLastPathComponent().appendingPathComponent("Existing.glb.info.json")
    try infoBytes.write(to: collision)
    await #expect(throws: EarthAppFilesError.invalidLocation)
    { try await service.rename(result.output, to: "Existing") }
    #expect(try Data(contentsOf: collision) == infoBytes)
    await #expect(throws: EarthAppFilesError.invalidMetadata)
    {
        try await files.renameExport(projectID: project.id, record: result.output, name: "Rolled back", originalMetadata: metadata, updatedMetadata: Data())
    }
    #expect(try await files.readMetadata(.exports(project.id)) == metadata)
    #expect(try Data(contentsOf: result.fileURL) == bytes)
    #expect(try Data(contentsOf: EarthGLBInfo.companionURL(result.fileURL)) == infoBytes)
    draft.setName("City Model.GLB")
    export.rename(result.output, to: draft.name)
    #expect(export.isBusy && export.isManagingHistory)
    // A second action cannot act on stale history while the first is pending.
    export.delete(result.output)
    try await settleExport(export)
    try #require(export.managementError == nil && export.historyError == nil)
    let renamed = try #require(export.history.first?.record)
    var expected = result.output
    expected.fileName = "City Model.glb"
    #expect(renamed == expected)
    #expect(!FileManager.default.fileExists(atPath: result.fileURL.path))
    let finalItems = try await service.rename(renamed, to: "city model")
    let final = try #require(finalItems.first?.record)
    let target = try await files.exportFileURL(projectID: project.id, record: final)
    #expect(final.fileName == "city model.glb")
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).contains(final.fileName))
    #expect(try Data(contentsOf: target) == bytes)
    #expect(try Data(contentsOf: EarthGLBInfo.companionURL(target)) == infoBytes)
    try FileManager.default.removeItem(at: EarthGLBInfo.companionURL(target))
    let withoutCompanion = try #require(try await service.rename(final, to: "Without companion").first?.record)
    let withoutCompanionURL = try await files.exportFileURL(projectID: project.id, record: withoutCompanion)
    #expect(try Data(contentsOf: withoutCompanionURL) == bytes)
    #expect(!FileManager.default.fileExists(atPath: EarthGLBInfo.companionURL(withoutCompanionURL).path))
    let reopened = projectExportService(files: files, store: EarthProjectStore(files: files), projectID: project.id)
    let reopenedItems = try await reopened.exports()
    #expect(reopenedItems.map(\.record) == [withoutCompanion])
    #expect(reopenedItems.first?.exportedOptions == .untextured && reopenedItems.first?.contentsError == nil)
    #expect(try await store.record(id: project.id) == before)
    // Reuse the authored source GLB to represent an older output without the
    // newer channel metadata. Auto must not invent tags from current toggles.
    let legacyTile = try #require(FileManager.default.contentsOfDirectory(at: raw.directoryURL.appendingPathComponent("tiles"), includingPropertiesForKeys: nil).first { $0.pathExtension == "glb" })
    let legacyBytes = try Data(contentsOf: legacyTile)
    try legacyBytes.write(to: withoutCompanionURL)
    #expect(try await service.automaticName(for: withoutCompanion) == "Chicago_41.88_-87.63_40000m2_Standard.glb")
    #expect(try Data(contentsOf: withoutCompanionURL) == legacyBytes)
}

private enum ExportDeletionCase: CaseIterable, Sendable { case available, missing, trashFailure, escapingOutput }

// Use an injected Trash destination, never the user's Trash. Scope is one
// output folder; failure restores history, and missing folders stay absent.
@Test(arguments: ExportDeletionCase.allCases)
@MainActor private func projectExportDeletionPreservesVariantAndOtherExports(scenario: ExportDeletionCase) async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let trash = root.appendingPathComponent("Trash", isDirectory: true)
    let files = try EarthAppFiles(storageRootURL: root.appendingPathComponent("App", isDirectory: true), trash: { url in
        if scenario == .trashFailure { throw EarthAppFilesError.storage }
        try FileManager.default.moveItem(at: url, to: trash)
    })
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let raw = try await projectSourceFixture(files: files, projectID: project.id)
    let registered = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: raw)
    let service = projectExportService(files: files, store: store, projectID: project.id)
    let variantID = try #require(registered.selectedCaptureID)
    let removed = try await service.export(variantID: variantID, options: .untextured, progress: { _ in })
    let retained = try await service.export(variantID: variantID, options: .minimal, progress: { _ in })
    let before = try await store.record(id: project.id)
    let sourceBytes = try Data(contentsOf: #require(raw.rootSourceURL))
    let retainedBytes = try Data(contentsOf: retained.fileURL)
    let removedBytes = try Data(contentsOf: removed.fileURL)
    let infoBytes = try Data(contentsOf: EarthGLBInfo.companionURL(removed.fileURL))
    let metadata = try await files.readMetadata(.exports(project.id))
    let folder = removed.fileURL.deletingLastPathComponent()
    if scenario == .missing { try FileManager.default.removeItem(at: folder) }
    if scenario == .escapingOutput
    {
        let external = root.appendingPathComponent("External")
        try FileManager.default.moveItem(at: folder, to: external)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: external)
        await #expect(throws: EarthAppFilesError.invalidLocation) { try await service.delete(removed.output) }
        #expect(try await files.readMetadata(.exports(project.id)) == metadata)
        #expect(try Data(contentsOf: external.appendingPathComponent(removed.output.fileName)) == removedBytes)
    }
    else
    {
        let export = EarthProjectExportViewModel(service: service)
        export.delete(removed.output)
        #expect(export.isBusy)
        try await settleExport(export)
        if scenario == .trashFailure
        {
            #expect(export.managementError == EarthAppFilesError.storage.localizedDescription)
            #expect(try await files.readMetadata(.exports(project.id)) == metadata)
            #expect(try Data(contentsOf: removed.fileURL) == removedBytes)
            #expect(try Data(contentsOf: EarthGLBInfo.companionURL(removed.fileURL)) == infoBytes)
        }
        else
        {
            #expect(export.managementError == nil && export.history.map(\.record) == [retained.output])
            #expect(!FileManager.default.fileExists(atPath: folder.path))
            let reopened = projectExportService(files: files, store: EarthProjectStore(files: files), projectID: project.id)
            #expect(try await reopened.exports().map(\.record) == [retained.output])
            if scenario == .available
            {
                #expect(try Data(contentsOf: trash.appendingPathComponent(removed.output.fileName)) == removedBytes)
                #expect(try Data(contentsOf: EarthGLBInfo.companionURL(trash.appendingPathComponent(removed.output.fileName))) == infoBytes)
            }
        }
    }
    #expect(try Data(contentsOf: retained.fileURL) == retainedBytes)
    #expect(try Data(contentsOf: #require(raw.rootSourceURL)) == sourceBytes)
    #expect(try await store.record(id: project.id) == before)
}

@Test(arguments: [EarthExportFormat.usdz, .optimizedUSDZ, .optimizedGLB])
@MainActor private func projectReducedExportRetainsOptionsHistoryAndExtension(format: EarthExportFormat) async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let project = try await store.create()
    let raw = try await projectSourceFixture(files: files, projectID: project.id, mipmapped: true, linearSampling: true)
    let registered = try await projectRegisterSource(files: files, store: store, projectID: project.id, source: raw)
    let variantID = try #require(registered.selectedCaptureID)
    let service = projectExportService(files: files, store: store, projectID: project.id)
    let viewModel = EarthProjectExportViewModel(service: service)
    viewModel.setFormat(format, variantID: variantID)
    viewModel.setOption(.vertexColors, included: false, variantID: variantID)
    let options = viewModel.options(for: variantID)
    #expect(!options.includeNormals && options.includeTextures)
    viewModel.export(variantID: variantID, saveEdits: {}, onFinished: {})
    // The active operation snapshots its format/settings before scheduling work.
    viewModel.setFormat(.glb, variantID: variantID)
    try await settleExport(viewModel)
    #expect(viewModel.errorMessage == nil)
    let item = try #require(viewModel.history.first)
    #expect(item.record.fileName.hasSuffix("." + format.fileExtension) && item.exportedOptions == options)
    let rename = EarthExportRenameViewModel(record: item.record, automaticName: { "New." + format.fileExtension })
    #expect(rename.name + "." + format.fileExtension == item.record.fileName)
    rename.useAutomaticName()
    while rename.isResolving { await Task.yield() }
    #expect(rename.name == "New")
    #expect((item.glbOptimization != nil) == (format == .optimizedGLB))
    #expect((item.usdzMetadata?.optimization != nil) == (format == .optimizedUSDZ))
    let original = try await files.exportFileURL(projectID: project.id, record: item.record)
    #expect(!original.lastPathComponent.contains("_norm_"))
    let decoded: EarthCapture
    if format.isGLB
    { decoded = try await EarthCaptureImporter().importFile(fileURL: original) }
    else
    {
        let asset = MDLAsset(url: original)
        var meshCount = 0
        func checkGeometry(_ object: MDLObject)
        {
            if let mesh = object as? MDLMesh
            {
                meshCount += 1
                #expect(mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3) == nil)
                #expect(mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2) != nil)
            }
            for child in object.children.objects { checkGeometry(child) }
        }
        for index in 0 ..< asset.count { checkGeometry(asset.object(at: index)) }
        #expect(meshCount > 0)
        decoded = try await EarthUSDZExportReader().read(fileURL: original)
    }
    #expect(decoded.triangleCount == 14 && decoded.materials.contains { $0.baseColorTexture != nil })
    let bytes = try Data(contentsOf: original)
    let renamed = try await service.rename(item.record, to: "Renamed Map." + format.fileExtension.uppercased())
    let result = try #require(renamed.first)
    #expect(result.record.fileName == "Renamed Map." + format.fileExtension && result.exportedOptions == options)
    let url = try await files.exportFileURL(projectID: project.id, record: result.record)
    #expect(try Data(contentsOf: url) == bytes)
    let reopened = projectExportService(files: files, store: EarthProjectStore(files: files), projectID: project.id)
    let history = try await reopened.exports()
    #expect(history.count == 1 && history.first?.exportedOptions == options)
    #expect(history.first?.usdzMetadata?.sourceIdentifier == item.usdzMetadata?.sourceIdentifier)
    #expect(history.first?.glbOptimization == item.glbOptimization)
    #expect(try await EarthSourceArchive.open(directoryURL: raw.directoryURL).request == raw.request)
}
