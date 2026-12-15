import Foundation

enum EarthCloudCredentials
{
    static let defaultURL = URL(string: "https://console.cloud.google.com/apis/credentials")!

    // Accept only the Console key editor or a project-specific credential list.
    // Never persist arbitrary browser queries, fragments or API key strings.
    static func destination(_ value: String) -> URL?
    {
        guard value.utf8.count <= 512, !value.contains("AIza"),
              value.wholeMatch(of: #/https:\/\/console\.cloud\.google\.com\/apis\/credentials(\/key\/[a-zA-Z0-9_-]{1,128})?(\?project=[a-z0-9-]{1,63})?/#) != nil
        else { return nil }
        return URL(string: value)
    }
}
