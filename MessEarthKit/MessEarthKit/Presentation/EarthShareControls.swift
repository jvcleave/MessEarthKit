import AppKit
import Observation
import SwiftUI

/// The library retains the picker delegate and file leases across navigation.
/// Dismissing the picker and finishing the chosen service are separate events.
@MainActor
@Observable
final class EarthShareCoordinator: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate
{
    private let files: EarthAppFiles
    private(set) var status = ""
    private(set) var canCancel = false
    private(set) var errorMessage: String?
    private(set) var isBusy = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var picker: NSSharingServicePicker?
    @ObservationIgnored private var service: NSSharingService?
    @ObservationIgnored private var completion: CheckedContinuation<Void, Error>?
    @ObservationIgnored private weak var window: NSWindow?

    init(files: EarthAppFiles) { self.files = files }

    func dismissError() { errorMessage = nil }

    func share(_ items: [EarthShareItem], zipped: Bool)
    {
        guard !isBusy, !items.isEmpty else { return }
        window = NSApp.keyWindow
        isBusy = true
        canCancel = true
        errorMessage = nil
        status = zipped ? "Preparing ZIP…" : "Checking files…"
        task = Task
        { [self] in
            defer { task = nil; status = ""; isBusy = false; canCancel = false; window = nil }
            do
            {
                try await files.shareExports(items, zipped: zipped, progress: { [weak self] done, count in
                    Task
                    { @MainActor [weak self] in
                        guard let self, isBusy, picker == nil, service == nil else { return }
                        status = done == count ? "Creating ZIP…" : "Preparing file \(done + 1) of \(count)…"
                    }
                }) { [self] urls in try await present(urls) }
            }
            catch is CancellationError {}
            catch let error as EarthShareError { errorMessage = error.localizedDescription }
            catch { errorMessage = "Couldn’t prepare the selected exports. Check that the files are still available." }
        }
    }

    func reveal(_ item: EarthShareItem)
    {
        Task
        {
            do
            {
                try await files.shareExports([item], zipped: false, progress: { _, _ in })
                { [files] urls in if let url = urls.first { await files.reveal(url) } }
            }
            catch { errorMessage = "This exported file is unavailable." }
        }
    }

    func cancel()
    {
        guard canCancel else { return }
        task?.cancel()
        picker?.close()
    }

    private func present(_ urls: [URL]) async throws
    {
        try Task.checkCancellation()
        guard let window, window.isVisible, let anchor = window.contentView else { throw CancellationError() }
        status = "Choose a sharing service"
        try await withCheckedThrowingContinuation
        { continuation in
            completion = continuation
            let picker = NSSharingServicePicker(items: urls)
            self.picker = picker
            picker.delegate = self
            picker.show(relativeTo: NSRect(x: anchor.bounds.midX, y: anchor.bounds.midY, width: 1, height: 1), of: anchor, preferredEdge: .minY)
        }
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> NSSharingServiceDelegate? { self }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?)
    {
        guard picker === sharingServicePicker else { return }
        guard let service else { finish(.failure(CancellationError())); return }
        self.service = service
        canCancel = false
        status = "Sharing files…"
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any])
    { if service === sharingService { finish(.success(())) } }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error)
    {
        guard service === sharingService else { return }
        if (error as NSError).code == NSUserCancelledError { finish(.failure(CancellationError())) }
        else { finish(.failure(EarthShareError.handoff)) }
    }

    private func finish(_ result: Result<Void, Error>)
    {
        let pending = completion
        completion = nil
        picker = nil
        service = nil
        pending?.resume(with: result)
    }
}

struct EarthShareControls: View
{
    let items: [EarthShareItem]
    @Environment(EarthShareCoordinator.self) private var sharing

    var body: some View
    {
        Group
        {
            Button("Share…") { sharing.share(items, zipped: false) }
            Button("Share as ZIP…") { sharing.share(items, zipped: true) }
        }
        .disabled(items.isEmpty || sharing.isBusy)
    }
}

struct EarthShareStatus: View
{
    let sharing: EarthShareCoordinator

    var body: some View
    {
        if sharing.isBusy || sharing.errorMessage != nil
        {
            HStack
            {
                if let error = sharing.errorMessage
                {
                    EarthErrorMessage(error)
                    Button("Dismiss", action: sharing.dismissError)
                }
                else
                {
                    ProgressView().controlSize(.small)
                    Text(sharing.status)
                    if sharing.canCancel { Button("Cancel", action: sharing.cancel) }
                }
            }.padding().frame(maxWidth: .infinity).background(.bar)
        }
    }
}
