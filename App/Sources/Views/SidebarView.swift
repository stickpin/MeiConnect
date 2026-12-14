import AppKit
import MeiConnectCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            TextField("Search", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            List(selection: $model.selectionTag) {
                ForEach(model.documents) { open in
                    Section {
                        if filter.isEmpty {
                            TreeRows(items: open.document.items) { item in
                                row(item, documentID: open.id)
                            }
                        } else {
                            ForEach(open.document.allConnections.filter(matches)) { item in
                                row(item, documentID: open.id)
                            }
                        }
                    } header: {
                        documentHeader(open)
                    }
                }
                ForEach(model.closedDocuments) { closedDocument($0) }
            }
            .listStyle(.sidebar)
            .overlay {
                if model.documents.isEmpty, model.closedDocuments.isEmpty {
                    VStack(spacing: 10) {
                        Text("No document is open").foregroundStyle(.secondary)
                        Button("Open Document…") { FilePanels.openDocument(model) }
                        Button("New Document…") { FilePanels.newDocument(model) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { tags in
                itemMenu(for: tags.first.flatMap(NodeRef.init(tag:)))
            } primaryAction: { tags in
                model.connect(tags.first.flatMap(NodeRef.init(tag:)))
            }

            Divider()
            bottomBar
        }
    }

    private func matches(_ item: Item) -> Bool {
        item.name.localizedCaseInsensitiveContains(filter)
            || (item.host ?? "").localizedCaseInsensitiveContains(filter)
    }

    private func row(_ item: Item, documentID: String) -> AnyView {
        let ref = NodeRef(documentID: documentID, itemID: item.id)
        let settings = model.document(id: documentID)?.document.effectiveSettings(for: item.id)
        let selected = model.selectionTag == ref.tag
        let connected = model.sessions.connectedItemIDs.contains(item.id)
        return AnyView(ItemRow(item: item, viaSSM: item.type.isConnection && settings?.transport?.kind == .ssm,
                               isSelected: selected, isConnected: connected,
                               onDisconnect: { model.sessions.disconnect(itemID: item.id) })
            .tag(ref.tag)
            .listRowBackground(SelectionBackground(isSelected: selected))
            .draggable(ref.tag)
            .dropDestination(for: String.self) { tags, _ in
                tags.forEach { model.move($0, onto: ref) }
                return true
            })
    }

    private func documentHeader(_ open: OpenDocument) -> some View {
        HStack {
            Image(systemName: open.key == nil ? "doc.text" : "lock.open")
            Text(open.document.name)
            if open.isEdited {
                Text("Edited").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .contextMenu {
            Button("Edit Document…") { model.editor = .document(open.id) }
            Button("Credentials…") { model.editor = .credentials(open.id) }
            Menu("New") { NewItemMenu(ref: NodeRef(documentID: open.id, itemID: nil)) }
            Divider()
            Button("Save") { model.save(open.id) }.disabled(!open.isEdited)
            Button("Save As…") { FilePanels.saveAs(open, model) }
            Button("Password Protection…") { model.editor = .protection(open.id) }
            if open.key != nil { Button("Lock") { model.lock(documentID: open.id) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([open.url]) }
            Button("Close Document") { model.close(documentID: open.id) }
        }
        .dropDestination(for: String.self) { tags, _ in
            tags.forEach { model.move($0, onto: NodeRef(documentID: open.id, itemID: nil)) }
            return true
        }
    }

    /// A locked file, or one that could not be read.
    private func closedDocument(_ closed: ClosedDocument) -> some View {
        Section {
            if case .unreadable(let reason) = closed.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                Button("Try Again") { model.open(url: closed.url) }
            } else {
                Button("Unlock…") { model.editor = .unlock(closed) }
            }
        } header: {
            HStack {
                Image(systemName: closed.isLocked ? "lock" : "exclamationmark.triangle")
                Text(closed.name)
            }
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([closed.url]) }
                Button("Remove from List") { model.removeFromList(closed) }
            }
        }
    }

    @ViewBuilder
    private func itemMenu(for ref: NodeRef?) -> some View {
        if let ref {
            Button("Connect") { model.connect(ref) }
            if let itemID = ref.itemID, model.sessions.connectedItemIDs.contains(itemID) {
                Button("Disconnect") { model.sessions.disconnect(itemID: itemID) }
            }
            Button("Edit…") { model.beginEdit(ref) }
            Button("Duplicate") { model.duplicate(ref) }
            Menu("New") { NewItemMenu(ref: ref) }
            Divider()
            Button("Delete", role: .destructive) { model.delete(ref) }
        } else {
            NewItemMenu(ref: nil)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            Menu {
                NewItemMenu(ref: nil)
                Divider()
                Button("New Document…") { FilePanels.newDocument(model) }
                Button("Open Document…") { FilePanels.openDocument(model) }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Add")

            Menu {
                if let docID = model.selection?.documentID ?? model.documents.first?.id {
                    Button("Credentials…") { model.editor = .credentials(docID) }
                    Button("Edit Document…") { model.editor = .document(docID) }
                    Button("Password Protection…") { model.editor = .protection(docID) }
                }
                SettingsLink { Text("Settings…") }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            Button { model.connect(model.selection) } label: { Image(systemName: "play") }
                .buttonStyle(.borderless)
                .disabled(model.selectedItem == nil)
                .help("Connect")
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
    }
}

/// The folder tree. Which folders are open lives in `AppModel`, so it survives the
/// panel being hidden and shown again.
struct TreeRows: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    let row: (Item) -> AnyView

    var body: some View {
        ForEach(items) { item in
            if item.type == .folder {
                DisclosureGroup(isExpanded: Binding(
                    get: { model.isExpanded(item.id) },
                    set: { model.setExpanded(item.id, $0) }
                )) {
                    TreeRows(items: item.children ?? [], row: row)
                } label: {
                    row(item)
                }
            } else {
                row(item)
            }
        }
    }
}

/// The selected row is always solid blue, also while a terminal has the keyboard.
struct SelectionBackground: View {
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(isSelected ? Color.accentColor : Color.clear)
            .padding(.horizontal, 10)
    }
}

struct ItemRow: View {
    let item: Item
    let viaSSM: Bool
    var isSelected = false
    var isConnected = false
    var onDisconnect: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if item.type == .folder {
                Image(systemName: isSelected ? "folder.fill" : "folder")
                    .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            } else {
                // Selected: white badge with coloured text; connected: solid coloured badge.
                TypeBadge(text: item.type.badge, color: item.type.color,
                          style: isSelected ? .inverted : (isConnected ? .filled : .tinted))
            }
            Text(item.name)
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
            Spacer(minLength: 4)
            if viaSSM {
                TypeBadge(text: "SSM", color: .purple, style: isSelected ? .inverted : .tinted)
            }
            // Every connection keeps a fixed slot for ⏏, so the SSM labels line up
            // whether or not the item is connected.
            if item.type != .folder {
                ZStack {
                    if isConnected, let onDisconnect {
                        Button(action: onDisconnect) {
                            Image(systemName: "eject.fill").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isSelected ? Color.white : Color.secondary)
                        .help("Disconnect")
                    }
                }
                .frame(width: 14)
            }
        }
    }
}

struct TypeBadge: View {
    enum Style { case tinted, filled, inverted }

    let text: String
    let color: Color
    var style: Style = .tinted

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(minWidth: 28)
            .background(background, in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(foreground)
    }

    private var background: Color {
        switch style {
        case .tinted: return color.opacity(0.22)
        case .filled: return color
        case .inverted: return .white
        }
    }

    private var foreground: Color {
        switch style {
        case .tinted, .inverted: return color
        case .filled: return .white
        }
    }
}

extension ItemType {
    var color: Color {
        switch self {
        case .folder: return .accentColor
        case .ssh: return .green
        case .rdp: return .blue
        case .sftp: return .orange
        case .tunnel: return .pink
        }
    }
}
