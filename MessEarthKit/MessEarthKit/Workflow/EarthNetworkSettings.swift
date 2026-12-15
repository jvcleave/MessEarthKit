import Foundation
import Network

enum EarthNetworkSettings
{
    static let credentials = "https://console.cloud.google.com/apis/credentials"

    /// Keep arbitrary hosts, embedded credentials and fragments out of settings.
    static func consoleURL(_ value: String) -> URL?
    {
        guard value.utf8.count <= 2048, let parts = URLComponents(string: value),
              parts.scheme == "https", parts.host == "console.cloud.google.com",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.path == "/apis/credentials" || parts.path.hasPrefix("/apis/credentials/key/"),
              !parts.path.contains(".."), !parts.path.contains("\\"),
              parts.queryItems?.allSatisfy({ $0.name == "project" || $0.name == "authuser" }) != false
        else { return nil }
        return parts.url
    }

    static func networkPrefix(_ address: String) -> String?
    {
        guard let ip = IPv6Address(address) else { return nil }
        var bytes = ip.rawValue
        bytes.replaceSubrange(8..<16, with: repeatElement(UInt8(0), count: 8))
        guard let prefix = IPv6Address(bytes) else { return nil }
        return prefix.debugDescription + "/64"
    }

    @concurrent static func publicIP(ipv6: Bool) async -> String?
    {
        let url = URL(string: ipv6 ? "https://api6.ipify.org" : "https://api.ipify.org")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        do
        {
            let (stream, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 10))
            guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            for try await byte in stream
            {
                guard data.count < 64 else { return nil }
                data.append(byte)
            }
            let address = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.contains("%"), ipv6 ? IPv6Address(address) != nil : IPv4Address(address) != nil else { return nil }
            return address
        }
        catch { return nil }
    }
}
