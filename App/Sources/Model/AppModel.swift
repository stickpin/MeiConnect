import AppKit
import Foundation
import MeiConnectCore
import Observation

/// How the navigation panel behaves.
enum NavigationMode: String, CaseIterable, Identifiable {
    case shown, autoHide, hidden
    var id: String { rawValue }
    var label: String {
        switch self {
        case .shown: return "Show"
        case .autoHide: return "Auto-hide"
        case .hidden: return "Hide"
        }
    }
}

/// How long the pointer rests on the window's left edge before the auto-hide panel opens.
enum PanelDelay: Int, CaseIterable, Identifiable {
    /// In milliseconds.
    case instant = 200, short = 500, medium = 1000, long = 1500
    static let key = "navigationPanelDelay"
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .instant: return "Instant (0.2 seconds)"
        case .short: return "Short (0.5 seconds)"
        case .medium: return "Medium (1 second)"
        case .long: return "Long (1.5 seconds)"
        }
    }
}

enum AppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// A node selected in the sidebar: a document root or an item inside it.
struct NodeRef: Hashable, Codable {
    var documentID: String
    var itemID: String?

    var tag: String { itemID.map { "\(documentID)|\($0)" } ?? documentID }

    init(documentID: String, itemID: String?) {
        self.documentID = documentID
        self.itemID = itemID
    }

    init?(tag: String) {
        let parts = tag.split(separator: "|", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        documentID = first
        itemID = parts.count > 1 ? parts[1] : nil
    }
}

/// What the editor sheet is editing.
enum EditorRequest: Identifiable {
    case item(NodeRef, Item, isNew: Bool)
    case document(String)
    case credentials(String)
    case protection(String)
    case unlock(ClosedDocument)
    case royalImport(RoyalImport)

