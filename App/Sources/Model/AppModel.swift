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

/// A document open in the sidebar, with the file it was loaded from.
struct OpenDocument: Identifiable, Hashable {
    var url: URL
    var document: MeiDocument
    var id: String { document.id }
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

    var id: String {
        switch self {
        case .item(let ref, let item, _): return "item-\(ref.documentID)-\(item.id)"
        case .document(let id): return "doc-\(id)"
        case .credentials(let id): return "cred-\(id)"
        }
    }
}

@Observable
final class AppModel {
    var documents: [OpenDocument] = []
    var selectionTag: String?
    var editor: EditorRequest?
    var alertMessage: String?
    var showInspector = false
    var showToolbar: Bool = UserDefaults.standard.object(forKey: "showToolbar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showToolbar, forKey: "showToolbar") }
    }
    let sessions = SessionStore()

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
    var expandedFolders: Set<String> {
        didSet { UserDefaults.standard.set(Array(expandedFolders), forKey: Self.expandedFoldersKey) }
    }

    private static let openDocumentsKey = "openDocuments"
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

    // MARK: - Documents

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("MeiConnect", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func restoreDocuments() {
        let paths = UserDefaults.standard.stringArray(forKey: Self.openDocumentsKey) ?? []
        var failed: [String] = []
        for path in paths {
            let url = URL(fileURLWithPath: path)
            do {
                documents.append(OpenDocument(url: url, document: try MeiDocument.load(from: url)))
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        if documents.isEmpty {
            let url = Self.supportDirectory.appendingPathComponent("My connections.\(MeiDocument.fileExtension)")
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    documents.append(OpenDocument(url: url, document: try MeiDocument.load(from: url)))
                } catch {
                    // Never overwrite a file we could not read: keep it as a backup first.
                    let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                    let backup = url.deletingPathExtension()
                        .appendingPathExtension("unreadable-\(stamp)")
                        .appendingPathExtension(MeiDocument.fileExtension)
                    try? FileManager.default.moveItem(at: url, to: backup)
                    alertMessage = "MeiConnect could not read \(url.lastPathComponent), so it was kept as \(backup.lastPathComponent) and a new document was started."
                }
            }
            if documents.isEmpty {
                let doc = MeiDocument.sample()
                documents.append(OpenDocument(url: url, document: doc))
                save(doc.id)
            }
        }
        if !failed.isEmpty, alertMessage == nil {
            alertMessage = "Could not open: " + failed.joined(separator: ", ") + ". The files were left untouched."
        }
        // Keep unreadable files in the list so a newer build can still open them.
        let open = documents.map(\.url.path)
        UserDefaults.standard.set(open + paths.filter { !open.contains($0) }, forKey: Self.openDocumentsKey)
    }

    private func rememberOpenDocuments() {
        UserDefaults.standard.set(documents.map(\.url.path), forKey: Self.openDocumentsKey)
    }

    func open(url: URL) {
        if documents.contains(where: { $0.url == url }) { return }
        do {
            let doc = try MeiDocument.load(from: url)
            if documents.contains(where: { $0.id == doc.id }) {
                alertMessage = "A document with the same id is already open."
                return
            }
            documents.append(OpenDocument(url: url, document: doc))
            rememberOpenDocuments()
        } catch {
            alertMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func newDocument(at url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        let doc = MeiDocument(name: name)
        documents.append(OpenDocument(url: url, document: doc))
        save(doc.id)
        rememberOpenDocuments()
        selectionTag = NodeRef(documentID: doc.id, itemID: nil).tag
    }

    func close(documentID: String) {
        documents.removeAll { $0.id == documentID }
        rememberOpenDocuments()
        if selection?.documentID == documentID { selectionTag = nil }
    }

    func save(_ documentID: String) {
        guard let doc = document(id: documentID) else { return }
        do {
            try doc.document.save(to: doc.url)
        } catch {
            alertMessage = "Could not save \(doc.url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Applies a change to a document and saves it straight away.
    func mutate(_ documentID: String, _ change: (inout MeiDocument) -> Void) {
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return }
        change(&documents[index].document)
        save(documentID)
    }

    // MARK: - Items

    func beginNewItem(_ type: ItemType, near ref: NodeRef? = nil) {
        guard let target = targetFolder(for: ref ?? selection) else { return }
        let name = type == .folder ? "New folder" : "New \(type.badge) connection"
        var item = Item(type: type, name: name)
        if type == .tunnel { item.tunnel = TunnelSpec(mode: .ssmPort) }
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
    func commit(_ item: Item, ref: NodeRef, isNew: Bool) {
        mutate(ref.documentID) { doc in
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

    func delete(_ ref: NodeRef) {
        guard let itemID = ref.itemID else { return }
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

    func move(_ tag: String, onto target: NodeRef) {
        guard let source = NodeRef(tag: tag), let itemID = source.itemID,
              source.documentID == target.documentID,
              let folder = targetFolder(for: target) else { return }
        mutate(source.documentID) { _ = $0.move(id: itemID, into: folder.folderID) }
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
        if item.type == .folder {
            sessions.openDashboard(documentID: open.id, folder: item)
            return
        }
        if item.type == .ssh || item.type == .tunnel,
           let keyPath = open.document.credential(withID: open.document.effectiveSettings(for: item.id).credential)?.keyPath,
           !keyPath.trimmingCharacters(in: .whitespaces).isEmpty,
           !FileManager.default.fileExists(atPath: (keyPath as NSString).expandingTildeInPath) {
            alertMessage = "\(item.name): the credential's private key \(keyPath) does not exist. ssh will skip it and can only try a password."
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

extension CommandError: @retroactive LocalizedError {
    public var errorDescription: String? { description }
}
