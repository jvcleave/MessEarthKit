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
    let street: String?
    let state: String?

    init(city: String?, district: String?, region: String?, street: String? = nil, state: String? = nil)
    {
        self.city = Self.label(city)
        self.district = Self.label(district)
        self.region = Self.label(region) ?? Self.label(state)
        self.street = Self.label(street)
        self.state = Self.label(state)
    }

    init(address: CLPlacemark, city: String? = nil)
    {
        self.init(
            city: city ?? address.locality,
            district: address.subLocality,
            region: address.subAdministrativeArea,
            street: address.thoroughfare,
            state: address.administrativeArea
        )
    }

    private static func label(_ raw: String?) -> String?
    {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 384 else { return nil }
        return value
    }

    private func qualified(_ place: String?, by locality: String?) -> String?
    {
        guard let place, let locality, place.caseInsensitiveCompare(locality) != .orderedSame else { return nil }
        return "\(place), \(locality)"
    }

    func choices(area: EarthLocationArea, search: EarthMapSearchResult?) -> [EarthLocationName]
    {
        let extent = max(Double(area.widthMeters) ?? 0, Double(area.heightMeters) ?? 0)
        var searchTitle: String?
        if let search, (try? EarthMapSearchResult.coordinates(search.address)) == nil,
           let geometry = try? EarthMapAreaGeometry(area: area)
        {
            let point = MKMapPoint(CLLocationCoordinate2D(latitude: search.origin.latitude, longitude: search.origin.longitude))
            if geometry.rect.contains(point)
            { searchTitle = search.title }
        }
        let landmark = Self.label(searchTitle?.components(separatedBy: " · ").first)
        let ordered: [String?]
        if extent <= 500 { ordered = [landmark, district, city, region] }
        else if extent <= 5000 { ordered = [district, city, region, landmark] }
        else { ordered = [city, region, district, landmark] }
        // Keep the area-aware recommendation ahead of fixed, editable alternatives.
        let ranked = ordered.compactMap { $0 }.map
        { value -> EarthLocationName in
            value == city ? .automatic(city: value) : .custom(value)
        }
        let alternatives = [searchTitle, street, qualified(street, by: city), qualified(district, by: city),
                            city, qualified(city, by: state ?? region), state]
        let fixed = alternatives.compactMap(Self.label).map(EarthLocationName.custom)
        var seen = Set<String>()
        return (ranked + fixed).filter
        { name in
            seen.insert(name.title(area: area).lowercased()).inserted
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
                        continuation.resume(returning: EarthPlaceNames(address: item.placemark, city: item.addressRepresentations?.cityName))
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
                        continuation.resume(returning: EarthPlaceNames(address: address))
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
