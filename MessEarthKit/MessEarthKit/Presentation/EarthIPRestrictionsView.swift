import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class EarthNetworkViewModel
{
    private(set) var ipv4: String?
    private(set) var ipv6: String?
    private(set) var checking = false
    private(set) var checked = false
    private(set) var feedback: String?
    @ObservationIgnored private var lookup: Task<Void, Never>?

    func check()
    {
        guard !checking else { return }
        checking = true
        feedback = nil
        checked = false
        ipv4 = nil
        ipv6 = nil
        lookup = Task
        { [weak self] in
            async let v4 = EarthNetworkSettings.publicIP(ipv6: false)
            async let v6 = EarthNetworkSettings.publicIP(ipv6: true)
            let values = await (v4, v6)
            guard let self, !Task.isCancelled else { return }
            ipv4 = values.0
            ipv6 = values.1
            checked = true
            checking = false
            lookup = nil
        }
    }

    func cancel()
    {
        lookup?.cancel()
        lookup = nil
        checking = false
    }

    func copy(_ value: String, label: String, open url: URL?)
    {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string) else { feedback = "Copy failed."; return }
        feedback = label + " copied."
        if let url, !NSWorkspace.shared.open(url) { feedback = label + " copied. Couldn’t open Google Cloud." }
    }
}

struct EarthIPRestrictionsView: View
{
    let settings: EarthSettingsViewModel
    @State private var network = EarthNetworkViewModel()
    @State private var draft: String?
    private var link: String { draft ?? settings.settings?.consoleLink ?? EarthNetworkSettings.credentials }
    private var console: URL? { EarthNetworkSettings.consoleURL(link) }

    var body: some View
    {
        Section("Network & IP Restrictions")
        {
            Text("Check Public IPs contacts ipify over IPv4 and IPv6. It sees your public addresses. No API key is sent. Google Cloud may see a different route, especially with a VPN. Check again after network changes.")
                .font(.caption).foregroundStyle(.secondary)
            if network.checking
            {
                ProgressView("Checking public addresses…").controlSize(.small)
                Button("Cancel", action: network.cancel)
            }
            else
            {
                Button(network.checked ? "Refresh Public IPs" : "Check Public IPs", action: network.check)
            }
            if network.checked
            {
                address("IPv4", value: network.ipv4)
                address("IPv6", value: network.ipv6)
                if let ipv6 = network.ipv6, let prefix = EarthNetworkSettings.networkPrefix(ipv6)
                {
                    address("IPv6 network", value: prefix)
                    Text("A /64 includes other devices. Verify the network range before using it. Temporary IPv6 addresses may rotate.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let feedback = network.feedback { Text(feedback).foregroundStyle(.secondary) }
            TextField("Google Cloud credentials link", text: Binding(get: { link }, set: { draft = $0 }))
                .disabled(settings.settings == nil)
            if let console { Link("Manage API Key Restrictions", destination: console) }
            else { Text("Use an HTTPS Google Cloud credentials page or key details link.").foregroundStyle(.red) }
            HStack
            {
                Button("Save Link") { settings.setConsoleLink(link); draft = nil }.disabled(console == nil || draft == nil)
                Button("Reset Link") { settings.setConsoleLink(nil); draft = nil }
            }.disabled(settings.settings == nil)
        }
        .onDisappear(perform: network.cancel)
    }

    private func address(_ label: String, value: String?) -> some View
    {
        LabeledContent(label)
        {
            if let value
            {
                Text(value).textSelection(.enabled).monospaced()
                Button("Copy") { network.copy(value, label: label, open: nil) }.accessibilityLabel("Copy " + label)
                Button("Copy & Open") { network.copy(value, label: label, open: console) }
                    .disabled(console == nil).accessibilityLabel("Copy " + label + " and open Google Cloud")
            }
            else { Text("Unavailable").foregroundStyle(.secondary) }
        }
    }
}
