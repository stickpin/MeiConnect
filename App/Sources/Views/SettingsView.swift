import MeiConnectCore
import SwiftUI

/// The pages of the Settings window.
enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, files, terminal, browser, remoteDesktop, tools

    static let groups: [(title: String, pages: [SettingsPage])] = [
        ("MeiConnect", [.general, .appearance, .files]),
        ("Connections", [.terminal, .browser, .remoteDesktop, .tools])
    ]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .files: return "Connection Files"
        case .terminal: return "Terminal"
        case .browser: return "Files"
        case .remoteDesktop: return "Remote Desktop"
        case .tools: return "SSH"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .files: return "doc.text"
        case .terminal: return "terminal"
        case .browser: return "folder"
        case .remoteDesktop: return "display"
        case .tools: return "wrench.and.screwdriver"
        }
    }

    var summary: String {
        switch self {
        case .general: return "Updates, and what MeiConnect asks before it closes or deletes something."
        case .appearance: return "Colors, and how the navigation panel behaves."
        case .files: return "Where your connections are stored, and how they are saved and protected."
        case .terminal: return "The font of SSH sessions."
        case .browser: return "How the files tab of SFTP connections lists folders."
        case .remoteDesktop: return "Defaults for RDP connections."
        case .tools: return "The program MeiConnect uses for SSH."
        }
    }

    /// Other words to find a page with.
    private var keywords: String {
        switch self {
        case .general: return "confirm ask quit close tab warning update version automatic"
        case .appearance: return "theme dark light navigation panel auto-hide delay seconds"
        case .files: return "document save auto-save location folder password encryption touch id finder"
        case .terminal: return "font size monaco text ssh"
        case .browser: return "sftp files folders top sort order name date finder"
        case .remoteDesktop: return "rdp clipboard copy paste retina sharp windows"
        case .tools: return "path ssh program tool"
        }
    }

    func matches(_ search: String) -> Bool {
        let words = search.split(separator: " ")
        return words.allSatisfy { "\(title) \(keywords)".localizedCaseInsensitiveContains($0) }
    }
}

struct SettingsView: View {
    @AppStorage("settingsPage") private var page = SettingsPage.general
    @State private var search = ""

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 210)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                Form { content }.formStyle(.grouped)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .resizableWindow("settings", min: CGSize(width: 760, height: 500), first: CGSize(width: 860, height: 600))
    }

    private var selection: Binding<SettingsPage?> {
        Binding(get: { page }, set: { if let new = $0 { page = new } })
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            SearchField(text: $search).padding(10)
            List(selection: selection) {
                ForEach(SettingsPage.groups, id: \.title) { group in
                    let pages = group.pages.filter { search.isEmpty || $0.matches(search) }
                    if !pages.isEmpty {
                        Section(group.title) {
                            ForEach(pages, id: \.self) { item in
                                let selected = item == page
                                Label { Text(item.title) } icon: {
                                    Image(systemName: item.icon).foregroundStyle(selected ? Color.white : Color.accentColor)
                                }
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .tag(item)
                                .listRowBackground(SelectionBackground(isSelected: selected))
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
        .onChange(of: search) { _, text in
            let found = SettingsPage.allCases.filter { $0.matches(text) }
            if !text.isEmpty, !found.contains(page), let first = found.first { page = first }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: page.icon)
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title).font(.title2.weight(.semibold))
                Text(page.summary).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .files: FileSettings()
        case .terminal: TerminalSettings()
        case .browser: BrowserSettings()
        case .remoteDesktop: RemoteDesktopSettings()
        case .tools: ToolSettings()
        }
    }
}

struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $text).textFieldStyle(.plain)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.12)))
    }
}

// MARK: - Pages

