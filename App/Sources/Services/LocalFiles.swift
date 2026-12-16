import AppKit
import Foundation
import MeiConnectCore
import Observation

/// What a side of the files tab can do, on the server or on this Mac.
@MainActor
protocol FilePane: AnyObject {
    var title: String { get }
    var path: String { get }
    var entries: [SFTPEntry] { get }
    var visibleEntries: [SFTPEntry] { get }
    var isLoading: Bool { get }
    var listError: String? { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    var showsHidden: Bool { get set }
    /// False while the server is not connected.
    var isReady: Bool { get }
    func open(_ path: String)
    func open(typed: String)
    func goBack()
    func goForward()
    func goUp()
    func goHome()
    func refresh()
    func makeFolder(named name: String)
    func rename(_ entry: SFTPEntry, to name: String)
    func delete(_ entries: [SFTPEntry])
}

extension FileSession: FilePane {
    var isReady: Bool { state == .connected }
}

/// The Mac side of a files tab.
@MainActor
@Observable
final class LocalFiles: FilePane {
    let title = "This Mac"
    private(set) var path = ""
    private(set) var entries: [SFTPEntry] = []
    private(set) var isLoading = false
    private(set) var listError: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    var showsHidden = UserDefaults.standard.bool(forKey: "filesShowHiddenLocal") {
        didSet { UserDefaults.standard.set(showsHidden, forKey: "filesShowHiddenLocal") }
    }
    var isReady: Bool { true }
    var visibleEntries: [SFTPEntry] { showsHidden ? entries : entries.filter { !$0.isHidden } }
    @ObservationIgnored weak var window: NSWindow?

    @ObservationIgnored private let itemID: String?
    @ObservationIgnored private var backStack: [String] = []
    @ObservationIgnored private var forwardStack: [String] = []
    private static let foldersKey = "filesLocalFolders"

    /// - Parameter itemID: the connection whose last folder is remembered.
    init(rememberingFor itemID: String?) {
        self.itemID = itemID
        let remembered = itemID.flatMap { (UserDefaults.standard.dictionary(forKey: Self.foldersKey) as? [String: String])?[$0] }
        var isFolder: ObjCBool = false
        if let remembered, FileManager.default.fileExists(atPath: remembered, isDirectory: &isFolder), isFolder.boolValue {
            load(remembered)
        } else {
            load(Self.downloads.path)
        }
    }

    static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    func open(_ path: String) {
        guard path != self.path else { return refresh() }
        backStack.append(self.path)
        forwardStack.removeAll()
        load(path)
    }

    func open(typed: String) {
        var text = (typed.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard !text.isEmpty else { return }
        if !text.hasPrefix("/") { text = SFTPClient.join(path, text) }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: text, isDirectory: &isFolder), isFolder.boolValue else {
            return show(message: "There is no folder “\(typed)” on this Mac.")
        }
        open(URL(fileURLWithPath: text).standardizedFileURL.path)
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(path)
        load(previous)
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(path)
        load(next)
    }

    func goUp() {
        guard path != "/" else { return }
        open(SFTPClient.parent(of: path))
    }

    func goHome() { open(FileManager.default.homeDirectoryForCurrentUser.path) }

    func refresh() { load(path) }

    private func load(_ path: String) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path, isDirectory: true),
                                                                   includingPropertiesForKeys: keys)
            entries = urls.map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.uint32Value
                let isFolder = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return SFTPEntry(name: url.lastPathComponent, path: url.path,
                                 size: values?.fileSize.map(UInt64.init), modified: values?.contentModificationDate,
                                 permissions: mode.map { ($0 & 0o7777) | (isFolder == true ? 0o040000 : 0o100000) },
                                 isDirectory: isFolder == true, isLink: values?.isSymbolicLink == true)
            }
            listError = nil
        } catch {
            entries = []
            listError = error.localizedDescription
        }
        self.path = path
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
        if let itemID, listError == nil {
            var folders = UserDefaults.standard.dictionary(forKey: Self.foldersKey) as? [String: String] ?? [:]
            folders[itemID] = path
            UserDefaults.standard.set(folders, forKey: Self.foldersKey)
        }
    }

    // MARK: - Changing things

    func makeFolder(named name: String) {
        guard let target = child(name) else { return }
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } catch {
            show(message: "Could not create the folder “\(name)”.\n\n\(error.localizedDescription)")
        }
        refresh()
    }

    func rename(_ entry: SFTPEntry, to name: String) {
        guard name != entry.name, let target = child(name, in: SFTPClient.parent(of: entry.path)) else { return }
        if FileManager.default.fileExists(atPath: target.path) { return show(message: "“\(name)” already exists here.") }
        do {
            try FileManager.default.moveItem(at: URL(fileURLWithPath: entry.path), to: target)
        } catch {
            show(message: "Could not rename “\(entry.name)”.\n\n\(error.localizedDescription)")
        }
        refresh()
    }

    /// Into the Trash, so it can be put back.
    func delete(_ list: [SFTPEntry]) {
        for entry in list {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: entry.path), resultingItemURL: nil)
            } catch {
                show(message: "Could not move “\(entry.name)” to the Trash.\n\n\(error.localizedDescription)")
                break
            }
        }
        refresh()
    }

    func showInFinder(_ list: [SFTPEntry]) {
        NSWorkspace.shared.activateFileViewerSelecting(list.isEmpty ? [url] : list.map { URL(fileURLWithPath: $0.path) })
    }

    func openFile(_ entry: SFTPEntry) {
        NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }

    private func child(_ name: String, in folder: String? = nil) -> URL? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            show(message: "“\(name)” cannot be used as a name.")
            return nil
        }
        return URL(fileURLWithPath: SFTPClient.join(folder ?? path, name))
    }

    private func show(message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if let window, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
