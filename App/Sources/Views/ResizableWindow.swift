import AppKit
import SwiftUI

extension View {
    /// Lets the user resize the window or sheet this view is in, and remembers its size under `name`.
    /// It opens with the size `first` the first time, and never gets smaller than `min`.
    func resizableWindow(_ name: String, min: CGSize, first: CGSize) -> some View {
        frame(minWidth: min.width, idealWidth: first.width, maxWidth: .infinity,
              minHeight: min.height, idealHeight: first.height, maxHeight: .infinity)
            .background(ResizableWindow(key: "windowSize.\(name)", min: min, first: first))
    }
}

private struct ResizableWindow: NSViewRepresentable {
    let key: String
    let min: CGSize
    let first: CGSize

    func makeNSView(context: Context) -> SizeView { SizeView(self) }
    func updateNSView(_ view: SizeView, context: Context) {}

    final class SizeView: NSView {
        private let options: ResizableWindow
        private var observers: [NSObjectProtocol] = []
        private var maskObservation: NSKeyValueObservation?

        init(_ options: ResizableWindow) {
            self.options = options
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            maskObservation = nil
            guard let window else { return }
            let options = options
            observers = [NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak window] _ in
                guard let size = window?.contentLayoutRect.size else { return }
                UserDefaults.standard.set(NSStringFromSize(size), forKey: options.key)
            }]
            // SwiftUI resets the smallest size of sheets, so it is set again for every resize.
            observers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak window] _ in
                if let window { Self.setMinSize(of: window, options.min) }
            })
            // SwiftUI sets the style itself, also later on.
            maskObservation = window.observe(\.styleMask) { window, _ in Self.makeResizable(window) }
            // After SwiftUI has given the window its first size.
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                Self.makeResizable(window)
                let size = UserDefaults.standard.string(forKey: options.key).map(NSSizeFromString) ?? options.first
                var frame = window.frame
                // The title bar, if there is one.
                let extra = NSSize(width: frame.width - window.contentLayoutRect.width,
                                   height: frame.height - window.contentLayoutRect.height)
                Self.setMinSize(of: window, options.min)
                let space = (window.sheetParent ?? window).screen?.visibleFrame.size
                    ?? NSSize(width: CGFloat.infinity, height: .infinity)
                let width = Swift.min(Swift.max(size.width + extra.width, window.minSize.width), space.width)
                let height = Swift.min(Swift.max(size.height + extra.height, window.minSize.height), space.height)
                frame.origin.x -= (width - frame.width) / 2
                frame.origin.y -= height - frame.height
                frame.size = NSSize(width: width, height: height)
                window.setFrame(frame, display: true)
            }
        }

        private static func setMinSize(of window: NSWindow, _ min: CGSize) {
            window.minSize = NSSize(width: min.width + window.frame.width - window.contentLayoutRect.width,
                                    height: min.height + window.frame.height - window.contentLayoutRect.height)
        }

        private static func makeResizable(_ window: NSWindow) {
            if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
