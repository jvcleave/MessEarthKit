import Foundation
import Observation

enum EarthWorkspaceSelection: Hashable, Codable, Sendable
{
    case exportedFiles
    case location(UUID)
    case variant(locationID: UUID, variantID: UUID)

    var locationID: UUID?
    {
        switch self
        {
            case .exportedFiles: nil
            case let .location(id), let .variant(id, _): id
        }
    }

    func resolved(in locations: [EarthLocationRecord]) -> Self?
    {
        if self == .exportedFiles { return self }
        guard let parent = locations.first(where: { $0.id == locationID }) else { return nil }
        if case let .variant(_, id) = self, !parent.variants.contains(where: { $0.id == id })
        { return .location(parent.id) }
        return self
    }

    static func initial(in record: EarthProjectRecord, restoring hint: Self? = nil) -> Self?
    {
        if let restored = hint?.resolved(in: record.locations) { return restored }
        guard let location = record.editingLocation else { return nil }
        if let selected = record.selectedCaptureID, location.variants.contains(where: { $0.id == selected })
        { return .variant(locationID: location.id, variantID: selected) }
        return .location(location.id)
    }
}

struct EarthWorkspaceCamera: Codable, Equatable, Sendable
{
    let latitude: Double
    let longitude: Double
    let distance: Double

    var isValid: Bool
    {
        (-90...90).contains(latitude) && (-180...180).contains(longitude) && distance.isFinite && distance > 0
    }
}

struct EarthWorkspacePreferences: Codable, Equatable, Sendable
{
    let selection: EarthWorkspaceSelection?
    let expanded: Set<UUID>
    let showsInspector: Bool
    let camera: EarthWorkspaceCamera?
    var lastLocationID: UUID?
    var navigatorWidth: Double?
    var inspectorWidth: Double?
    var showsNavigator: Bool?
    var collapsedSections: Set<String>?
}

enum EarthWorkspaceLayout: Equatable
{
    case compact, paired, wide

    init(width: Double)
    {
        self = width < 800 ? .compact : width < 1100 ? .paired : .wide
    }
}

/// Browsing never activates the saved editor or opens an archive.
@MainActor
@Observable
final class EarthProjectWorkspaceState
{
    private(set) var selection: EarthWorkspaceSelection?
    private(set) var expanded: Set<UUID>
    private(set) var lastLocationID: UUID?
    var variantDetail: EarthProjectDetail?
    var variantName = ""

    func cancelVariant()
    {
        variantDetail = nil
        variantName = ""
    }

    private(set) var navigatorWidth: Double = 240
    private(set) var inspectorWidth: Double = 380
    var showsNavigator = true
    {
        didSet { if showsNavigator != oldValue { save() } }
    }
    private(set) var collapsedSections: Set<String> = []
    var filterRequest = 0
    var inspectorRequest = 0

    func revealInspector()
    {
        showsInspector = true
        inspectorRequest &+= 1
    }

    func setWidth(_ value: Double, inspector: Bool)
    {
        if inspector
        {
            guard (340...500).contains(value), inspectorWidth != value else { return }
            inspectorWidth = value
        }
        else
        {
            guard (200...340).contains(value), navigatorWidth != value else { return }
            navigatorWidth = value
        }
        save()
    }

    func setSection(_ name: String, expanded: Bool)
    {
        if expanded { collapsedSections.remove(name) }
        else { collapsedSections.insert(name) }
        save()
    }

    private(set) var revision: UInt64 = 0
    var showsInspector: Bool
    {
        didSet { if oldValue != showsInspector { save() } }
    }
    private(set) var camera: EarthWorkspaceCamera?
    private let persist: (EarthWorkspacePreferences) -> Void

    init(record: EarthProjectRecord, preferences: EarthWorkspacePreferences? = nil, persist: @escaping (EarthWorkspacePreferences) -> Void = { _ in })
    {
        self.persist = persist
        if let preferences, preferences.selection == nil { selection = nil }
        else { selection = .initial(in: record, restoring: preferences?.selection) }
        expanded = preferences?.expanded.intersection(record.locations.map(\.id)) ?? Set(record.editingLocationID.map { [$0] } ?? [])
        showsInspector = preferences?.showsInspector ?? true
        camera = preferences?.camera
        navigatorWidth = preferences?.navigatorWidth ?? 240
        inspectorWidth = preferences?.inspectorWidth ?? 380
        showsNavigator = preferences?.showsNavigator ?? true
        collapsedSections = preferences?.collapsedSections ?? []
        let restoredID = preferences?.lastLocationID
        lastLocationID = selection?.locationID ?? record.locations.first { $0.id == restoredID }?.id ?? record.editingLocationID
    }

    func updateCamera(_ value: EarthWorkspaceCamera)
    {
        guard value.isValid, camera != value else { return }
        camera = value
        save()
    }

    private func save()
    {
        persist(.init(selection: selection, expanded: expanded, showsInspector: showsInspector, camera: camera,
                      lastLocationID: lastLocationID, navigatorWidth: navigatorWidth, inspectorWidth: inspectorWidth,
                      showsNavigator: showsNavigator, collapsedSections: collapsedSections))
    }

    func select(_ row: EarthWorkspaceSelection?, in locations: [EarthLocationRecord])
    {
        if let row, row.resolved(in: locations) != row { return }
        if case let .variant(parent, _) = row { expanded.insert(parent) }
        if selection != row
        {
            if let parent = row?.locationID, selection?.locationID != parent { camera = nil }
            if let parent = row?.locationID { lastLocationID = parent }
            cancelVariant()
            selection = row
            revision &+= 1
        }
        save()
    }

    func setExpanded(_ value: Bool, locationID: UUID)
    {
        if value { expanded.insert(locationID) }
        else { expanded.remove(locationID) }
        save()
    }

    func reconcile(previous: [EarthLocationRecord], current: [EarthLocationRecord])
    {
        let previousExpansion = expanded
        let ids = Set(current.map(\.id))
        let previousLocation = lastLocationID
        if let lastLocationID, !ids.contains(lastLocationID) { self.lastLocationID = nil }
        expanded.formIntersection(ids)
        expanded.formUnion(ids.subtracting(previous.map(\.id)))
        let resolved = selection?.resolved(in: current)
        if resolved != selection { select(resolved, in: current) }
        else if expanded != previousExpansion || lastLocationID != previousLocation { save() }
    }
}
