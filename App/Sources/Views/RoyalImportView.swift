import MeiConnectCore
import SwiftUI

/// Shows what was read from a Royal TSX document, and where it should go.
struct RoyalImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let royal: RoyalImport
    /// Empty for a new document.
    @State private var target = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Found in “\(royal.name)”") {
                    ForEach(counts, id: \.name) { LabeledContent($0.name, value: "\($0.count)") }
                }
                Section("Import into") {
                    Picker("Document", selection: $target) {
                        Text("A new document").tag("")
                        ForEach(model.documents) { Text($0.document.name).tag($0.id) }
                    }
                    if !target.isEmpty {
                        Text("Everything goes into a new folder, “Royal TSX import”.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if royal.needPassword > 0 {
                    Section("Passwords") {
                        Text("Royal TSX encrypts passwords, so they can’t be imported. \(royal.needPassword) logins need theirs: type it in the connection, under Edit…, or under Credentials… It is then kept in your Keychain. Until then you are asked when you connect.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !royal.skipped.isEmpty || royal.trashCount > 0 {
                    Section("Not imported") {
                        ForEach(royal.skipped, id: \.self) { LabeledContent($0.name, value: $0.reason) }
                        if royal.trashCount > 0 { LabeledContent("Items in Royal TSX’s trash", value: "\(royal.trashCount)") }
                    }
                }
                if !royal.remarks.isEmpty {
                    Section("Please check") {
                        ForEach(royal.remarks, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    let target = target
                    dismiss()
                    // The panel for a new document must not open on top of this sheet.
                    DispatchQueue.main.async { model.add(royal, to: target.isEmpty ? nil : target) }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 560, height: 600)
    }

    private var counts: [(name: String, count: Int)] {
        [("Folders", royal.count(.folder)), ("SSH connections", royal.count(.ssh)), ("Remote Desktop connections", royal.count(.rdp)),
         ("SFTP connections", royal.count(.sftp)), ("Credentials", royal.credentials.count)].filter { $0.1 > 0 }
    }
}
