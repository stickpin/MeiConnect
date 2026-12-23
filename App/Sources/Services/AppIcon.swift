import AppKit

/// MeiConnect's icon as macOS draws it. The app icon (AppIcon.icon, an Icon Composer document)
/// has a light and a dark version, and macOS shows it in the "Icon & widget style" chosen in
/// System Settings > Appearance (Default, Dark, Clear or Tinted) everywhere: Finder, the Dock,
/// the app switcher. Before macOS 26 it is the light icon. MeiConnect never sets its own icon.
enum AppIcon {
    /// For MeiConnect's own windows (About, updates), in the same style as the Dock.
    static var image: NSImage {
        NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
    }
}
