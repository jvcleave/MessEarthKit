import Foundation
import MessEarthKit

struct EarthExportFilename: Codable, Equatable, Sendable
{
    enum Field: String, CaseIterable, Codable, Sendable
    {
        case project = "Project name", location = "Location name", variant = "Variant name"
        case coordinates = "Coordinates", area = "Requested area", detail = "Detail"
        case optimized = "Optimization marker", channels = "Channel tags", date = "Date"
    }

    enum Separator: String, Codable, CaseIterable, Sendable
    {
        case underscore = "_", hyphen = "-", space = " "
    }

    var fields: Set<Field> = [.location, .detail, .optimized, .channels]
    var separator: Separator = .underscore

    func stem(
        project: String,
        location: EarthLocationName,
        variant: String?,
        request: EarthDownloadRequest,
        detail: EarthProjectDetail,
        format: EarthExportFormat?,
        options: EarthExportOptions,
        date: Date = Date()
    ) -> String
    {
        let locale = Locale(identifier: "en_US_POSIX")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        func clean(_ value: String) -> String
        {
            value.components(separatedBy: allowed.inverted).filter { !$0.isEmpty }.joined(separator: separator.rawValue)
                .trimmingCharacters(in: CharacterSet(charactersIn: ".-_ "))
        }
        var parts: [String] = []
        for field in Field.allCases where fields.contains(field)
        {
            switch field
            {
                case .project: parts.append(clean(project))
                case .location:
                    switch location
                    {
                        case let .automatic(city): parts.append(clean(city))
                        case let .custom(name): parts.append(clean(name))
                    }
                case .variant: if let variant { parts.append(clean(variant)) }
                case .coordinates:
                    parts.append(String(format: "%.5f", locale: locale, request.center.latitude))
                    parts.append(String(format: "%.5f", locale: locale, request.center.longitude))
                case .area:
                    parts.append(String(format: "%.0fm2", locale: locale, request.widthMeters * request.depthMeters))
                case .detail: parts.append(detail.title)
                case .optimized: if format?.isOptimized == true { parts.append("optimized") }
                case .channels:
                    guard format != nil else { continue }
                    parts.append("geom")
                    if options.includeNormals { parts.append("norm") }
                    if options.includeVertexColors { parts.append("vcol") }
                    if options.includeTextureCoordinates { parts.append("uv") }
                    if options.includeMaterials { parts.append("mat") }
                    if options.includeTextures { parts.append("tex") }
                case .date: parts.append(date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: separator.rawValue)
    }

    static let nameGuidance = "Enter a name without an extension or leading period. Use letters, numbers, spaces, periods, hyphens or underscores. Keep the full name within 245 bytes."

    static func removingSuffix(_ value: String, fileExtension: String) -> String
    {
        let suffix = "." + fileExtension
        return value.lowercased().hasSuffix(suffix) ? String(value.dropLast(suffix.count)) : value
    }

    static func validated(_ fileName: String, format: EarthExportFormat) throws -> String
    {
        try validated(fileName, suffix: "." + format.fileExtension)
    }

    static func cityPackageName(_ stem: String) throws -> String
    {
        try validated(stem + ".messearth", suffix: ".messearth")
    }

    private static func validated(_ fileName: String, suffix: String) throws -> String
    {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " .-_"))
        let stem = fileName.dropLast(suffix.count)
        guard fileName.hasSuffix(suffix), !stem.isEmpty, !stem.hasPrefix("."),
              !stem.lowercased().hasSuffix(".glb"), !stem.lowercased().hasSuffix(".usdz"),
              suffix != ".messearth" || !stem.lowercased().hasSuffix(suffix),
              stem == stem.trimmingCharacters(in: .whitespaces),
              fileName.utf8.count <= 245, fileName.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else { throw EarthAppFilesError.invalidExportName }
        return fileName
    }

    var example: String
    {
        guard let center = try? EarthGeographicOrigin(latitude: 41.8826, longitude: -87.6226),
              let request = try? EarthLocationArea(center: center).request(detail: .high) else { return "" }
        let name = stem(
            project: "Chicago",
            location: .custom("Millennium Park"),
            variant: "Plaza",
            request: request,
            detail: .high,
            format: .optimizedGLB,
            options: EarthExportFormat.defaultOptions
        )
        return name.isEmpty ? "Choose at least one field" : name + ".glb"
    }
}
