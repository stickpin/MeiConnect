import AppKit

/// The standard About window, showing only "Version x.y" (no build number in brackets),
/// with a thank-you to the projects MeiConnect is built on and links to them.
enum AboutPanel {
    static func credits() -> NSAttributedString {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                                   .paragraphStyle: center, .foregroundColor: NSColor.labelColor]
        let text = NSMutableAttributedString(
            string: "SSH, RDP, tunnels and AWS Session Manager in one place.\n\nThank you to FreeRDP, OpenSSL and SwiftTerm, which MeiConnect is built on, and to Amazon for its Session Manager plugin.\n\n",
            attributes: base)
        func link(_ title: String, _ url: URL?) {
            var attributes = base
            attributes[.link] = url
            text.append(NSAttributedString(string: title, attributes: attributes))
        }
        link("freerdp.com", URL(string: "https://www.freerdp.com"))
        text.append(NSAttributedString(string: "  ·  ", attributes: base))
        link("openssl.org", URL(string: "https://www.openssl.org"))
        text.append(NSAttributedString(string: "  ·  ", attributes: base))
        link("SwiftTerm", URL(string: "https://github.com/migueldeicaza/SwiftTerm"))
        if let licenses = Bundle.main.url(forResource: "licenses", withExtension: nil) {
            text.append(NSAttributedString(string: "\n", attributes: base))
            link("Licenses", licenses)
        }
        return text
    }

    static func show() {
        present()
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func present() {
        // An empty build version hides the "(…)" after the version. The icon is drawn in the
        // Icon & widget style of the Mac, as in the Dock.
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: Updater.currentVersion, .version: "",
                                                     .credits: credits(), .applicationIcon: AppIcon.image])
    }
}
