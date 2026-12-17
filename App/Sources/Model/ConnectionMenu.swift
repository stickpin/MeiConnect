import AppKit
import MeiConnectCore

extension AppModel {
    /// The right-click menu of a connection, in the panel and on its tabs.
    func connectionMenu(_ ref: NodeRef, tab: UUID? = nil) -> [NSMenuItem] {
        var items: [NSMenuItem] = [ActionMenuItem("Connect") { self.connect(ref) }]
        if let itemID = ref.itemID, document(id: ref.documentID)?.document.item(withID: itemID)?.type == .ssh {
            let files = ActionMenuItem("Connect using SFTP") { self.connectUsingSFTP(ref) }
            files.keyEquivalent = "f"
            files.keyEquivalentModifierMask = [.command, .shift]
            items.append(files)
        }
        if let itemID = ref.itemID, let ended = sessions.tabs.first(where: { $0.id == tab && Self.canReconnect($0) })
            ?? sessions.tabs.first(where: { $0.itemID == itemID && Self.canReconnect($0) }) {
            items.append(ActionMenuItem("Reconnect") { self.reconnect(tabID: ended.id) })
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

    static func canReconnect(_ tab: SessionTab) -> Bool {
        switch tab.kind {
        case .terminal, .tunnel, .rdp, .files: return !tab.isRunning
        default: return false
        }
    }

    /// Starts an ended session again in its own tab.
    func reconnect(tabID: UUID) {
        guard let tab = sessions.tabs.first(where: { $0.id == tabID }), let itemID = tab.itemID,
              let open = documents.first(where: { $0.document.item(withID: itemID) != nil }),
              let item = open.document.item(withID: itemID) else { return }
        switch tab.kind {
        case .terminal:
            do { try sessions.reconnectTerminal(tabID: tabID, item: item, in: open.document) }
            catch { alertMessage = "\(item.name): \(error.localizedDescription)" }
        case .files: connectUsingSFTP(itemID: itemID)
        default: connectItem(id: itemID)
        }
    }

    /// Changes a tunnel's ports from its tab: saved in the connection, and the tunnel starts again with them.
    func changeForwards(tabID: UUID, _ change: (inout [PortForward]) -> Void) {
        guard let tab = sessions.tabs.first(where: { $0.id == tabID }), let itemID = tab.itemID,
              let open = documents.first(where: { $0.document.item(withID: itemID) != nil }),
              var item = open.document.item(withID: itemID) else { return }
        var forwards = item.effectiveForwards
        change(&forwards)
        item.forwards = forwards
        let changed = item
        _ = mutate(open.id) { $0.update(changed) }
        guard let saved = document(id: open.id)?.document else { return }
        do { try sessions.restartTunnel(tabID: tabID, item: changed, in: saved) }
        catch { alertMessage = "\(item.name): \(error.localizedDescription)" }
    }

    /// The right-click menu of a tab: its connection's menu, then closing tabs.
    func tabMenu(_ tab: SessionTab) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let itemID = tab.itemID, let open = documents.first(where: { $0.document.item(withID: itemID) != nil }) {
            items = connectionMenu(NodeRef(documentID: open.id, itemID: itemID), tab: tab.id) + [.separator()]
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
