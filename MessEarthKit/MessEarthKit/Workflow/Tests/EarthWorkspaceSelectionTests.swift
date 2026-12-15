import Foundation
@testable import MessEarthKit
import Testing

@MainActor
struct EarthWorkspaceSelectionTests
{
    private func fixture() throws -> EarthProjectRecord
    {
        let date = Date()
        var record = EarthProjectRecord(id: UUID(), date: date)
        let area = try EarthLocationArea(center: EarthGeographicOrigin(latitude: 41, longitude: -87))
        var first = EarthLocationRecord(date: date, name: .custom("Park"), area: area)
        first.frozenAt = date
        for _ in 0..<2
        {
            let capture = try EarthProjectCapture(id: UUID(), request: area.request(detail: .standard))
            first.variants.append(.init(capture: capture, locationID: first.id, detail: .standard, createdAt: date))
        }
        let second = EarthLocationRecord(date: date, name: .custom("Lake"), area: area)
        record.locations = [first, second]
        record.editingLocationID = second.id
        record.selectedCaptureID = first.variants[1].id
        return record
    }

    @Test func projectCardKeepsSavedParentAcrossHistoryAndReopen() throws
    {
        let record = try fixture()
        let parent = record.locations[0]
        var saved: EarthWorkspacePreferences?
        let workspace = EarthProjectWorkspaceState(record: record) { saved = $0 }
        workspace.select(.variant(locationID: parent.id, variantID: parent.variants[0].id), in: record.locations)
        workspace.updateCamera(.init(latitude: 10, longitude: 20, distance: 300))
        workspace.select(.exportedFiles, in: record.locations)
        let reopened = EarthProjectWorkspaceState(record: record, preferences: saved)
        #expect(reopened.selection == .exportedFiles)
        #expect(reopened.lastLocationID == parent.id)
        reopened.reconcile(previous: record.locations, current: [record.locations[1]])
        #expect(reopened.lastLocationID == nil)
    }

    @Test func cardFramingContainsWideAndTallAreas() throws
    {
        var area = try fixture().locations[0].area
        for width in ["10", "2000"]
        {
            area.widthMeters = width
            let geometry = try EarthMapAreaGeometry(area: area)
            let frame = try #require(geometry.thumbnailRect(size: CGSize(width: 300, height: 150)))
            #expect(frame.contains(geometry.rect))
            #expect(abs(frame.width / frame.height - 2) < 0.001)
            #expect(geometry.thumbnailRect(size: .zero) == nil)
        }
    }

    @Test func variantDraftSurvivesInspectorToggleButCannotFollowSelection() throws
    {
        let record = try fixture()
        let workspace = EarthProjectWorkspaceState(record: record)
        workspace.variantDetail = .standard
        workspace.variantName = "First pass"
        workspace.showsInspector.toggle()
        #expect(workspace.variantName == "First pass")
        workspace.select(.location(record.locations[0].id), in: record.locations)
        #expect(workspace.variantDetail == nil && workspace.variantName.isEmpty)
    }

    @Test func libraryCommandsStayOnSupportedRoutes()
    {
        let navigation = EarthProjectNavigation()
        #expect(navigation.supportsLibraryTools)
        let id = UUID()
        navigation.path = [.project(id)]
        #expect(navigation.supportsLibraryTools)
        for route in [EarthAppRoute.preview(id), .settings, .exportQueue]
        {
            navigation.path = [.project(id), route]
            #expect(!navigation.supportsLibraryTools)
        }
    }

    @Test func restorationRespectsTheEditorAndExplicitParentChoice() throws
    {
        var record = try fixture()
        let parent = record.locations[0]
        let child = EarthWorkspaceSelection.variant(locationID: parent.id, variantID: parent.variants[1].id)
        #expect(EarthWorkspaceSelection.initial(in: record) == .location(record.locations[1].id))
        #expect(EarthWorkspaceSelection.initial(in: record, restoring: .location(UUID())) == .location(record.locations[1].id))
        #expect(EarthWorkspaceSelection.initial(in: record, restoring: child) == child)
        record.editingLocationID = parent.id
        #expect(EarthWorkspaceSelection.initial(in: record) == child)
        #expect(EarthWorkspaceSelection.initial(in: record, restoring: .location(parent.id)) == .location(parent.id))
        record.locations[0].variants.removeLast()
        #expect(EarthWorkspaceSelection.initial(in: record, restoring: child) == .location(parent.id))
    }

    @Test func browsingInvalidatesLatePreviewEvenAfterReturningToTheSameRow() throws
    {
        let record = try fixture()
        let workspace = EarthProjectWorkspaceState(record: record)
        let parent = record.locations[0]
        #expect(parent.variantLabel(parent.variants[0]) == "Standard")
        #expect(parent.variantLabel(parent.variants[1]) == "Standard (2)")
        let first = EarthWorkspaceSelection.variant(locationID: parent.id, variantID: parent.variants[0].id)
        workspace.select(first, in: record.locations)
        let revision = workspace.revision
        workspace.setExpanded(false, locationID: parent.id)
        #expect(workspace.selection == first && workspace.revision == revision)
        workspace.select(.variant(locationID: record.locations[1].id, variantID: parent.variants[0].id), in: record.locations)
        #expect(workspace.selection == first)
        workspace.select(.variant(locationID: parent.id, variantID: parent.variants[1].id), in: record.locations)
        #expect(workspace.expanded.contains(parent.id))
        workspace.select(first, in: record.locations)
        #expect(workspace.revision != revision)
        var changed = record.locations
        changed[0].variants.removeLast()
        workspace.reconcile(previous: record.locations, current: changed)
        #expect(workspace.selection == first)
        changed[0].variants.removeAll()
        workspace.reconcile(previous: record.locations, current: changed)
        #expect(workspace.selection == .location(parent.id))
        workspace.reconcile(previous: changed, current: [])
        #expect(workspace.selection == nil && workspace.expanded.isEmpty)
        workspace.select(.exportedFiles, in: [])
        workspace.reconcile(previous: [], current: record.locations)
        #expect(workspace.selection == .exportedFiles && workspace.selection?.locationID == nil)
    }
}

