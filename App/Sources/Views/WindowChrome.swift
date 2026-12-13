import AppKit
import SwiftUI

/// Adjusts the hosting window when the toolbar is hidden: no title text, a transparent
/// title bar, and content that may run up under it. Also reports full-screen changes.
struct WindowChrome: NSViewRepresentable {
    let showToolbar: Bool
    @Binding var isFullScreen: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(to: view.window, chrome: self) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { context.coordinator.attach(to: view.window, chrome: self) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private weak var window: NSWindow?
        private var observers: [NSObjectProtocol] = []
        private var chrome: WindowChrome?

        func attach(to window: NSWindow?, chrome: WindowChrome) {
            self.chrome = chrome
            guard let window else { return }
            if self.window !== window {
                self.window = window
                observers.forEach(NotificationCenter.default.removeObserver)
                observers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        self?.apply()
                    }
                }
            }
            apply()
        }

        private func apply() {
            guard let window, let chrome else { return }
            let hidden = !chrome.showToolbar
            window.titleVisibility = hidden ? .hidden : .visible
            window.titlebarAppearsTransparent = hidden
            if hidden { window.styleMask.insert(.fullSizeContentView) } else { window.styleMask.remove(.fullSizeContentView) }
            window.toolbar?.isVisible = chrome.showToolbar
            let fullScreen = window.styleMask.contains(.fullScreen)
            if chrome.isFullScreen != fullScreen { chrome.isFullScreen = fullScreen }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
