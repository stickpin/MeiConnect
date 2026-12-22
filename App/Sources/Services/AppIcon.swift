import AppKit

/// Which icon MeiConnect shows in the Dock, the app switcher and About. While it is closed, the
/// Dock tile plug-in (DockTile/) shows the same one; Finder shows the light or dark icon macOS
/// chooses by the icon style in System Settings > Appearance (macOS 26 and later).
enum AppIconChoice: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    static let key = "appIcon"

    static var current: AppIconChoice {
        UserDefaults.standard.string(forKey: key).flatMap(AppIconChoice.init) ?? .automatic
    }
}

/// Sets the Dock icon from the setting; with Automatic it follows macOS's light or dark mode.
@MainActor
enum AppIcon {
    private static var watching: NSObjectProtocol?

    /// Call once at launch, and again when the setting changes.
    static func apply() {
        if watching == nil {
            // macOS posts this when light or dark mode changes (also on Auto at sunset).
            watching = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { apply() }
            }
        }
        let light: Bool
        switch AppIconChoice.current {
        case .automatic: light = !systemIsDark
        case .light: light = true
        case .dark: light = false
        }
        // Always a picture of our own: the app's icon (AppIcon.icon) is light or dark as macOS
        // decides, and the bundle is never changed (that would break the code signature).
        NSApp.applicationIconImage = NSImage(named: light ? "AppIconLight" : "AppIconDark")
        AboutPanel.refresh()
        // The Dock tile plug-in draws the closed app's Dock icon from the same setting.
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("app.meiconnect.MeiConnect.appIconChanged"), object: nil, deliverImmediately: true)
    }

    /// macOS's own mode, not MeiConnect's Theme setting: the Dock belongs to the system.
    private static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}