    var id: String {
        switch self {
        case .item(let ref, let item, _): return "item-\(ref.documentID)-\(item.id)"
        case .document(let id): return "doc-\(id)"
        case .credentials(let id): return "cred-\(id)"
        case .protection(let id): return "lock-\(id)"
        case .unlock(let closed): return "unlock-\(closed.id)"
        case .royalImport: return "royal-import"
        }
    }
}

@Observable
final class AppModel {
    var documents: [OpenDocument] = []
    var closedDocuments: [ClosedDocument] = []
    /// Paths of the sidebar's documents, open or not, in their order.
    var documentOrder: [String] = [] {
        didSet { UserDefaults.standard.set(documentOrder, forKey: Self.openDocumentsKey) }
    }
    var recentDocuments: [String] = UserDefaults.standard.stringArray(forKey: AppModel.recentDocumentsKey) ?? [] {
        didSet { UserDefaults.standard.set(recentDocuments, forKey: Self.recentDocumentsKey) }
    }
    /// Locked documents whose password is still to be asked after launch.
    @ObservationIgnored var unlockQueue: [String] = []
    /// Off: changes stay in memory until File > Save.
    var autoSave: Bool = UserDefaults.standard.object(forKey: AppModel.autoSaveKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoSave, forKey: Self.autoSaveKey)
            if autoSave { documents.filter(\.isEdited).forEach { save($0.id) } }
        }
    }
    var selectionTag: String?
    var editor: EditorRequest?
    var alertMessage: String?
    var showInspector = false
    var showToolbar: Bool = UserDefaults.standard.object(forKey: "showToolbar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showToolbar, forKey: "showToolbar") }
    }
    let sessions = SessionStore()
    /// Goes up whenever a connection or a folder is opened.
    private(set) var connectCount = 0

    var navigationMode: NavigationMode {
        didSet {
            UserDefaults.standard.set(navigationMode.rawValue, forKey: "navigationMode")
            if navigationMode != .hidden {
                UserDefaults.standard.set(navigationMode.rawValue, forKey: "lastVisibleNavigationMode")
            }
        }
    }

    /// Hides the navigation panel, or brings back the mode it had (Show or Auto-hide).
    func toggleNavigationPanel() {
        if navigationMode == .hidden {
            navigationMode = NavigationMode(rawValue: UserDefaults.standard.string(forKey: "lastVisibleNavigationMode") ?? "") ?? .shown
        } else {
            UserDefaults.standard.set(navigationMode.rawValue, forKey: "lastVisibleNavigationMode")
            navigationMode = .hidden
        }
    }
    var appearance: AppearanceSetting {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            appearance.apply()
        }
    }

    /// Folders open in the navigation tree. Kept here (and saved) so the tree looks
    /// the same after the auto-hide panel slides away and back, and after a restart.
    /// How far the connections list is scrolled, so that the auto-hide panel shows the same place again.
    @ObservationIgnored var listScrollOffset: CGFloat = 0

    var expandedFolders: Set<String> {
        didSet { UserDefaults.standard.set(Array(expandedFolders), forKey: Self.expandedFoldersKey) }
    }

    private static let expandedFoldersKey = "expandedFolders"

    @ObservationIgnored private var closeTabMonitor: Any?

    /// ⌘W closes the active tab, like RoyalTSX, and never the main window (only ⌘Q quits).
    /// In Settings and sheets, ⌘W keeps its usual meaning.
    private func installCloseTabShortcut() {
        closeTabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "w",
                  let window = event.window, window.sheetParent == nil, !(window is NSPanel),
                  window.attachedSheet == nil,
                  window.identifier?.rawValue.contains("Settings") != true
            else { return event }
            self.closeTab(self.sessions.activeTabID)
            return nil
        }
    }

    init() {
        let defaults = UserDefaults.standard
        navigationMode = NavigationMode(rawValue: defaults.string(forKey: "navigationMode") ?? "") ?? .shown
        appearance = AppearanceSetting(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        expandedFolders = Set(defaults.stringArray(forKey: Self.expandedFoldersKey) ?? [])
        restoreDocuments()
        installCloseTabShortcut()
        AppDelegate.openConnectionCount = { [sessions] in sessions.openConnectionCount }
        AppDelegate.settleChanges = { [weak self] in self?.settleAllChanges() ?? true }
        AppDelegate.openFiles = { [weak self] urls in urls.forEach { self?.open(url: $0) } }
    }

    /// Closes a tab, after asking when that would end a connection.
    func closeTab(_ id: UUID?) {
        guard let tab = sessions.tabs.first(where: { $0.id == id }) else { return }
        guard tab.isConnection, Confirmation.closeTab.isEnabled,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible })
        else { return sessions.close(tab.id) }
        guard window.attachedSheet == nil else { return }
        let alert = Confirmation.closeTab.alert(
            title: "Are you sure you want to close “\(tab.title)”?",
            message: "This closes the tab and ends its connection.", action: "Close")
        alert.beginSheetModal(for: window) { [sessions] response in
            if Confirmation.closeTab.accepted(response, in: alert) { sessions.close(tab.id) }
        }
    }

    // MARK: - Selection

    func isExpanded(_ folderID: String) -> Bool { expandedFolders.contains(folderID) }

    func setExpanded(_ folderID: String, _ expanded: Bool) {
        if expanded { expandedFolders.insert(folderID) } else { expandedFolders.remove(folderID) }
    }

    var selection: NodeRef? { selectionTag.flatMap(NodeRef.init(tag:)) }

    var selectedItem: Item? {
        guard let ref = selection, let itemID = ref.itemID else { return nil }
        return document(id: ref.documentID)?.document.item(withID: itemID)
    }

    func document(id: String) -> OpenDocument? {
        documents.first { $0.id == id }
    }

    /// The folder new items go into: the selected folder, or the selected item's folder.
    func targetFolder(for ref: NodeRef?) -> (documentID: String, folderID: String?)? {
        guard let ref = ref ?? documents.first.map({ NodeRef(documentID: $0.id, itemID: nil) }),
              let doc = document(id: ref.documentID) else { return nil }
        guard let itemID = ref.itemID, let path = doc.document.path(to: itemID) else { return (doc.id, nil) }
        if path.last?.type == .folder { return (doc.id, itemID) }
        return (doc.id, path.dropLast().last?.id)
    }

    // MARK: - Items

    func beginNewItem(_ type: ItemType, near ref: NodeRef? = nil) {
        guard let target = targetFolder(for: ref ?? selection) else { return }
        let name = type == .folder ? "New folder" : "New \(type.badge) connection"
        var item = Item(type: type, name: name)
        if type == .tunnel { item.tunnel = TunnelSpec(mode: .sshLocal) }
        editor = .item(NodeRef(documentID: target.documentID, itemID: target.folderID), item, isNew: true)
    }

    func beginEdit(_ ref: NodeRef) {
        guard let itemID = ref.itemID else {
            editor = .document(ref.documentID)
            return
        }
        guard let item = document(id: ref.documentID)?.document.item(withID: itemID) else { return }
        editor = .item(ref, item, isNew: false)
    }

    /// Saves an item from the editor. For a new item, `ref.itemID` is the parent folder.
    /// - Parameter secrets: passwords typed for it, by the names it has for them.
    func commit(_ item: Item, ref: NodeRef, isNew: Bool, secrets: [String: String] = [:]) throws {
        try mutate(ref.documentID, storing: secrets) { doc in
            if isNew {
                doc.insert(item, into: ref.itemID)
            } else {
                doc.update(item)
            }
        }
        // Open the folder a new item went into, so it is visible.
        if isNew, let parent = ref.itemID { setExpanded(parent, true) }
        selectionTag = NodeRef(documentID: ref.documentID, itemID: item.id).tag
    }

    /// Deletes a connection or a folder with everything in it, after asking.
    func delete(_ ref: NodeRef) {
        guard let itemID = ref.itemID, let item = document(id: ref.documentID)?.document.item(withID: itemID) else { return }
        func count(_ items: [Item]?) -> Int { (items ?? []).reduce(0) { $0 + 1 + count($1.children) } }
        let inside = count(item.children)
        let message = item.type != .folder ? "The connection is removed from the document."
            : inside == 0 ? "The folder is empty."
            : inside == 1 ? "The item inside is deleted too." : "The \(inside) items inside are deleted too."
        guard Confirmation.agreeToDelete(item.name, message: message) else { return }
        mutate(ref.documentID) { _ = $0.remove(id: itemID) }
        if selectionTag == ref.tag { selectionTag = nil }
    }

    func duplicate(_ ref: NodeRef) {
        guard let itemID = ref.itemID, let doc = document(id: ref.documentID)?.document,
              let path = doc.path(to: itemID), var copy = path.last else { return }
        func renew(_ item: inout Item) {
            item.id = Item.newID()
            if item.children != nil {
                for index in item.children!.indices { renew(&item.children![index]) }
            }
        }
        renew(&copy)
        copy.name += " copy"
        mutate(ref.documentID) { _ = $0.insert(copy, into: path.dropLast().last?.id) }
    }

    func canMove(_ source: NodeRef, to place: DropPlace, in documentID: String) -> Bool {
        guard let itemID = source.itemID, let target = document(id: documentID)?.document else { return false }
        if source.documentID == documentID { return target.canMove(id: itemID, to: place) }
        switch place {
        case .top, .bottom: return true
        case .into(let id): return target.item(withID: id)?.type == .folder
        case .before(let id), .after(let id): return target.item(withID: id) != nil
        }
    }

    func move(_ source: NodeRef, to place: DropPlace, in documentID: String) {
        guard let itemID = source.itemID, canMove(source, to: place, in: documentID) else { return }
        if source.documentID == documentID {
            mutate(documentID) { _ = $0.move(id: itemID, to: place) }
        } else {
            transfer(source, to: documentID, at: place, copy: false)
        }
    }

    /// Moves or copies an item to another document, with the credentials, AWS keys and passwords it uses.
    func transfer(_ source: NodeRef, to documentID: String, at place: DropPlace = .bottom, copy: Bool) {
        guard let itemID = source.itemID, source.documentID != documentID,
              let from = document(id: source.documentID)?.document, let transfer = from.transfer(of: itemID),
              let before = document(id: documentID)?.document else { return }
        var secrets: [String: String] = [:]
        for ref in Set(transfer.secretRefs) { secrets[ref] = from.readSecret(ref) }
        var target = before
        guard let added = target.add(transfer, at: place, newIDs: copy, secrets: secrets, known: before.readSecret) else { return }
        do {
            guard try mutate(documentID, storing: added.secrets, { $0 = target }) else {
                // Not saved, so the item must stay where it is.
                mutate(documentID, removedSecrets: Array(added.secrets.keys), saves: false) { $0 = before }
                return
            }
        } catch {
            alertMessage = "“\(transfer.item.name)” was not \(copy ? "copied" : "moved"): \(error.localizedDescription)"
            return
        }
        if !copy { mutate(source.documentID) { _ = $0.remove(id: itemID) } }
        selectionTag = NodeRef(documentID: documentID, itemID: added.id).tag
    }

    // MARK: - Royal TSX

    /// Adds what was read to an open document, or makes a new one when `documentID` is nil.
    func add(_ royal: RoyalImport, to documentID: String?) {
        if let documentID {
            mutate(documentID) { $0.add(royal, folderName: "Royal TSX import") }
            if let folder = document(id: documentID)?.document.items.last {
                setExpanded(folder.id, true)
                selectionTag = NodeRef(documentID: documentID, itemID: folder.id).tag
            }
        } else {
            FilePanels.newDocument(self, content: royal.document)
        }
    }

    // MARK: - Connecting

    /// Connects the item with this id in whichever open document holds it.
    func connectItem(id: String?) {
        guard let id, let open = documents.first(where: { $0.document.item(withID: id) != nil }) else { return }
        connect(NodeRef(documentID: open.id, itemID: id))
    }

    func connect(_ ref: NodeRef?) {
        guard let ref, let itemID = ref.itemID, let open = document(id: ref.documentID),
              let item = open.document.item(withID: itemID) else { return }
        connectCount += 1
        if item.type == .folder {
            sessions.openDashboard(documentID: open.id, folder: item)
            return
        }
        if item.type == .ssh || item.type == .tunnel,
           let keyPath = open.document.credential(for: open.document.effectiveSettings(for: item.id))?.keyPath,
           !keyPath.trimmingCharacters(in: .whitespaces).isEmpty,
           !FileManager.default.fileExists(atPath: (keyPath as NSString).expandingTildeInPath) {
            alertMessage = "\(item.name): the private key \(keyPath) does not exist. ssh will skip it and can only try a password."
        }
        if item.type == .rdp {
            let missing = SharedFolder.list(item.rdp?.folders ?? []).map(\.path).filter { path in
                var isFolder: ObjCBool = false
                return !(FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue)
            }
            if !missing.isEmpty {
                alertMessage = "\(item.name): the server will not see \(missing.joined(separator: ", ")), because this folder does not exist right now."
            }
        }
        let busy = item.type == .ssh ? SessionStore.busyLocalPorts(item.forwards ?? []) : []
        do {
            try sessions.connect(item: item, in: open.document)
            if !busy.isEmpty {
                let ports = busy.map(String.init).joined(separator: ", ")
                alertMessage = "\(item.name): local port \(ports) is already in use on this Mac, so that tunnel will not work. The connection was opened anyway."
            }
        } catch {
            alertMessage = "\(item.name): \(error.localizedDescription)"
        }
    }
}

