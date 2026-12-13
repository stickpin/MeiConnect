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

                if !model.sessions.externalSessions.isEmpty {
                    Section("Opened in iTerm2") {
                        ForEach(Array(model.sessions.externalSessions.enumerated()), id: \.offset) { _, title in
                            Label(title, systemImage: "terminal")
                                .foregroundStyle(.secondary)
                                .selectionDisabled()
                        }
                    }
                }
            }
            .listStyle(.sidebar)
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
        return AnyView(ItemRow(item: item, viaSSM: item.type.isConnection && settings?.transport?.kind == .ssm)
            .tag(ref.tag)
            .draggable(ref.tag)
            .dropDestination(for: String.self) { tags, _ in
                tags.forEach { model.move($0, onto: ref) }
                return true
            })
    }

    private func documentHeader(_ open: OpenDocument) -> some View {
        HStack {
            Image(systemName: "doc.text")
            Text(open.document.name)
        }
        .contextMenu {
            Button("Edit Document…") { model.editor = .document(open.id) }
            Button("Credentials…") { model.editor = .credentials(open.id) }
            Menu("New") { NewItemMenu(ref: NodeRef(documentID: open.id, itemID: nil)) }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([open.url]) }
            Button("Close Document") { model.close(documentID: open.id) }
        }
        .dropDestination(for: String.self) { tags, _ in
            tags.forEach { model.move($0, onto: NodeRef(documentID: open.id, itemID: nil)) }
            return true
        }
    }

    @ViewBuilder
    private func itemMenu(for ref: NodeRef?) -> some View {
        if let ref {
            Button("Connect") { model.connect(ref) }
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

struct ItemRow: View {
    let item: Item
    let viaSSM: Bool

    var body: some View {
        HStack(spacing: 6) {
            if item.type == .folder {
                Image(systemName: "folder")
                    .foregroundStyle(Color.accentColor)
            } else {
                TypeBadge(text: item.type.badge, color: item.type.color)
            }
            Text(item.name)
                .lineLimit(1)
            Spacer(minLength: 4)
            if viaSSM {
                TypeBadge(text: "SSM", color: .purple)
            }
        }
    }
}

struct TypeBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(minWidth: 28)
            .background(color.opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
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
