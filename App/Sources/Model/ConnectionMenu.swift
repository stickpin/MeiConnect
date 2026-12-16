import AppKit
import MeiConnectCore

extension AppModel {
    /// The right-click menu of a connection, in the panel and on its tabs.
    func connectionMenu(_ ref: NodeRef) -> [NSMenuItem] {
        var items: [NSMenuItem] = [ActionMenuItem("Connect") { self.connect(ref) }]
        if let itemID = ref.itemID, document(id: ref.documentID)?.document.item(withID: itemID)?.type == .ssh {
            let files = ActionMenuItem("Connect using SFTP") { self.connectUsingSFTP(ref) }
            files.keyEquivalent = "f"
            files.keyEquivalentModifierMask = [.command, .shift]
            items.append(files)
        }
        if let itemID = ref.itemID, sessions.connectedItemIDs.contains(itemID) {
            items.append(ActionMenuItem("Disconnect") { self.sessions.disconnect(itemID: itemID) })
        }
        items += [ActionMenuItem("Edit…") { self.beginEdit(ref) }, ActionMenuItem("Duplicate") { self.duplicate(ref) }]
        let others = documents.filter { $0.id != ref.documentID }
        if !others.isEmpty {
            for copy in [false, true] {
                items.append(Self.submenu(copy ? "Copy to Document" : "Move to Document", others.map { other in
                    ActionMenuItem(other.document.name) { self.transfer(ref, to: other.id, copy: copy) }
                }))
            }
        }
        return items + [Self.submenu("New", newItemsMenu(near: ref)), .separator(), ActionMenuItem("Delete") { self.delete(ref) }]
    }

    /// The same as `NewItemMenu`.
    func newItemsMenu(near ref: NodeRef?) -> [NSMenuItem] {
        func item(_ title: String, _ type: ItemType) -> NSMenuItem { ActionMenuItem(title) { [weak self] in self?.beginNewItem(type, near: ref) } }
        return [item("SSH Connection", .ssh), item("RDP Connection", .rdp), item("SFTP Connection", .sftp), item("Tunnel", .tunnel),
                .separator(), item("Folder", .folder)]
    }

    static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = NSMenu()
        item.submenu?.autoenablesItems = false
        item.submenu?.items = items
        return item
    }

    /// The right-click menu of a tab: its connection's menu, then closing tabs.
    func tabMenu(_ tab: SessionTab) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let itemID = tab.itemID, let open = documents.first(where: { $0.document.item(withID: itemID) != nil }) {
            items = connectionMenu(NodeRef(documentID: open.id, itemID: itemID)) + [.separator()]
        }
        let tabs = sessions.tabs
        let index = tabs.firstIndex { $0.id == tab.id } ?? 0
        let others = tabs.filter { $0.id != tab.id }.map(\.id)
        let right = tabs.suffix(from: min(index + 1, tabs.count)).map(\.id)
        return items + [
            ActionMenuItem("Close Tab") { self.closeTab(tab.id) },
            ActionMenuItem("Close Other Tabs", isEnabled: !others.isEmpty) { others.forEach { self.closeTab($0) } },
            ActionMenuItem("Close Tabs to the Right", isEnabled: !right.isEmpty) { right.forEach { self.closeTab($0) } },
        ]
    }
}
