import AppKit
import MeiConnectCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = ""
    @State private var dragged: NodeRef?
    @State private var dropTarget: DropPlace?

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
            .background(ListDrop(dragged: dragged, place: dropPlace) { dropTarget = $0 } onDrop: { place in
                if let dragged { model.move(dragged, to: place) }
                dragged = nil
            })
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
            .modifier(DragRow(ref: ref, isEnabled: filter.isEmpty, dragged: $dragged, target: dropTarget)))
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
        .background {
            if let place = dropTarget, place == .top || place == .bottom, dragged?.documentID == open.id {
                RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: 2).padding(.horizontal, -6).padding(.vertical, -3)
            }
        }
    }

    /// Where a drop on this row of the list goes; `part` is how far down the row it is, from 0 to 1.
    /// The edges of a row mean next to it, the middle of a folder means into it. The header is the
    /// start of the document, and the space below the rows the end.
    private func dropPlace(row: Int, part: CGFloat) -> DropPlace? {
        guard let dragged, let open = model.document(id: dragged.documentID) else { return nil }
        var rows: [(documentID: String, item: Item?)] = []
        func add(_ items: [Item], _ documentID: String) {
            for item in items {
                rows.append((documentID, item))
                if item.type == .folder, model.isExpanded(item.id) { add(item.children ?? [], documentID) }
            }
        }
        for open in model.documents {
            rows.append((open.id, nil))
            add(open.document.items, open.id)
        }
        let place: DropPlace
        if rows.indices.contains(row) {
            guard rows[row].documentID == open.id else { return nil }
            if let item = rows[row].item {
                let isFolder = item.type == .folder
                let edge = isFolder ? 0.25 : 0.5
                let isOpenWithRows = isFolder && model.isExpanded(item.id) && item.children?.isEmpty == false
                place = part < edge ? .before(item.id) : part >= 1 - edge && !isOpenWithRows ? .after(item.id) : .into(item.id)
            } else {
                place = .top
            }
        } else {
            place = .bottom
        }
        return model.canMove(dragged, to: place, in: open.id) ? place : nil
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

/// Makes a row draggable, and marks where a dragged item would go.
private struct DragRow: ViewModifier {
    let ref: NodeRef
    let isEnabled: Bool
    @Binding var dragged: NodeRef?
    let target: DropPlace?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay { marker(ref.itemID ?? "").padding(.vertical, -8) }
            .onDrag {
                dragged = isEnabled ? ref : nil
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: UTType.meiconnectItem.identifier, visibility: .ownProcess) { done in
                    done(Data(ref.tag.utf8), nil)
                    return nil
                }
                return provider
            }
    }

    @ViewBuilder
    private func marker(_ id: String) -> some View {
        switch target {
        case .into(id):
            RoundedRectangle(cornerRadius: 5).stroke(Color.accentColor, lineWidth: 2).padding(.horizontal, -4).padding(.vertical, 3)
        case .before(id), .after(id):
            Capsule().fill(Color.accentColor).frame(height: 2)
                .frame(maxHeight: .infinity, alignment: target == .before(id) ? .top : .bottom)
        default: EmptyView()
        }
    }
}

/// Takes drops anywhere in the list. SwiftUI's own drop areas are as small as the text of a row
/// and leave out the space below the rows, so this lays one view over the whole table.
/// Clicks go through it.
private struct ListDrop: NSViewRepresentable {
    let dragged: NodeRef?
    /// The place for a row and how far down the row it is, from 0 to 1.
    let place: (Int, CGFloat) -> DropPlace?
    let onTarget: (DropPlace?) -> Void
    let onDrop: (DropPlace) -> Void

    final class Zone: NSView {
        var owner: ListDrop?
        private weak var table: NSTableView?
        private var target: DropPlace?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func cover(_ table: NSTableView) {
            self.table = table
            if table.subviews.last !== self { table.addSubview(self, positioned: .above, relativeTo: nil) }
            frame = table.bounds
            autoresizingMask = [.width, .height]
        }

        private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard let table, let owner, owner.dragged != nil else { return [] }
            let y = table.convert(sender.draggingLocation, from: nil).y
            // The gap above a section belongs to the row before it.
            let row = (0..<table.numberOfRows).last { table.rect(ofRow: $0).minY <= y } ?? 0
            let rect = table.rect(ofRow: row)
            let isBelow = row == table.numberOfRows - 1 && y > rect.maxY
            set(owner.place(isBelow ? table.numberOfRows : row, min(1, max(0, (y - rect.minY) / max(1, rect.height)))))
            scroll(table, y)
            return target == nil ? [] : .move
        }

        /// Scrolls while the pointer rests near the upper or lower edge.
        private func scroll(_ table: NSTableView, _ y: CGFloat) {
            let visible = table.visibleRect
            let step: CGFloat = y < visible.minY + 20 ? -12 : y > visible.maxY - 20 ? 12 : 0
            guard step != 0 else { return }
            table.scrollToVisible(NSRect(x: visible.minX, y: step < 0 ? visible.minY + step : visible.maxY, width: 1, height: abs(step)))
        }

        private func set(_ new: DropPlace?) {
            guard new != target else { return }
            target = new
            owner?.onTarget(new)
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }

        override func draggingExited(_ sender: NSDraggingInfo?) { set(nil) }

        override func draggingEnded(_ sender: NSDraggingInfo) { set(nil) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard update(sender) != [], let target else { return false }
            owner?.onDrop(target)
            set(nil)
            return true
        }
    }

    func makeCoordinator() -> Zone {
        let zone = Zone()
        zone.registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.meiconnectItem.identifier)])
        return zone
    }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let zone = context.coordinator
        zone.owner = self
        // The list makes its table after this view.
        DispatchQueue.main.async {
            var parent = view.superview
            while let current = parent {
                if let table = Self.table(in: current) { return zone.cover(table) }
                parent = current.superview
            }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Zone) { coordinator.removeFromSuperview() }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews { if let table = table(in: child) { return table } }
        return nil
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
