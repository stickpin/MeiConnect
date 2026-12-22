import AppKit

/// Questions asked before something that ends connections or deletes something. Each can be turned off in
/// Settings or with "Don't ask again" in the question itself.
enum Confirmation: String {
    case closeTab = "confirmCloseTab"
    case quit = "confirmQuit"
    case delete = "confirmDelete"

    var isEnabled: Bool { UserDefaults.standard.object(forKey: rawValue) as? Bool ?? true }

    func alert(title: String, message: String, action: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        return alert
    }

    /// True when the user agreed. "Don't ask again" only counts together with agreeing.
    func accepted(_ response: NSApplication.ModalResponse, in alert: NSAlert) -> Bool {
        guard response == .alertFirstButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { UserDefaults.standard.set(false, forKey: rawValue) }
        return true
    }
}

extension Confirmation {
    /// Asks before deleting, unless that is turned off. False when the user wants to keep it.
    static func agreeToDelete(_ name: String, message: String) -> Bool {
        guard delete.isEnabled else { return true }
        let alert = delete.alert(title: "Delete “\(name)”?", message: message, action: "Delete")
        alert.buttons[0].hasDestructiveAction = true
        return delete.accepted(alert.runModal(), in: alert)
    }
}

/// Asks before quitting.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Number of open connections, set by `AppModel`.
    static var openConnectionCount: () -> Int = { 0 }
    /// Asks about unsaved changes; false when the user wants to go back. Set by `AppModel`.
    static var settleChanges: () -> Bool = { true }
    /// Opens documents from Finder. Set by `AppModel`.
    static var openFiles: ([URL]) -> Void = { _ in }
    /// Set once the user agreed to an update; the questions below were asked by then.
    static var isUpdating = false

    /// Before an update replaces and reopens the app. False when the user wants to go back.
    static func agreeToUpdate() -> Bool {
        let count = openConnectionCount()
        if count > 0 {
            let alert = NSAlert()
            alert.messageText = "Install the update now?"
            alert.informativeText = count == 1 ? "MeiConnect opens again afterwards. The open connection will be closed."
                : "MeiConnect opens again afterwards. The \(count) open connections will be closed."
            alert.addButton(withTitle: "Install and Reopen")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        return settleChanges()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIcon.apply()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.openFiles(urls.filter(\.isFileURL))
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.isUpdating { return .terminateNow }
        guard confirmQuit() else { return .terminateCancel }
        return Self.settleChanges() ? .terminateNow : .terminateCancel
    }

    private func confirmQuit() -> Bool {
        // Never hold up a logout, restart or shutdown with this question.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason)
        guard Confirmation.quit.isEnabled, reason == nil else { return true }
        let count = Self.openConnectionCount()
        let message: String
        switch count {
        case 0: message = "No connections are open."
        case 1: message = "The open connection will be closed."
        default: message = "The \(count) open connections will be closed."
        }
        let alert = Confirmation.quit.alert(title: "Are you sure you want to quit MeiConnect?",
                                            message: message, action: "Quit")
        return Confirmation.quit.accepted(alert.runModal(), in: alert)
    }
}
