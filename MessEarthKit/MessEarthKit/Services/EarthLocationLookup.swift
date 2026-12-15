import Foundation
import MapKit
import MessEarthKit

struct EarthLocation: Sendable
{
    let title: String
    let latitude: Double
    let longitude: Double
}

/// MapKit objects stay in this worker. Each choice retains its own coordinates.
actor EarthLocationLookup
{
    func choices(address: String) async throws -> [EarthMapSearchResult]
    {
        if let result = try EarthMapSearchResult.coordinates(address) { return [result] }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = address
        request.resultTypes = [.address, .pointOfInterest]
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler
        {
            try await search.start()
        } onCancel: {
            search.cancel()
        }
        try Task.checkCancellation()
        return try response.mapItems.prefix(6).compactMap
        { item in
            let coordinate = item.placemark.coordinate
            guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let place = item.placemark.title ?? address
            let title = item.name.map { place.hasPrefix($0) ? place : $0 + " · " + place } ?? place
            return try EarthMapSearchResult(address: address, title: title, origin: .init(latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
    }

    func resolve(address: String) async throws -> EarthLocation
    {
        let results = try await choices(address: address)
        guard results.count == 1, let result = results.first
        else { throw EarthImportError.invalidContent("Choose a result or refine the search.") }
        return EarthLocation(title: result.title, latitude: result.origin.latitude, longitude: result.origin.longitude)
    }
}