extension AppModel {
    /// The server's files for an SSH or SFTP connection: beside its open terminal, or in a tab of their own.
    func connectUsingSFTP(_ ref: NodeRef?) {
        guard let ref, let itemID = ref.itemID, let open = document(id: ref.documentID),
              let item = open.document.item(withID: itemID) else { return }
        if item.type == .sftp { return connect(ref) }
        guard item.type == .ssh else { return }
        if let tab = sessions.tabs.first(where: { $0.kind == .terminal && $0.itemID == itemID && $0.isRunning }) {
            sessions.activeTabID = tab.id
            return showFilesPanel(tab.id)
        }
        do {
            try sessions.openFiles(item: item, in: open.document)
        } catch {
            alertMessage = "\(item.name): \(error.localizedDescription)"
        }
    }

    /// Whether the selected item is an SSH or SFTP connection.
    var selectionOffersFiles: Bool {
        guard let ref = selection, let itemID = ref.itemID,
              let type = document(id: ref.documentID)?.document.item(withID: itemID)?.type else { return false }
        return type == .ssh || type == .sftp
    }

    /// The terminal tab whose file panel ⇧⌘F shows or hides.
    var filesPanelTab: SessionTab? {
        sessions.activeTab.flatMap { $0.kind == .terminal && $0.type == .ssh && $0.isRunning ? $0 : nil }
    }

    func toggleFilesPanel(_ tabID: UUID) {
        if sessions.filesPanelTabs.contains(tabID) {
            sessions.hideFilesPanel(tabID)
        } else {
            showFilesPanel(tabID)
        }
    }

    /// Also reconnects a panel whose connection ended.
    func showFilesPanel(_ tabID: UUID) {
        guard let itemID = sessions.tabs.first(where: { $0.id == tabID })?.itemID,
              let open = documents.first(where: { $0.document.item(withID: itemID) != nil }),
              let item = open.document.item(withID: itemID) else { return }
        do {
            try sessions.showFilesPanel(tabID, item: item, in: open.document)
        } catch {
            alertMessage = "\(item.name): \(error.localizedDescription)"
        }
    }
}

extension CommandError: @retroactive LocalizedError {
    public var errorDescription: String? { description }
}
