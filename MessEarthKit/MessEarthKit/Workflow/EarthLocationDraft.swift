import Foundation
import MessEarthKit

/// A new ID is allocated in memory. Only the store commits the validated value.
struct EarthLocationDraft: Equatable, Sendable
{
    let original: EarthLocationRecord?
    let initial: EarthLocationRecord
    var location: EarthLocationRecord

    init(center: EarthGeographicOrigin)
    {
        let title = Self.coordinates(center)
        initial = .init(date: Date(), name: .custom(title), area: .init(center: center))
        location = initial
        original = nil
    }

    init(location source: EarthLocationRecord, copying: Bool)
    {
        if copying
        {
            original = nil
            let name: EarthLocationName
            switch source.name
            {
                case .automatic: name = source.name
                case .custom: name = .custom(String((source.displayTitle + " Copy").prefix(100)))
            }
            initial = .init(date: Date(), name: name, area: source.area, detail: source.nextVariantDetail)
        }
        else
        {
            original = source
            initial = source
        }
        location = initial
    }

    static func coordinates(_ center: EarthGeographicOrigin) -> String
    {
        String(format: "%.6f, %.6f", locale: Locale(identifier: "en_US_POSIX"), center.latitude, center.longitude)
    }

    func validate() throws
    {
        guard !location.isFrozen, location.variants.isEmpty, location.id == initial.id else { throw EarthProjectStoreError.frozenLocation }
        guard !location.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw EarthLocationNamingError.invalidName }
        try location.validate()
        _ = try location.area.request(detail: .standard)
        _ = try EarthMapAreaGeometry(area: location.area)
    }
}
