import AppKit
import SwiftUI

/// Intercept only the workspace window while a draft exists. Forward SwiftUI's
/// window delegate methods and restore its delegate before resuming the close.
struct EarthWindowCloseGuard: NSViewRepresentable
{
    let project: EarthProjectViewModel

    func makeNSView(context: Context) -> GuardView { GuardView() }

    func updateNSView(_ view: GuardView, context: Context)
    {
        view.project = project.hasAreaDraft ? project : nil
        view.install()
    }

    static func dismantleNSView(_ view: GuardView, coordinator: ()) { view.restore() }

    final class GuardView: NSView, NSWindowDelegate
    {
        weak var project: EarthProjectViewModel?
        private weak var original: NSWindowDelegate?
        private weak var guarded: NSWindow?

        override func viewDidMoveToWindow()
        {
            super.viewDidMoveToWindow()
            install()
        }

        func install()
        {
            guard let window, project != nil else { restore(); return }
            guard window.delegate !== self else { return }
            restore()
            guarded = window
            original = window.delegate
            window.delegate = self
        }

        func restore()
        {
            if let guarded, guarded.delegate === self { guarded.delegate = original }
            guarded = nil
            original = nil
        }

        override func responds(to selector: Selector!) -> Bool
        { super.responds(to: selector) || original?.responds(to: selector) == true }

        override func forwardingTarget(for selector: Selector!) -> Any?
        { original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector) }

        func windowShouldClose(_ sender: NSWindow) -> Bool
        {
            guard let project, project.hasAreaDraft else { return original?.windowShouldClose?(sender) ?? true }
            project.leaveArea
            { [weak self, weak sender] in
                self?.restore()
                Task { @MainActor in sender?.performClose(nil) }
            }
            return false
        }
    }
}
