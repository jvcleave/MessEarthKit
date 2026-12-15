import Darwin
import Foundation
import MessEarthKit
import Network

struct EarthPublicAddresses: Sendable
{
    let ipv4: String?
    let ipv6: String?
    let network: String?

    static func offersRecovery(_ message: String) -> Bool
    {
        [EarthServiceRejection.ipRestricted, .permissionDenied].contains
        { EarthCaptureError.serviceRejected(reason: $0, statusCode: 403).localizedDescription == message }
    }

    @concurrent static func lookup() async -> Self
    {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        async let v4 = address("https://api.ipify.org/", session: session)
        async let v6 = address("https://api6.ipify.org/", session: session)
        let (four, six) = await (v4, v6)
        let ipv6 = six.flatMap(publicIPv6)
        return Self(ipv4: four.flatMap(publicIPv4), ipv6: ipv6, network: ipv6.flatMap(localNetwork))
    }

    private static func address(_ endpoint: String, session: URLSession) async -> String?
    {
        do
        {
            let url = URL(string: endpoint)!
            let (bytes, response) = try await session.bytes(from: url)
            defer { bytes.task.cancel() }
            guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            for try await byte in bytes
            {
                guard data.count < 64 else { return nil }
                data.append(byte)
            }
            return String(data: data, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        catch { return nil }
    }

    static func publicIPv4(_ value: String) -> String?
    {
        guard value.utf8.allSatisfy({ $0 == 46 || (48 ... 57).contains($0) }),
              let ip = IPv4Address(value) else { return nil }
        let a = ip.rawValue[0], b = ip.rawValue[1]
        guard a > 0, a < 224, a != 10, a != 127,
              !(a == 100 && (64 ... 127).contains(b)), !(a == 169 && b == 254),
              !(a == 172 && (16 ... 31).contains(b)), !(a == 192 && b == 168),
              !(a == 198 && (18 ... 19).contains(b)) else { return nil }
        return ip.rawValue.map(String.init).joined(separator: ".")
    }

    static func publicIPv6(_ value: String) -> String?
    {
        guard value.allSatisfy({ $0.isHexDigit || $0 == ":" }),
              let ip = IPv6Address(value), ip.rawValue[0] & 0xE0 == 0x20 else { return nil }
        return formattedIPv6(ip.rawValue)
    }

    private static func formattedIPv6(_ bytes: Data) -> String?
    {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return bytes.withUnsafeBytes
        { raw in
            guard let result = inet_ntop(AF_INET6, raw.baseAddress, &buffer, socklen_t(INET6_ADDRSTRLEN)) else { return nil }
            return String(cString: result)
        }
    }

    // Only suggest a /64 for the exact observed address on an active interface.
    // A proxy, translated address or different prefix length gets no subnet advice.
    private static func localNetwork(_ value: String) -> String?
    {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var cursor = head
        while let entry = cursor?.pointee
        {
            cursor = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == AF_INET6,
                  let mask = entry.ifa_netmask, mask.pointee.sa_family == AF_INET6 else { continue }
            let local = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let netmask = mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            if let network = subnet(value, local: withUnsafeBytes(of: local) { Data($0) }, mask: withUnsafeBytes(of: netmask) { Data($0) })
            { return network }
        }
        return nil
    }

    static func subnet(_ value: String, local: Data, mask: Data) -> String?
    {
        guard IPv6Address(value)?.rawValue == local,
              mask == Data(repeating: 255, count: 8) + Data(repeating: 0, count: 8),
              let network = formattedIPv6(local.prefix(8) + Data(repeating: 0, count: 8)) else { return nil }
        return network + "/64"
    }
}
