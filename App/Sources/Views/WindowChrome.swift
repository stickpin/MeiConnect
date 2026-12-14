import AppKit
import SwiftUI

/// Shows or hides the window's toolbar the standard macOS way.
///
/// Hidden, a normal window keeps a slim title bar with just the window buttons, above the
/// tab bar. In full screen macOS removes that title bar, so the tab bar is at the very top,
/// and slides it down with the menu bar when the pointer reaches the top edge.
///
/// SwiftUI's `.toolbar(.hidden, for: .windowToolbar)` is not used, because it treats the
/// title bar as part of the toolbar.
struct WindowChrome: NSViewRepresentable {
    let showToolbar: Bool
    /// Puts the usual dot in the red close button while a document has unsaved changes.
    let isEdited: Bool

    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.showToolbar = showToolbar
        view.isEdited = isEdited
    }

    final class ChromeView: NSView {
        var showToolbar = true {
            didSet { scheduleApply() }
        }
        var isEdited = false {
            didSet { window?.isDocumentEdited = isEdited }
        }
        /// Whether SwiftUI gave the window full-size content, to restore with the toolbar.
        private var hadFullSizeContent: Bool?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            hadFullSizeContent = window.styleMask.contains(.fullSizeContentView)
            window.isDocumentEdited = isEdited
            observers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.scheduleApply()
                }
            }
            scheduleApply()
        }

        /// Waits for the current update to finish: changing the window during it would lay
        /// the views out again from inside their own layout.
        private func scheduleApply() {
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            guard let window else { return }
            let frame = window.frame
            window.toolbar?.isVisible = showToolbar
            window.titleVisibility = showToolbar ? .visible : .hidden
            // Content must sit below the title bar, not run up under it.
            let fullSize = showToolbar && hadFullSizeContent == true
            if window.styleMask.contains(.fullSizeContentView) != fullSize {
                if fullSize { window.styleMask.insert(.fullSizeContentView) } else { window.styleMask.remove(.fullSizeContentView) }
            }
            // These changes keep the content's size and resize the window; keep the window's size instead.
            if !window.styleMask.contains(.fullScreen), window.frame != frame {
                window.setFrame(frame, display: true)
            }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
