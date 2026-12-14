import AppKit
import MeiConnectCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let meiconnectDocument = UTType(exportedAs: "app.meiconnect.document", conformingTo: .json)
}

struct MeiConnectApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("MeiConnect", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                .onAppear { model.appearance.apply() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New SSH Connection") { model.beginNewItem(.ssh) }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Folder") { model.beginNewItem(.folder) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("New Document…") { FilePanels.newDocument(model) }
                Button("Open Document…") { FilePanels.openDocument(model) }
                    .keyboardShortcut("o", modifiers: .command)
            }
            CommandMenu("Connection") {
                Button("Connect") { model.connect(model.selection) }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Edit…") { if let ref = model.selection { model.beginEdit(ref) } }
                    .keyboardShortcut("i", modifiers: .command)
                Divider()
                Button("Send Ctrl+Alt+Delete") {
                    model.sessions.rdpSession(for: model.sessions.activeTabID)?.view.client?.sendCtrlAltDelete()
                }
                .disabled(model.sessions.rdpSession(for: model.sessions.activeTabID)?.isConnected != true)
                Button("Close Tab") {
                    model.closeTab(model.sessions.activeTabID)
                }
                // ⌘W itself is handled in AppModel, ahead of File > Close.
                .keyboardShortcut("w", modifiers: .command)
            }
            // Replaces the system item so the choice is saved between launches.
            CommandGroup(replacing: .toolbar) {
                Button(model.showToolbar ? "Hide Toolbar" : "Show Toolbar") { model.showToolbar.toggle() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
            }
            CommandGroup(after: .sidebar) {
                Picker("Navigation Panel", selection: Bindable(model).navigationMode) {
                    ForEach(NavigationMode.allCases) { Text($0.label).tag($0) }
                }
                Button("Toggle Navigation Panel") { model.toggleNavigationPanel() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                Button("Toggle Properties") { model.showInspector.toggle() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
            }
        }

        SwiftUI.Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum FilePanels {
    static func openDocument(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.meiconnectDocument, .json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(model.open(url:))
    }

    static func newDocument(_ model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.meiconnectDocument]
        panel.nameFieldStringValue = "Connections.\(MeiDocument.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.newDocument(at: url)
    }
}
