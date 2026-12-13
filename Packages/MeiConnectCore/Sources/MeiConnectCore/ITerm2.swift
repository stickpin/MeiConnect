import Foundation

/// Builds what MeiConnect hands to iTerm2 to open a session in a new tab.
public enum ITerm2 {
    public static let bundleIdentifier = "com.googlecode.iterm2"

    /// A small shell script that deletes itself and then runs the command.
    /// It holds no secrets: passwords are fetched by the askpass helper from the Keychain.
    /// With `pidFile`, it first writes its process id there; `exec` keeps that id for the command.
    public static func launcherScript(for command: TerminalCommand, title: String, pidFile: String? = nil) -> String {
        """
        #!/bin/sh
        # MeiConnect session launcher: \(title.replacingOccurrences(of: "\n", with: " "))
        rm -f -- "$0"
        printf '\\033]0;%s\\007' \(ShellQuote.quote(title))
        \(pidFile.map { "echo $$ > \(ShellQuote.quote($0))" } ?? ":")
        exec \(command.shellLine)

        """
    }

    /// AppleScript that opens a new iTerm2 tab (or window) running `scriptPath`.
    public static func appleScript(runningScriptAt scriptPath: String, title: String, newWindow: Bool = false) -> String {
        let command = escape(ShellQuote.quote(scriptPath))
        let name = escape(title)
        let create: String
        if newWindow {
            create = "set newWindow to (create window with default profile command \"\(command)\")"
        } else {
            create = """
            if (count of windows) = 0 then
                    set newWindow to (create window with default profile command "\(command)")
                else
                    tell current window to create tab with default profile command "\(command)"
                end if
            """
        }
        return """
        tell application id "\(bundleIdentifier)"
            activate
            \(create)
            tell current session of current window to set name to "\(name)"
        end tell
        """
    }

    /// Escapes a string for use inside an AppleScript string literal.
    public static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
