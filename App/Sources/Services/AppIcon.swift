import AppKit

/// Which icon MeiConnect shows in the Dock and the app switcher while it runs.
/// Finder always shows the app's own (dark) icon.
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
        // nil puts back the app's own icon, the dark one.
        NSApp.applicationIconImage = light ? NSImage(named: "AppIconLight") : nil
        AboutPanel.refresh()
    }

    /// macOS's own mode, not MeiConnect's Theme setting: the Dock belongs to the system.
    private static var systemIsDark: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}
