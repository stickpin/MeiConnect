import MeiConnectCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sshPath") private var sshPath = ""
    @AppStorage("awsPath") private var awsPath = ""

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
            Section("Tools") {
                TextField("ssh", text: $sshPath, prompt: Text("/usr/bin/ssh"))
                TextField("aws", text: $awsPath, prompt: Text("aws (found in PATH)"))
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 380)
    }
}
