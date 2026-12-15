import CoreLocation
import Foundation
import MapKit
import MessEarthKit

/// Rank only names supplied by the chosen search or reverse geocoding.
struct EarthPlaceNames: Sendable
{
    let city: String?
    let district: String?
    let region: String?

    func choices(area: EarthLocationArea, search: EarthMapSearchResult?) -> [EarthLocationName]
    {
        let extent = max(Double(area.widthMeters) ?? 0, Double(area.heightMeters) ?? 0)
        var landmark: String?
        if let search, (try? EarthMapSearchResult.coordinates(search.address)) == nil,
           let geometry = try? EarthMapAreaGeometry(area: area)
        {
            let point = MKMapPoint(CLLocationCoordinate2D(latitude: search.origin.latitude, longitude: search.origin.longitude))
            if geometry.rect.contains(point)
            { landmark = search.title.components(separatedBy: " · ").first }
        }
        let ordered: [String?]
        if extent <= 500 { ordered = [landmark, district, city, region] }
        else if extent <= 5000 { ordered = [district, city, region, landmark] }
        else { ordered = [city, region, district, landmark] }
        var seen = Set<String>()
        return ordered.compactMap
        { raw in
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  value.utf8.count <= 384, seen.insert(value.lowercased()).inserted else { return nil }
            return value == city ? .automatic(city: value) : .custom(value)
        }
    }
}

@MainActor
final class EarthCityLookup
{
    private var cancelRequest: (() -> Void)?

    func resolve(center: EarthGeographicOrigin) async throws -> String
    {
        guard let city = try await places(center: center).city, !city.isEmpty else { throw EarthLocationNamingError.cityUnavailable }
        try EarthLocationName.automatic(city: city).validate()
        return city
    }

    func suggestions(area: EarthLocationArea, search: EarthMapSearchResult?) async throws -> [EarthLocationName]
    {
        let result = try? await places(center: area.center)
        try Task.checkCancellation()
        let choices = (result ?? EarthPlaceNames(city: nil, district: nil, region: nil)).choices(area: area, search: search)
        guard !choices.isEmpty else { throw EarthLocationNamingError.cityUnavailable }
        return choices
    }

    private func places(center: EarthGeographicOrigin) async throws -> EarthPlaceNames
    {
        try Task.checkCancellation()
        let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
        defer { cancelRequest = nil }
        let names: EarthPlaceNames = try await withTaskCancellationHandler
        {
            try await withCheckedThrowingContinuation
            { continuation in
                if #available(macOS 26.0, *)
                {
                    guard let request = MKReverseGeocodingRequest(location: location)
                    else { continuation.resume(throwing: EarthLocationNamingError.cityUnavailable); return }
                    cancelRequest = { request.cancel() }
                    request.getMapItems
                    { items, error in
                        if let error { continuation.resume(throwing: error); return }
                        guard let item = items?.first else { continuation.resume(throwing: EarthLocationNamingError.cityUnavailable); return }
                        let address = item.placemark
                        continuation.resume(returning: EarthPlaceNames(city: item.addressRepresentations?.cityName ?? address.locality,
                                                                     district: address.subLocality, region: address.subAdministrativeArea ?? address.administrativeArea))
                    }
                }
                else
                {
                    let geocoder = CLGeocoder()
                    cancelRequest = { geocoder.cancelGeocode() }
                    geocoder.reverseGeocodeLocation(location, preferredLocale: nil)
                    { placemarks, error in
                        if let error { continuation.resume(throwing: error); return }
                        guard let address = placemarks?.first else { continuation.resume(throwing: EarthLocationNamingError.cityUnavailable); return }
                        continuation.resume(returning: EarthPlaceNames(city: address.locality, district: address.subLocality,
                                                                     region: address.subAdministrativeArea ?? address.administrativeArea))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelRequest?() }
        }
        try Task.checkCancellation()
        return names
    }
}
