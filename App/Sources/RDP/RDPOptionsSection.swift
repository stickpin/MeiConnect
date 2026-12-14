import AppKit
import MeiConnectCore
import SwiftUI

/// What an RDP connection shares with the server, like RoyalTSX's Redirection page.
struct RDPOptionsSection: View {
    @Binding var options: RDPOptions?
    @AppStorage(RDPSession.clipboardKey) private var defaultClipboard = true

    private var folders: [String] { options?.folders ?? [] }

    var body: some View {
        Section {
            Toggle("Clipboard (copy and paste text both ways)", isOn: Binding(
                get: { options?.clipboard ?? defaultClipboard },
                set: { value in change { $0.clipboard = value } }))
            LabeledContent("Folders") {
                Button { addFolders() } label: { Image(systemName: "plus") }
                    .help("Choose folders to share")
            }
            ForEach(folders, id: \.self) { path in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Text(driveName(path)).foregroundStyle(.secondary)
                    Button { change { $0.folders?.removeAll { $0 == path } } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop sharing this folder")
                }
            }
        } header: {
            Text("Share with the server")
        } footer: {
            Text("Folders appear as drives in File Explorer under This PC. The server can read, change and delete everything in them while connected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func driveName(_ path: String) -> String {
        let full = (path as NSString).expandingTildeInPath
        return SharedFolder.list(folders).first { $0.path == full }?.name ?? ""
    }

    private func change(_ edit: (inout RDPOptions) -> Void) {
        var new = options ?? RDPOptions()
        edit(&new)
        if new.folders?.isEmpty == true { new.folders = nil }
        options = new.isEmpty ? nil : new
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Share"
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.map(\.path).filter { !folders.contains($0) }
        if !new.isEmpty { change { $0.folders = folders + new } }
    }
}
