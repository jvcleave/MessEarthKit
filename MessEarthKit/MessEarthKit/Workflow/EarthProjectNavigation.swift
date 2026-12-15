import Foundation
import Observation

enum EarthAppRoute: Hashable, Sendable
{
    case project(UUID), preview(UUID), settings, exportQueue
}

struct EarthNavigationTicket: Sendable
{
    let revision: UInt64
    let route: EarthAppRoute
}

/// A completion may advance only the route that initiated it. Leaving and
/// returning also invalidates the ticket; project work continues independently.
@MainActor
@Observable
final class EarthProjectNavigation
{
    var path: [EarthAppRoute] = []
    {
        didSet { if path != oldValue { revision &+= 1 } }
    }

    private(set) var revision: UInt64 = 0

    var supportsLibraryTools: Bool
    {
        switch path.last
        {
            case nil, .project: true
            case .settings, .exportQueue, .preview: false
        }
    }

    func ticket(route: EarthAppRoute) -> EarthNavigationTicket? { path.last == route ? .init(revision: revision, route: route) : nil }

    @discardableResult
    func advance(_ ticket: EarthNavigationTicket?, to route: EarthAppRoute) -> Bool
    {
        guard let ticket, ticket.revision == revision, path.last == ticket.route else { return false }
        path.append(route)
        return true
    }
}
