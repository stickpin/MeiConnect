import AppKit
import MeiConnectCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let meiconnectDocument = UTType(exportedAs: "app.meiconnect.document", conformingTo: .json)
    /// An item dragged within the connection list.
    static let meiconnectItem = UTType(exportedAs: "app.meiconnect.item", conformingTo: .data)
}

struct MeiConnectApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("MeiConnect", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
                // A file opened from Finder goes to this window instead of a new one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onAppear { model.appearance.apply() }
                .task { await Updater.shared.checkInBackground() }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MeiConnect") { AboutPanel.show() }
                Button("Check for Updates…") { Updater.shared.check() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Document…") { FilePanels.newDocument(model) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Open Document…") { FilePanels.openDocument(model) }
                    .keyboardShortcut("o", modifiers: .command)
                Menu("Open Recent Document") {
                    ForEach(model.recentDocuments, id: \.self) { path in
                        Button((path as NSString).abbreviatingWithTildeInPath) { model.open(url: URL(fileURLWithPath: path)) }
                    }
                    Divider()
                    Button("Clear Menu") { model.recentDocuments = [] }
                }
                .disabled(model.recentDocuments.isEmpty)
                Button("Import from Royal TSX…") { FilePanels.importRoyal(model) }
                    .disabled(model.editor != nil)
                Divider()
                Button("New SSH Connection") { model.beginNewItem(.ssh) }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Folder") { model.beginNewItem(.folder) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                let open = model.currentDocument
                let isBusy = open == nil || model.editor != nil
                Button("Close Document") { open.map { model.close(documentID: $0.id) } }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(isBusy)
                // ⌘W itself is handled in AppModel, ahead of this menu.
                Button("Close Tab") { model.closeTab(model.sessions.activeTabID) }
                    .keyboardShortcut("w", modifiers: .command)
                Divider()
                Button("Save") { open.map { _ = model.save($0.id) } }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(isBusy || open?.isEdited != true)
                Button("Save As…") { open.map { FilePanels.saveAs($0, model) } }
                    .keyboardShortcut("s", modifiers: [.command, .option, .shift])
                    .disabled(isBusy)
                Toggle("Auto-save", isOn: Bindable(model).autoSave)
                Divider()
                Button("Password Protection…") { open.map { model.editor = .protection($0.id) } }
                    .disabled(isBusy)
                Button("Lock Document") { open.map { model.lock(documentID: $0.id) } }
                    .disabled(isBusy || open?.key == nil)
            }
            CommandMenu("Connection") {
                Button("Connect") { model.connect(model.selection) }
                    .keyboardShortcut(.return, modifiers: .command)
                // In an SSH tab: that server's files; otherwise the selected connection's.
                Button("Connect using SFTP") {
                    if let tab = model.filesTerminalTab {
                        model.connectUsingSFTP(itemID: tab.itemID)
                    } else {
                        model.connectUsingSFTP(model.selection)
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.filesTerminalTab == nil && !model.selectionOffersFiles)
                Button("Edit…") { if let ref = model.selection { model.beginEdit(ref) } }
                    .keyboardShortcut("i", modifiers: .command)
                Divider()
                Button("Send Ctrl+Alt+Delete") {
                    model.sessions.rdpSession(for: model.sessions.activeTabID)?.view.client?.sendCtrlAltDelete()
                }
                .disabled(model.sessions.rdpSession(for: model.sessions.activeTabID)?.isConnected != true)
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

    /// Asks where to keep the document from now on.
    static func saveAs(_ open: OpenDocument, _ model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.meiconnectDocument]
        panel.directoryURL = open.url.deletingLastPathComponent()
        panel.nameFieldStringValue = open.url.lastPathComponent
        panel.message = "MeiConnect will use the new file from now on. The old one stays where it is."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.save(open.id, as: url)
    }

    static func importRoyal(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["rtsz", "rtsx"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a Royal TSX document. MeiConnect only reads it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let royal = try RoyalImport(Data(contentsOf: url)) { FileManager.default.fileExists(atPath: $0) }
            model.editor = .royalImport(royal)
        } catch {
            model.alertMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    static func newDocument(_ model: AppModel, content: MeiDocument? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.meiconnectDocument]
        panel.nameFieldStringValue = "\(content == nil ? "Connections" : "Royal TSX import").\(MeiDocument.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.newDocument(at: url, content: content)
    }
}
