import AppKit
import Foundation
import MeiConnectCore

/// MeiConnect's own binary doubles as OpenSSH's `SSH_ASKPASS` helper.
///
/// OpenSSH runs it with the prompt as its argument and reads the answer from stdout.
/// Passwords and passphrases come from the Keychain or the open document; anything else (such as
/// "Are you sure you want to continue connecting (yes/no/[fingerprint])?") is shown
/// to the user in a dialog, never answered automatically.
enum Askpass {
    /// Returns an exit code when this process was started as an askpass helper, nil otherwise.
    static func runIfRequested() -> Int32? {
        let env = ProcessInfo.processInfo.environment
        guard env["SSH_ASKPASS"] != nil,
              env[askpassMarkerKey] != nil || env[askpassSecretRefKey] != nil || env[askpassPassphraseRefKey] != nil
        else { return nil }
        let prompt = CommandLine.arguments.dropFirst().joined(separator: " ")
        let lower = prompt.lowercased()

        if lower.contains("yes/no") || lower.contains("fingerprint") {
            return answer(confirm(prompt))
        }
        // Only OpenSSH itself asks "Enter passphrase for key …"; prompts the server sends
        // start with "(user@host)", so a server can never be handed the key passphrase.
        let ref = prompt.hasPrefix("Enter passphrase for") ? env[askpassPassphraseRefKey]
            : (lower.contains("password") ? env[askpassSecretRefKey] : nil)
        if let ref, !ref.isEmpty, let secret = SecretServer.read(ref) {
            return answer(secret)
        }
        // No stored secret (or an unexpected prompt such as a one-time code): ask the user.
        return answer(ask(prompt, secure: !lower.contains("code") && !lower.contains("token")))
    }

    private static func answer(_ text: String?) -> Int32 {
        guard let text else { return 1 }
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
        return 0
    }

    private static func prepareApp() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)
    }

    /// Shows a host-key question with Connect / Cancel. Returns "yes", or nil to refuse.
    private static func confirm(_ prompt: String) -> String? {
        prepareApp()
        let alert = NSAlert()
        alert.messageText = "Trust this server?"
        alert.informativeText = prompt
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Trust and Connect")
        alert.addButton(withTitle: "Cancel")
        alert.window.level = .floating
        return alert.runModal() == .alertFirstButtonReturn ? "yes" : nil
    }

    /// Asks for a password, passphrase or code. Returns nil when cancelled.
    private static func ask(_ prompt: String, secure: Bool) -> String? {
        prepareApp()
        let alert = NSAlert()
        alert.messageText = "MeiConnect"
        alert.informativeText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field: NSTextField = secure ? NSSecureTextField() : NSTextField()
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.level = .floating
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
