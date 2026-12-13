import MeiConnectCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sshPath") private var sshPath = ""
    @AppStorage("awsPath") private var awsPath = ""
    @AppStorage(Confirmation.closeTab.rawValue) private var confirmCloseTab = true
    @AppStorage(Confirmation.quit.rawValue) private var confirmQuit = true

    var body: some View {
        @Bindable var model = model
        @Bindable var sessions = model.sessions
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $model.appearance) {
                    ForEach(AppearanceSetting.allCases) { Text($0.label).tag($0) }
                }
                Picker("Navigation panel", selection: $model.navigationMode) {
                    ForEach(NavigationMode.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Confirmations") {
                Toggle("Ask before closing a tab with an open connection", isOn: $confirmCloseTab)
                Toggle("Ask before quitting MeiConnect", isOn: $confirmQuit)
            }
            Section("Terminal") {
                Picker("Open SSH sessions in", selection: $sessions.defaultTerminal) {
                    Text("iTerm2").tag(TerminalApp.iterm2)
                    Text("Built-in terminal").tag(TerminalApp.builtin)
                }
                if !SessionStore.isITerm2Installed {
                    Text("iTerm2 is not installed; sessions will use the built-in terminal.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Built-in terminal font") {
                Picker("Font", selection: $sessions.terminalFont.family) {
                    ForEach(fontFamilies, id: \.self) { Text($0).tag($0) }
                }
                Stepper(value: $sessions.terminalFont.size, in: TerminalFont.sizes, step: 1) {
                    LabeledContent("Size", value: "\(Int(sessions.terminalFont.size)) pt")
                }
                HStack {
                    Text(verbatim: "root@server:~# ls -la 0123")
                        .font(Font(sessions.terminalFont.nsFont))
                        .lineLimit(1)
                    Spacer()
                    Button("Use Default") { sessions.terminalFont = .standard }
                        .disabled(sessions.terminalFont == .standard)
                }
                Text("Applies to open sessions too." + (SessionStore.isITerm2Installed
                     ? " iTerm2 sessions use the font of your iTerm2 profile." : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Tools") {
                TextField("ssh", text: $sshPath, prompt: Text("/usr/bin/ssh"))
                TextField("aws", text: $awsPath, prompt: Text("aws (found in PATH)"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 660)
    }

    /// Keeps a saved font selectable even if it was uninstalled since.
    private var fontFamilies: [String] {
        let current = model.sessions.terminalFont.family
        return TerminalFont.families.contains(current) ? TerminalFont.families : TerminalFont.families + [current]
    }
}
