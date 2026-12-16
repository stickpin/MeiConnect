import AppKit
import MeiConnectCore
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

            ConnectionList(rows: rows, selectedTag: model.selectionTag, allowsDragging: filter.isEmpty,
                           cell: { AnyView(cell($0, isSelected: $1)) }, menu: menu,
                           scrollOffset: model.listScrollOffset, onScroll: { model.listScrollOffset = $0 }) { tag in
                model.selectionTag = tag
            } onExpand: { id, isExpanded in
                model.setExpanded(id, isExpanded)
            } onOpen: { ref in
                model.connect(ref)
            } onDisconnect: { id in
                model.sessions.disconnect(itemID: id)
            } canDrop: { ref, spot in
                model.canMove(ref, to: spot.place, in: spot.documentID)
            } onDrop: { ref, spot in
                model.move(ref, to: spot.place, in: spot.documentID)
            }
            .overlay {
                if model.documents.isEmpty, model.closedDocuments.isEmpty {
                    VStack(spacing: 10) {
                        Text("No document is open").foregroundStyle(.secondary)
                        Button("Open Document…") { FilePanels.openDocument(model) }
                        Button("New Document…") { FilePanels.newDocument(model) }
                    }
                }
            }

            Divider()
            bottomBar
        }
    }

    private func matches(_ item: Item) -> Bool {
        item.name.localizedCaseInsensitiveContains(filter)
            || (item.host ?? "").localizedCaseInsensitiveContains(filter)
    }

    // MARK: - Rows

    /// The open documents, each followed by its items, and then the files that are locked or unreadable.
    private var rows: [ListRow] {
        let connected = model.sessions.connectedItemIDs
        var rows: [ListRow] = []
        for open in model.documents {
            func row(_ item: Item, _ inherited: MeiConnectCore.Settings) -> ListRow {
                let ref = NodeRef(documentID: open.id, itemID: item.id)
                let settings = item.settings.merged(over: inherited)
                let viaSSM = item.type.isConnection && settings.transport?.kind == .ssm
                return ListRow(key: ref.tag, ref: ref, content: .item(item, viaSSM: viaSSM, isConnected: connected.contains(item.id)),
                               isExpanded: model.isExpanded(item.id), children: (item.children ?? []).map { row($0, settings) })
            }
            let ref = NodeRef(documentID: open.id, itemID: nil)
            rows.append(ListRow(key: ref.tag, ref: ref,
                                content: .document(name: open.document.name, isLocked: open.key != nil, isEdited: open.isEdited)))
            if filter.isEmpty {
                rows += open.document.items.map { row($0, open.document.settings) }
            } else {
                rows += open.document.allConnections.filter(matches).map { item in
                    row(item, open.document.inheritedSettings(for: item.id))
                }
            }
        }
        for closed in model.closedDocuments {
            rows.append(ListRow(key: "closed:\(closed.id)", content: .closed(closed)))
            rows.append(ListRow(key: "detail:\(closed.id)", content: .closedDetail(closed)))
        }
        return rows
    }

    @ViewBuilder
    private func cell(_ row: ListRow, isSelected: Bool) -> some View {
        switch row.content {
        case .document(let name, let isLocked, let isEdited):
            HStack {
                Image(systemName: isLocked ? "lock.open" : "doc.text")
                Text(name).lineLimit(1)
                if isEdited { Text("Edited").font(.caption).foregroundStyle(.tertiary) }
            }
            .modifier(HeaderStyle())
        case .item(let item, let viaSSM, let isConnected):
            ItemRow(item: item, viaSSM: viaSSM, isSelected: isSelected, isConnected: isConnected)
                .frame(maxHeight: .infinity)
        case .closed(let closed):
            HStack {
                Image(systemName: closed.isLocked ? "lock" : "exclamationmark.triangle")
                Text(closed.name).lineLimit(1)
            }
            .modifier(HeaderStyle())
        case .closedDetail(let closed):
            VStack(alignment: .leading, spacing: 6) {
                if case .unreadable(let reason) = closed.reason {
                    Text(reason).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                    Button("Try Again") { model.open(url: closed.url) }
                } else {
                    Button("Unlock…") { model.editor = .unlock(closed) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // MARK: - Menus

    private func menu(for row: ListRow?) -> [NSMenuItem] {
        switch row?.content {
        case .document: return row?.ref.flatMap { model.document(id: $0.documentID) }.map(documentMenu) ?? []
        case .item: return row?.ref.map(itemMenu) ?? []
        case .closed(let closed), .closedDetail(let closed):
            return [ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([closed.url]) },
                    ActionMenuItem("Remove from List") { model.removeFromList(closed) }]
        case nil: return newItems(near: nil)
        }
    }

    private func documentMenu(_ open: OpenDocument) -> [NSMenuItem] {
        var items: [NSMenuItem] = [
            ActionMenuItem("Edit Document…") { model.editor = .document(open.id) },
            ActionMenuItem("Credentials…") { model.editor = .credentials(open.id) },
            submenu("New", newItems(near: NodeRef(documentID: open.id, itemID: nil))),
            .separator(),
            ActionMenuItem("Save", isEnabled: open.isEdited) { model.save(open.id) },
            ActionMenuItem("Save As…") { FilePanels.saveAs(open, model) },
            ActionMenuItem("Password Protection…") { model.editor = .protection(open.id) },
        ]
        if open.key != nil { items.append(ActionMenuItem("Lock") { model.lock(documentID: open.id) }) }
        return items + [ActionMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([open.url]) },
                        ActionMenuItem("Close Document") { model.close(documentID: open.id) }]
    }

    private func itemMenu(_ ref: NodeRef) -> [NSMenuItem] {
        var items: [NSMenuItem] = [ActionMenuItem("Connect") { model.connect(ref) }]
        if let itemID = ref.itemID, model.document(id: ref.documentID)?.document.item(withID: itemID)?.type == .ssh {
            let files = ActionMenuItem("Connect using SFTP") { model.connectUsingSFTP(ref) }
            files.keyEquivalent = "f"
            files.keyEquivalentModifierMask = [.command, .shift]
            items.append(files)
        }
        if let itemID = ref.itemID, model.sessions.connectedItemIDs.contains(itemID) {
            items.append(ActionMenuItem("Disconnect") { model.sessions.disconnect(itemID: itemID) })
        }
        items += [ActionMenuItem("Edit…") { model.beginEdit(ref) }, ActionMenuItem("Duplicate") { model.duplicate(ref) }]
        let others = model.documents.filter { $0.id != ref.documentID }
        if !others.isEmpty {
            for copy in [false, true] {
                items.append(submenu(copy ? "Copy to Document" : "Move to Document", others.map { other in
                    ActionMenuItem(other.document.name) { model.transfer(ref, to: other.id, copy: copy) }
                }))
            }
        }
        return items + [submenu("New", newItems(near: ref)), .separator(), ActionMenuItem("Delete") { model.delete(ref) }]
    }

    /// The same as `NewItemMenu`.
    private func newItems(near ref: NodeRef?) -> [NSMenuItem] {
        func item(_ title: String, _ type: ItemType) -> NSMenuItem { ActionMenuItem(title) { model.beginNewItem(type, near: ref) } }
        return [item("SSH Connection", .ssh), item("RDP Connection", .rdp), item("SFTP Connection", .sftp), item("Tunnel", .tunnel),
                .separator(), item("Folder", .folder)]
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = NSMenu()
        item.submenu?.autoenablesItems = false
        item.submenu?.items = items
        return item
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

private struct HeaderStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

/// A solid blue selected row, like in the connections list.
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
                    // The list lays its button over it.
                    if isConnected {
                        Image(systemName: "eject.fill").font(.system(size: 10))
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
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
