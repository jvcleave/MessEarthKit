import Foundation
import MessEarthKit

/// Stable user-visible identity, independent of its immutable source attempts.
/// An incomplete attempt can be revised without adding another variant.
struct EarthProjectCaptureVariant: Codable, Equatable, Identifiable, Sendable
{
    let id: UUID
    let capture: EarthProjectCapture
    let locationID: UUID
    let detail: EarthProjectDetail
    let createdAt: Date
    var customName: String?
    var preparation: EarthProjectPreparation?
    let previousCaptures: [EarthProjectCapture]
    var sourceCaptures: [EarthProjectCapture] { previousCaptures + [capture] }
    var title: String { detail.title }

    init(id: UUID? = nil, capture: EarthProjectCapture, locationID: UUID, detail: EarthProjectDetail, createdAt: Date, preparation: EarthProjectPreparation? = nil, previousCaptures: [EarthProjectCapture] = [], customName: String? = nil)
    {
        self.customName = customName
        self.id = id ?? capture.id
        self.capture = capture
        self.locationID = locationID
        self.detail = detail
        self.createdAt = createdAt
        self.preparation = preparation
        self.previousCaptures = previousCaptures
    }

    static func normalizedName(_ value: String) throws -> String?
    {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.utf8.count <= 256, name.rangeOfCharacter(from: .controlCharacters) == nil else { throw EarthLocationNamingError.invalidName }
        return name.isEmpty ? nil : name
    }

    func validate() throws
    {
        if let customName, try Self.normalizedName(customName) != customName { throw EarthProjectStoreError.invalidRecord }
        guard createdAt.timeIntervalSince1970.isFinite,
              sourceCaptures.first?.id == id,
              detail.errorMeters == capture.request.maximumGeometricErrorMeters,
              previousCaptures.allSatisfy({ previous in EarthProjectDetail.allCases.contains { $0.errorMeters == previous.request.maximumGeometricErrorMeters } }),
              Set(sourceCaptures.map(\.id)).count == sourceCaptures.count
        else { throw EarthProjectStoreError.invalidRecord }
        if let preparation, preparation.captureID != capture.id { throw EarthProjectStoreError.invalidRecord }
    }

    private enum CodingKeys: String, CodingKey { case id, capture, locationID, detail, createdAt, preparation, previousCaptures, customName }

    init(from decoder: any Decoder) throws
    {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        customName = try values.decodeIfPresent(String.self, forKey: .customName)
        id = try values.decode(UUID.self, forKey: .id)
        capture = try values.decode(EarthProjectCapture.self, forKey: .capture)
        locationID = try values.decode(UUID.self, forKey: .locationID)
        detail = try values.decode(EarthProjectDetail.self, forKey: .detail)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        preparation = try values.decode(EarthProjectPreparation?.self, forKey: .preparation)
        previousCaptures = try values.decode([EarthProjectCapture].self, forKey: .previousCaptures)
        try validate()
    }

    func encode(to encoder: any Encoder) throws
    {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(customName, forKey: .customName)
        try values.encode(id, forKey: .id)
        try values.encode(capture, forKey: .capture)
        try values.encode(locationID, forKey: .locationID)
        try values.encode(detail, forKey: .detail)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(preparation, forKey: .preparation)
        try values.encode(previousCaptures, forKey: .previousCaptures)
    }
}