@MainActor
@Test func workspaceSettingsRoundTripWithIndependentCameraAndSelection() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthAppSettingsStore(files: files)
    var settings = try await store.load()
    settings.showsUsageDetails = true
    let projects = EarthProjectStore(files: files)
    let id = try await projects.create().id
    let center = try EarthGeographicOrigin(latitude: 41, longitude: -87)
    let first = try await projects.addLocation(id: id, center: center, title: "First")
    let record = try await projects.addLocation(id: id, center: center, title: "Second")
    let workspace = EarthProjectWorkspaceState(record: record)
    { settings.workspaces = [id: $0] }
    workspace.select(.location(try #require(first.editingLocationID)), in: record.locations)
    workspace.setExpanded(false, locationID: record.locations[1].id)
    workspace.setWidth(310, inspector: false)
    workspace.setWidth(445, inspector: true)
    workspace.setWidth(80, inspector: true)
    workspace.setSection("export", expanded: false)
    workspace.showsInspector = false
    workspace.updateCamera(.init(latitude: 42, longitude: -87, distance: 500))
    try await store.save(settings)
    let loaded = try await store.load()
    #expect(loaded.showsUsageDetails)
    let restored = EarthProjectWorkspaceState(record: record, preferences: loaded.workspaces?[id])
    #expect(restored.navigatorWidth == 310 && restored.inspectorWidth == 445)
    #expect(restored.collapsedSections == ["export"])
    #expect(restored.selection == workspace.selection && !restored.showsInspector)
    #expect(restored.expanded == workspace.expanded && restored.camera == workspace.camera)
    restored.select(.location(record.locations[1].id), in: record.locations)
    #expect(restored.camera == nil)
    settings.workspaces?[id] = .init(selection: nil, expanded: [], showsInspector: true, camera: .init(latitude: 99, longitude: 0, distance: 1))
    let invalid = settings
    await #expect(throws: EarthAppSettingsError.invalidData) { try await store.save(invalid) }
    #expect(try await store.load() == loaded)
    #expect(try await projects.record(id: id) == record)
}

@Test func locationDraftCommitsOnceAndRejectsStaleEdits() async throws
{
    let root = try projectStoreTestRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try EarthAppFiles(storageRootURL: root)
    try await files.initialize()
    let store = EarthProjectStore(files: files)
    let id = try await store.create().id
    var draft = try EarthLocationDraft(center: .init(latitude: 40, longitude: -75))
    draft.location.area.widthMeters = "450"
    draft.location.name = .custom("Park")
    #expect(try await store.record(id: id).locations.isEmpty)
    let saved = try await store.saveLocation(id: id, draft: draft)
    #expect(saved.editingLocation == draft.location)
    await #expect(throws: EarthProjectStoreError.changedLocation) { try await store.saveLocation(id: id, draft: draft) }
    var stale = EarthLocationDraft(location: draft.location, copying: false)
    stale.location.area.widthMeters = "50"
    let copied = EarthLocationDraft(location: draft.location, copying: true)
    let result = try await store.saveLocation(id: id, draft: copied)
    #expect(result.locations.count == 2 && copied.location.id != draft.location.id)
    #expect(!copied.location.isFrozen && copied.location.variants.isEmpty)
    let updated = try await store.updateEditor(id: id, locations: [draft.location.id: stale.location.edit])
    await #expect(throws: EarthProjectStoreError.changedLocation) { try await store.saveLocation(id: id, draft: stale) }
    #expect(try await store.record(id: id) == updated)
}

@Test func mapCoordinateSearchRejectsInvalidPairsAndPreservesAddressText() throws
{
    let result = try #require(try EarthMapSearchResult.coordinates(" 41.88, -87.62 "))
    #expect(result.origin.latitude == 41.88 && result.origin.longitude == -87.62)
    #expect(try EarthMapSearchResult.coordinates("123 Lake St, Chicago") == nil)
    #expect(throws: (any Error).self) { try EarthMapSearchResult.coordinates("99, 180") }
    #expect(throws: (any Error).self) { try EarthMapSearchResult.coordinates("1,2,3") }
}

@Test func networkSettingsValidateConsoleAndIPv6RangeOffline()
{
    #expect(EarthNetworkSettings.consoleURL(EarthNetworkSettings.credentials + "?project=example") != nil)
    #expect(EarthNetworkSettings.consoleURL("https://console.cloud.google.com@example.org/apis/credentials") == nil)
    #expect(EarthNetworkSettings.consoleURL(EarthNetworkSettings.credentials + "?key=private") == nil)
    #expect(EarthNetworkSettings.networkPrefix("2001:db8:1:2:3:4:5:6") == "2001:db8:1:2::/64")
    #expect(EarthNetworkSettings.networkPrefix("192.0.2.1") == nil)
}
