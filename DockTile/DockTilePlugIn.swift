import AppKit

/// Draws MeiConnect's Dock icon while the app is closed, as chosen under Settings > Appearance >
/// App icon. The Dock loads this plug-in (Contents/PlugIns, named by NSDockTilePlugIn in the
/// app's Info.plist) for an app kept in the Dock. While MeiConnect runs, the app sets its own
/// icon. Nothing in the app bundle is changed, so the code signature stays valid.
@objc(MeiConnectDockTilePlugIn)
final class DockTilePlugIn: NSObject, NSDockTilePlugIn {
    /// The app's preferences domain and the key of the App icon setting (see AppIcon.swift).
    private static let domain = "app.meiconnect.MeiConnect" as CFString
    private static let key = "appIcon" as CFString
    /// Posted by the app when the setting changes.
    private static let changed = Notification.Name("app.meiconnect.MeiConnect.appIconChanged")

    private var tile: NSDockTile?
    private var observers: [NSObjectProtocol] = []

    func setDockTile(_ dockTile: NSDockTile?) {
        tile = dockTile
        let center = DistributedNotificationCenter.default()
        observers.forEach(center.removeObserver)
        observers = []
        guard dockTile != nil else { return }
        for name in [Self.changed, Notification.Name("AppleInterfaceThemeChangedNotification")] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.update()
            })
        }
        update()
    }

    private func update() {
        guard let tile else { return }
        CFPreferencesAppSynchronize(Self.domain)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let choice = CFPreferencesCopyAppValue(Self.key, Self.domain) as? String ?? "automatic"
        let light: Bool
        switch choice {
        case "light": light = true
        case "dark": light = false
        default:
            let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String
            light = style != "Dark"
        }
        let bundle = Bundle(for: DockTilePlugIn.self)
        guard let url = bundle.url(forResource: light ? "AppIconLight" : "AppIconDark", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        tile.contentView = view
        tile.display()
    }
}