private struct GeneralSettings: View {
    @AppStorage(Confirmation.closeTab.rawValue) private var confirmCloseTab = true
    @AppStorage(Confirmation.quit.rawValue) private var confirmQuit = true
    @AppStorage(Confirmation.delete.rawValue) private var confirmDelete = true
    @AppStorage(Updater.automaticKey) private var checkAutomatically = true

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates once a day", isOn: $checkAutomatically)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version \(Updater.currentVersion)")
                    Text(Updater.shared.lastCheck.map { "Last checked: \($0.formatted(date: .long, time: .shortened))" } ?? "Not checked yet")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check Now") { Updater.shared.check() }
            }
        }
        Section("Ask before") {
            Toggle("Closing a tab with an open connection", isOn: $confirmCloseTab)
            Toggle("Quitting MeiConnect", isOn: $confirmQuit)
            Toggle("Deleting a connection, folder or credential", isOn: $confirmDelete)
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PanelDelay.key) private var panelDelay = PanelDelay.short
    @AppStorage(AppIconChoice.key) private var appIcon = AppIconChoice.automatic

    var body: some View {
        @Bindable var model = model
        Section("Colors") {
            Picker("Theme", selection: $model.appearance) {
                ForEach(AppearanceSetting.allCases) { Text($0.label).tag($0) }
            }
        }
        Section {
            Picker("App icon", selection: $appIcon) {
                ForEach(AppIconChoice.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: appIcon) { AppIcon.apply() }
            Text("Automatic follows the light or dark appearance of your Mac. The Dock shows the chosen icon also while MeiConnect is closed; Finder shows the icon macOS chooses.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Navigation panel") {
            Picker("Panel", selection: $model.navigationMode) {
                ForEach(NavigationMode.allCases) { Text($0.label).tag($0) }
            }
            Picker("Opens after", selection: $panelDelay) {
                ForEach(PanelDelay.allCases) { Text($0.label).tag($0) }
            }
            .disabled(model.navigationMode != .autoHide)
            Text("With Auto-hide, the panel slides in when the pointer rests on the left edge of the window.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct FileSettings: View {
    @Environment(AppModel.self) private var model
    @State private var protecting: OpenDocument?

    var body: some View {
        @Bindable var model = model
        Section("Saving") {
            Toggle("Save changes automatically", isOn: $model.autoSave)
            if !model.autoSave {
                Text("Save with ⌘S. MeiConnect asks about unsaved changes when you close a file or quit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            ForEach(model.documents) { open in
                VStack(alignment: .leading, spacing: 8) {
                    file(open.document.name, open.url, icon: "doc.text", status: status(of: open))
                    HStack {
                        Button("Save As…") { FilePanels.saveAs(open, model) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([open.url]) }
                        Button(open.key == nil ? "Set Password…" : "Password…") { protecting = open }
                    }
                }
                .padding(.vertical, 4)
            }
            ForEach(model.closedDocuments) { closed in
                file(closed.name, closed.url, icon: closed.isLocked ? "lock" : "exclamationmark.triangle",
                     status: closed.isLocked ? "Locked" : "Could not be opened")
                    .padding(.vertical, 4)
            }
        } header: {
            HStack {
                Text("Files")
                Spacer()
                Button("Open…") { FilePanels.openDocument(model) }
                Button("New…") { FilePanels.newDocument(model) }
            }
        } footer: {
            Text("Save As moves on to the new file; the old one stays where it is.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .sheet(item: $protecting) { ProtectionView(documentID: $0.id) }
    }

    private func status(of open: OpenDocument) -> String {
        var parts = ["Not encrypted"]
        if let key = open.key { parts = ["Encrypted"] + (TouchID.hasKey(for: key.derivation) ? ["Touch ID"] : []) }
        if open.isEdited { parts.append("Unsaved changes") }
        return parts.joined(separator: " · ")
    }

    private func file(_ name: String, _ url: URL, icon: String, status: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text((url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(status).foregroundStyle(.secondary)
        }
    }
}

private struct TerminalSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SessionTerminalView.optionKeyDefault) private var optionAsMeta = SessionTerminalView.OptionAsMeta.off.rawValue

    var body: some View {
        @Bindable var sessions = model.sessions
        Section {
            Picker("Use Option as Meta key", selection: $optionAsMeta) {
                ForEach(SessionTerminalView.OptionAsMeta.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
            }
        } header: {
            Text("Keyboard")
        } footer: {
            Text("Off: Option types characters such as @, € or [ as on your keyboard; ⌥← and ⌥→ still move by word. Meta sends Esc with the key instead, for Emacs and the like.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Font") {
            Picker("Font", selection: $sessions.terminalFont.family) {
                ForEach(families, id: \.self) { Text($0).tag($0) }
            }
            Stepper(value: $sessions.terminalFont.size, in: TerminalFont.sizes, step: 1) {
                LabeledContent("Size", value: "\(Int(sessions.terminalFont.size)) pt")
            }
            Button("Use Default") { sessions.terminalFont = .standard }
                .disabled(sessions.terminalFont == .standard)
        }
        Section {
            Text(verbatim: "root@server:~# ls -la /var/log\ndrwxr-xr-x  8 root root  4096 Dec 14 10:12 .\n-rw-r-----  1 root adm  52731 Dec 14 10:11 syslog")
                .font(Font(sessions.terminalFont.nsFont))
                .foregroundStyle(Color(white: 0.88))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 6))
        } header: {
            Text("Preview")
        } footer: {
            Text("Open sessions change too.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Keeps a saved font selectable even if it was uninstalled since.
    private var families: [String] {
        let current = model.sessions.terminalFont.family
        return TerminalFont.families.contains(current) ? TerminalFont.families : TerminalFont.families + [current]
    }
}

private struct RemoteDesktopSettings: View {
    @AppStorage(RDPSession.retinaKey) private var retina = false
    @AppStorage(RDPSession.clipboardKey) private var clipboard = true

    var body: some View {
        Section {
            Toggle("Share copied text with the server", isOn: $clipboard)
            Text("A connection can have its own choice: edit it and look under “Share with the server”, where you also choose shared folders.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Clipboard")
        }
        Section {
            Toggle("Sharp picture on Retina displays", isOn: $retina)
        } header: {
            Text("Picture")
        } footer: {
            Text("These settings apply to connections opened from now on.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct BrowserSettings: View {
    @AppStorage(FileTableController.foldersOnTopKey) private var foldersOnTop = true

    var body: some View {
        Section {
            Toggle("Keep folders on top when sorting by name", isOn: $foldersOnTop)
        } header: {
            Text("Sorting")
        } footer: {
            Text("Sorted by date, size or permissions, folders and files are mixed. The order you choose by clicking a column stays for every connection until you change it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ToolSettings: View {
    @AppStorage("sshPath") private var sshPath = ""

    var body: some View {
        Section {
            tool("ssh", $sshPath, standard: "/usr/bin/ssh")
        } header: {
            Text("Program")
        } footer: {
            Text("Leave the field empty to use the ssh of macOS. AWS SSM needs no other program.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func tool(_ name: String, _ path: Binding<String>, standard: String) -> some View {
        HStack {
            TextField(name, text: path, prompt: Text(standard))
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.showsHiddenFiles = true
                panel.resolvesAliases = false
                if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
            }
        }
    }
}
