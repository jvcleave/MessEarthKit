import AppKit
import MessEarthKit
import Observation
import SwiftUI

@MainActor
@Observable
final class EarthIPRestrictionsViewModel
{
    private(set) var addresses: EarthPublicAddresses?
    private(set) var checking = false
    private(set) var feedback: String?

    func refresh() async
    {
        guard !checking else { return }
        checking = true
        addresses = nil
        feedback = nil
        defer { checking = false }
        let result = await EarthPublicAddresses.lookup()
        if !Task.isCancelled { addresses = result }
    }

    func copy(_ address: String, destination: URL? = nil)
    {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(address, forType: .string)
        else
        {
            feedback = "Could not copy. Select the address and press ⌘C."
            return
        }
        feedback = "Copied \(address)"
        if let destination, !NSWorkspace.shared.open(destination)
        { feedback = "Address copied. Could not open Google Cloud." }
    }
}

struct EarthIPRestrictionsView: View
{
    let destination: URL
    @State private var model = EarthIPRestrictionsViewModel()
    @State private var lookup: Task<Void, Never>?

    var body: some View
    {
        VStack(alignment: .leading, spacing: 10)
        {
            Text("Check uses ipify.org to see your public addresses. Your Google API key stays private. A VPN or proxy may route Google requests differently.")
                .foregroundStyle(.secondary).font(.callout)
            HStack
            {
                Button(model.addresses == nil ? "Check Public IPs" : "Refresh")
                { lookup = Task { await model.refresh() } }
                .disabled(model.checking)
                if model.checking { ProgressView().controlSize(.small) }
                Spacer()
                Link("Open Google Cloud ↗", destination: destination)
            }
            if let result = model.addresses
            {
                row("Public IPv4", result.ipv4)
                row("Public IPv6", result.ipv6)
                if let network = result.network
                {
                    row("IPv6 network", network)
                    Text("Use /64 only on a network you control. It covers rotating addresses and allows any device on that subnet with the key.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if result.ipv4 == nil || result.ipv6 == nil
                { Text("An unavailable address may mean this network lacks that connection or the lookup failed.").font(.caption) }
                if let feedback = model.feedback { Text(feedback).font(.callout) }
            }
            Text("In Google Cloud, select the key used here. Under Application restrictions → IP addresses, paste each needed address separately. Keep the Map Tiles API restriction and save.")
                .font(.callout)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear { lookup?.cancel() }
    }

    private func row(_ title: String, _ value: String?) -> some View
    {
        VStack(alignment: .leading, spacing: 4)
        {
            HStack
            {
                Text(title).fontWeight(.medium)
                Spacer()
                if let value
                {
                    Button("Copy") { model.copy(value) }.accessibilityLabel("Copy \(title)")
                    Button("Copy & Open Google Cloud ↗") { model.copy(value, destination: destination) }
                        .accessibilityLabel("Copy \(title) and open Google Cloud")
                }
                else { Text("Unavailable").foregroundStyle(.secondary) }
            }
            .controlSize(.small)
            if let value { Text(value).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
        }
    }
}

struct EarthIPRecoveryButton: View
{
    let message: String
    let destination: URL
    let canRetry: Bool
    let retry: () -> Void
    @State private var presented = false

    var body: some View
    {
        // Paused archives retain only the package's sanitized error description.
        if EarthPublicAddresses.offersRecovery(message)
        {
            Button("Check IP Restrictions…") { presented = true }
                .sheet(isPresented: $presented)
                {
                    VStack(alignment: .leading, spacing: 16)
                    {
                        Text("Check IP Restrictions").font(.title2.bold())
                        Text(message).textSelection(.enabled)
                        EarthIPRestrictionsView(destination: destination)
                        Divider()
                        HStack
                        {
                            Spacer()
                            Button("Close") { presented = false }.keyboardShortcut(.cancelAction)
                            Button("Retry Download") { presented = false; retry() }.disabled(!canRetry)
                        }
                    }
                    .padding(24).frame(width: 540).fixedSize(horizontal: false, vertical: true)
                }
        }
    }
}
