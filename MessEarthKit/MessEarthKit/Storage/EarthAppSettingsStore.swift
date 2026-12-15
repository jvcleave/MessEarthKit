import Foundation

enum EarthAppSettingsError: Error, LocalizedError, Sendable
{
    case invalidData, unsupportedVersion

    var errorDescription: String?
    {
        switch self
        {
            case .invalidData: "The app settings file is invalid."
            case .unsupportedVersion: "The app settings file uses an unsupported format version."
        }
    }
}

struct EarthAppSettings: Codable, Equatable, Sendable
{
    let version: Int
    var showsUsageDetails: Bool
    var credentialsPage: String?
    var exportFilename: EarthExportFilename?
    var workspaces: [UUID: EarthWorkspacePreferences]?

    func validate() throws
    {
        guard version == 1 else { throw EarthAppSettingsError.unsupportedVersion }
        if let credentialsPage, EarthCloudCredentials.destination(credentialsPage) == nil { throw EarthAppSettingsError.invalidData }
        guard workspaces?.values.contains(where: { value in
            value.camera?.isValid == false || value.navigatorWidth.map { !(200 ... 340).contains($0) } == true
                || value.inspectorWidth.map { !(340 ... 500).contains($0) } == true
        }) != true, exportFilename?.fields.isEmpty != true
        else { throw EarthAppSettingsError.invalidData }
    }

    static let initial = EarthAppSettings(version: 1, showsUsageDetails: false)
}

actor EarthAppSettingsStore
{
    private let files: EarthAppFiles

    init(files: EarthAppFiles) { self.files = files }

    func load() async throws -> EarthAppSettings
    {
        guard let data = try await files.readMetadata(.settings)
        else
        {
            try await save(.initial)
            return .initial
        }
        let settings: EarthAppSettings
        do { settings = try JSONDecoder().decode(EarthAppSettings.self, from: data) }
        catch { throw EarthAppSettingsError.invalidData }
        try settings.validate()
        return settings
    }

    func save(_ value: EarthAppSettings) async throws
    {
        try value.validate()
        try await files.writeMetadata(JSONEncoder().encode(value), location: .settings)
    }
}
