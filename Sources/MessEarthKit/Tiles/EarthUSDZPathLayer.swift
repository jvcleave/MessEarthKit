import Foundation

/// Digest and size cover the entire inert USDA member, including its wrapper.
public struct EarthUSDZPathDescriptor: Codable, Equatable, Sendable
{
    public let name: String
    public let byteCount: Int
    public let sha256: String

    init(layer: Data)
    {
        name = EarthUSDZPathLayer.name
        byteCount = layer.count
        sha256 = EarthSourceAccess.digest(layer)
    }

    private enum CodingKeys: CodingKey { case name, byteCount, sha256 }

    public init(from decoder: any Decoder) throws
    {
        try EarthPathFields.check(decoder, ["name", "byteCount", "sha256"])
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        byteCount = try fields.decode(Int.self, forKey: .byteCount)
        sha256 = try fields.decode(String.self, forKey: .sha256)
        guard name == EarthUSDZPathLayer.name, (1 ... EarthUSDZPathLayer.maximumBytes).contains(byteCount),
              sha256.utf8.count == 64, sha256.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
        else { throw EarthUSDZExportError.sourceChanged }
    }
}

// An omitted descriptor is valid. A present null must fail decoding.
extension KeyedDecodingContainer
{
    func decodeIfPresent(_ type: EarthUSDZPathDescriptor.Type, forKey key: Key) throws -> EarthUSDZPathDescriptor?
    { contains(key) ? try decode(type, forKey: key) : nil }
}

struct EarthUSDZPathLayer: Sendable
{
    static let name = "paths.usda"
    private static let prefix = Data("#usda 1.0\n(\n customLayerData = {\n  string messEarthPaths = \"".utf8)
    private static let suffix = Data("\"\n }\n)\n".utf8)
    static let maximumBytes = prefix.count + (EarthExportPathCollection.maximumBytes + 2) / 3 * 4 + suffix.count

    let bytes: Data
    let descriptor: EarthUSDZPathDescriptor

    init(_ paths: EarthExportPathCollection, plan: EarthUSDZExportPlan) throws
    {
        let collection = plan.source.collection
        guard plan.optimization == nil, plan.coversEntireSource, collection.state == .ready,
              let request = plan.identity?.request else { throw EarthExportPathCollection.Issue.unsupported }
        guard paths.assetReference == collection.sourceIdentifier, paths.geographicOrigin == collection.geographicOrigin
        else { throw EarthExportPathCollection.Issue.invalid }
        let json = try paths.encoded()
        try paths.validateCoverage(request)
        bytes = Self.prefix + json.base64EncodedData() + Self.suffix
        descriptor = EarthUSDZPathDescriptor(layer: bytes)
    }

    static func read(_ archive: EarthUSDZArchiveReader, metadata: EarthUSDZExportMetadata) throws -> EarthExportPathCollection?
    {
        guard let descriptor = metadata.paths else { return nil }
        guard let request = metadata.captureIdentity?.request, archive.members[name]?.count == descriptor.byteCount
        else { throw EarthUSDZArchiveReader.invalid() }
        let bytes = try archive.data(name, maximumBytes: descriptor.byteCount)
        guard EarthSourceAccess.digest(bytes) == descriptor.sha256,
              bytes.count > prefix.count + suffix.count, bytes.starts(with: prefix), bytes.suffix(suffix.count) == suffix
        else { throw EarthUSDZArchiveReader.invalid() }
        let encoded = bytes.dropFirst(prefix.count).dropLast(suffix.count)
        guard let json = Data(base64Encoded: encoded), json.base64EncodedData() == encoded
        else { throw EarthUSDZArchiveReader.invalid() }
        let paths = try EarthExportPathCollection.read(json, assetReference: metadata.sourceIdentifier, origin: metadata.geographicOrigin)
        try paths.validateCoverage(request)
        return paths
    }
}
