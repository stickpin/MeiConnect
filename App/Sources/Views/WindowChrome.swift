import AppKit
import SwiftUI

/// Gives the window one row at the top: the window buttons over the navigation panel, and the
/// tabs with the toolbar buttons beside them, in the title bar itself.
///
/// The tabs are a title bar accessory, so that they get their clicks; the title bar is
/// transparent and the panel runs up under it. In full screen macOS hides the title bar: the
/// height becomes 0, the accessory goes, and `SessionAreaView` shows the tabs at the very top.
struct WindowChrome: NSViewRepresentable {
    /// Puts the usual dot in the red close button while a document has unsaved changes.
    let isEdited: Bool
    let tabs: AnyView
    /// Where the tabs start: beside the panel, or after the window buttons when it is hidden.
    let leadingInset: CGFloat?
    let onTitlebarHeight: (CGFloat) -> Void

    func makeNSView(context: Context) -> ChromeView { ChromeView() }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.isEdited = isEdited
        view.onTitlebarHeight = onTitlebarHeight
        view.tabs.rootView = tabs
        if view.leadingInset != leadingInset {
            view.leadingInset = leadingInset
            view.scheduleApply()
        }
    }

    final class ChromeView: NSView {
        var isEdited = false {
            didSet { window?.isDocumentEdited = isEdited }
        }
        var onTitlebarHeight: (CGFloat) -> Void = { _ in }
        var leadingInset: CGFloat?
        let tabs = NSHostingView(rootView: AnyView(EmptyView()))
        private lazy var accessory: NSTitlebarAccessoryViewController = {
            let controller = NSTitlebarAccessoryViewController()
            controller.layoutAttribute = .trailing
            controller.view = tabs
            return controller
        }()
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.isDocumentEdited = isEdited
            observers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.didResizeNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.scheduleApply()
                }
            }
            scheduleApply()
        }

        /// Waits for the current update to finish: changing the window during it would lay
        /// the views out again from inside their own layout.
        func scheduleApply() {
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            guard let window else { return }
            let frame = window.frame
            window.toolbar = nil
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
            // These changes keep the content's size and resize the window; keep the window's size instead.
            if !window.styleMask.contains(.fullScreen), window.frame != frame {
                window.setFrame(frame, display: true)
            }
            let isFullScreen = window.styleMask.contains(.fullScreen)
            let height = isFullScreen ? 0 : max(0, (window.frame.height - window.contentLayoutRect.height).rounded())
            onTitlebarHeight(height)
            let installed = window.titlebarAccessoryViewControllers.contains(accessory)
            if height == 0 {
                if installed, let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                    window.removeTitlebarAccessoryViewController(at: index)
                }
            } else {
                // The window buttons take the first 76 points when the panel is hidden.
                let width = max(100, window.frame.width - (leadingInset ?? 76))
                tabs.frame = NSRect(x: 0, y: 0, width: width, height: height)
                if !installed { window.addTitlebarAccessoryViewController(accessory) }
            }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// An empty part of the title bar row: drags the window, and a double click zooms or minimizes it, as set in System Settings.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
                if action == "Minimize" { window.performMiniaturize(nil) } else if action != "None" { window.performZoom(nil) }
                return
            }
            window.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
