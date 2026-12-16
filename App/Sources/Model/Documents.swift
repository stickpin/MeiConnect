import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import MeiConnectCore

/// A document open in the sidebar, with the file it was loaded from.
struct OpenDocument: Identifiable, Hashable {
    var url: URL
    var document: MeiDocument
    /// The document as it is in the file; nil before the first save.
    var saved: MeiDocument?
    /// Has changes that are not in the file yet. Undoing them by hand clears it again.
    var isEdited: Bool { document != saved }
    /// Set when the file is encrypted.
    var key: DocumentKey?
    /// The file as last read or written, to notice when something else changed it.
    var fileHash: Data?
    /// Keychain items of removed passwords, deleted once the file no longer refers to them.
    var removedSecrets: [String] = []
    var id: String { document.id }
}

/// A file that belongs in the sidebar but cannot be shown: it is locked, or could not be read.
struct ClosedDocument: Identifiable, Hashable {
    enum Reason: Hashable {
        case locked
        case unreadable(String)
    }
    var url: URL
    var reason: Reason
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var isLocked: Bool { reason == .locked }
}

struct DocumentMessage: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension AppModel {
    static let openDocumentsKey = "openDocuments"
    static let recentDocumentsKey = "recentDocuments"
    static let autoSaveKey = "autoSave"

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("MeiConnect", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// The document that File menu commands act on: the selected one, or the first.
    var currentDocument: OpenDocument? {
        selection.flatMap { document(id: $0.documentID) } ?? documents.first
    }

    // MARK: - Opening

    /// Opens the files of the last time, or the first document ever.
    func restoreDocuments() {
        if let paths = UserDefaults.standard.stringArray(forKey: Self.openDocumentsKey) {
            documentOrder = paths
            paths.forEach { load(URL(fileURLWithPath: $0)) }
            unlockQueue = closedDocuments.filter(\.isLocked).map(\.id)
            return
        }
        let url = Self.supportDirectory.appendingPathComponent("My connections.\(MeiDocument.fileExtension)")
        if FileManager.default.fileExists(atPath: url.path) {
            load(url)
            if documents.isEmpty, case .unreadable? = closedDocuments.first?.reason {
                alertMessage = "MeiConnect could not read \(url.lastPathComponent). The file was left untouched."
            }
            unlockQueue = closedDocuments.filter(\.isLocked).map(\.id)
        } else {
            let doc = MeiDocument.sample()
            documents.append(OpenDocument(url: url, document: doc))
            save(doc.id)
        }
        listDocument(url)
    }

    /// Reads a file into the sidebar, as an open, a locked or an unreadable document.
    private func load(_ url: URL) {
        closedDocuments.removeAll { $0.id == url.path }
        do {
            let data = try Data(contentsOf: url)
            if EncryptedFile.isEncrypted(data) {
                closedDocuments.append(ClosedDocument(url: url, reason: .locked))
            } else {
                let document = try MeiDocument.decode(data)
                try show(OpenDocument(url: url, document: document, saved: document, fileHash: Self.hash(data)))
            }
        } catch {
            closedDocuments.append(ClosedDocument(url: url, reason: .unreadable(Self.message(for: error))))
        }
    }

    private static func message(for error: Error) -> String {
        (error as? DocumentError)?.description ?? error.localizedDescription
    }

    private func show(_ open: OpenDocument) throws {
        if let other = document(id: open.id) {
            throw DocumentMessage("This is a copy of “\(other.document.name)”, which is already open from \(other.url.path). Close that one first.")
        }
        documents.append(open)
        sortDocuments()
        // Once: AWS SSM connections that kept their instance in Host.
        var document = open.document
        if document.copySSMHostsToTargets() > 0 { mutate(open.id) { $0 = document } }
    }

    /// Opens a file the user chose.
    func open(url: URL) {
        let url = url.standardizedFileURL
        if let open = documents.first(where: { $0.url.path == url.path }) {
            selectionTag = NodeRef(documentID: open.id, itemID: nil).tag
            return
        }
        load(url)
        if let closed = closedDocuments.first(where: { $0.id == url.path }) {
            if case .unreadable(let reason) = closed.reason {
                // A file that was listed before stays listed, so it can be tried again.
                if !documentOrder.contains(url.path) { closedDocuments.removeAll { $0.id == url.path } }
                alertMessage = "Could not open \(url.lastPathComponent): \(reason)"
                return
            }
            editor = .unlock(closed)
        }
        listDocument(url)
    }

    func newDocument(at url: URL, content: MeiDocument? = nil) {
        let url = url.standardizedFileURL
        guard !isListed(url) else {
            alertMessage = "\(url.lastPathComponent) is already in the list. Close it first, or choose another name."
            return
        }
        var doc = content ?? MeiDocument(name: "")
        doc.name = url.deletingPathExtension().lastPathComponent
        documents.append(OpenDocument(url: url, document: doc))
        guard save(doc.id) else {
            documents.removeAll { $0.id == doc.id }
            return
        }
        listDocument(url)
        selectionTag = NodeRef(documentID: doc.id, itemID: nil).tag
    }

    private func isListed(_ url: URL) -> Bool {
        documents.contains { $0.url.path == url.path } || closedDocuments.contains { $0.id == url.path }
    }

    private func listDocument(_ url: URL) {
        if !documentOrder.contains(url.path) { documentOrder.append(url.path) }
        recentDocuments = Array(([url.path] + recentDocuments.filter { $0 != url.path }).prefix(10))
        sortDocuments()
    }

    private func sortDocuments() {
        func place(_ url: URL) -> Int { documentOrder.firstIndex(of: url.path) ?? .max }
        documents.sort { place($0.url) < place($1.url) }
        closedDocuments.sort { place($0.url) < place($1.url) }
    }

    // MARK: - Closing

    /// Closes a document, after asking about unsaved changes. Its file stays where it is.
    func close(documentID: String) {
        guard let open = document(id: documentID), settleChanges(of: open) else { return }
        forget(open)
        documentOrder.removeAll { $0 == open.url.path }
    }

    func removeFromList(_ closed: ClosedDocument) {
        closedDocuments.removeAll { $0.id == closed.id }
        documentOrder.removeAll { $0 == closed.id }
    }

    private func forget(_ open: OpenDocument) {
        documents.removeAll { $0.id == open.id }
        if selection?.documentID == open.id { selectionTag = nil }
    }

    /// Asks whether to save unsaved changes. False when the user wants to go back.
    private func settleChanges(of open: OpenDocument) -> Bool {
        guard open.isEdited else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes to “\(open.document.name)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(open.id)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Before quitting. False when the user wants to go back.
    func settleAllChanges() -> Bool {
        documents.filter(\.isEdited).allSatisfy(settleChanges)
    }

    // MARK: - Saving

    /// Applies a change to a document, and saves it straight away when Auto-save is on.
    /// Passwords that the change takes out of the document leave the Keychain once it is saved.
    /// - Parameter removedSecrets: further Keychain items that are no longer needed.
    /// - Returns: false when it had to be saved and could not be.
    @discardableResult
    func mutate(_ documentID: String, removedSecrets: [String] = [], saves: Bool = true, _ change: (inout MeiDocument) -> Void) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return false }
        let before = Set(documents[index].document.secretRefs)
        change(&documents[index].document)
        documents[index].document.dropUnusedSecrets()
        documents[index].removedSecrets += before.subtracting(documents[index].document.secretRefs) + removedSecrets
        if !documents[index].isEdited {
            deleteRemovedSecrets(at: index)
        } else if autoSave, saves {
            return save(documentID)
        }
        return true
    }

    /// Applies a change that comes with new passwords. They go into the document or the Keychain,
    /// whichever it uses.
    /// - Parameter secrets: passwords by the names that the changed document has for them.
    @discardableResult
    func mutate(_ documentID: String, storing secrets: [String: String], removedSecrets: [String] = [],
                _ change: (inout MeiDocument) -> Void) throws -> Bool {
        let inFile = document(id: documentID)?.document.keepsSecrets == true
        if !inFile { try secrets.forEach { try Keychain.save($1, account: $0) } }
        return mutate(documentID, removedSecrets: removedSecrets) { doc in
            change(&doc)
            if inFile { doc.secrets.merge(secrets) { $1 } }
        }
    }

    @discardableResult
    func save(_ documentID: String) -> Bool {
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return false }
        let open = documents[index]
        if let known = open.fileHash, let data = try? Data(contentsOf: open.url), Self.hash(data) != known {
            switch askAboutChangedFile(open) {
            case .alertFirstButtonReturn: break
            case .alertThirdButtonReturn:
                forget(open)
                self.open(url: open.url)
                return false
            default: return false
            }
        }
        do {
            let data: Data
            if let key = open.key {
                data = try EncryptedFile.seal(open.document, with: key)
            } else if open.document.secrets.isEmpty, !open.document.keepsSecrets {
                data = try open.document.encoded()
            } else {
                throw DocumentMessage("It holds passwords, so it needs a password itself.")
            }
            try data.write(to: open.url, options: .atomic)
            documents[index].fileHash = Self.hash(data)
            documents[index].saved = open.document
            deleteRemovedSecrets(at: index)
            return true
        } catch {
            alertMessage = "Could not save \(open.url.lastPathComponent): \(error.localizedDescription)"
            return false
        }
    }

    /// Deletes the Keychain items of removed passwords, except those in use again since or in another open document.
    private func deleteRemovedSecrets(at index: Int) {
        guard !documents[index].removedSecrets.isEmpty else { return }
        let used = Set(documents.flatMap(\.document.secretRefs))
        documents[index].removedSecrets.filter { !used.contains($0) }.forEach(Keychain.delete(account:))
        documents[index].removedSecrets = []
    }

    private func askAboutChangedFile(_ open: OpenDocument) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = "“\(open.url.lastPathComponent)” was changed by something else."
        alert.informativeText = "Another app or another Mac wrote to this file after MeiConnect opened it. Saving replaces those changes; opening the file again loses yours."
        alert.addButton(withTitle: "Save Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open Again")
        return alert.runModal()
    }

    /// Continues the document in another file. The old file stays as it was last saved.
    @discardableResult
    func save(_ documentID: String, as url: URL) -> Bool {
        let url = url.standardizedFileURL
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return false }
        let old = documents[index]
        if old.url.path == url.path { return save(documentID) }
        guard !isListed(url) else {
            alertMessage = "\(url.lastPathComponent) is already in the list. Close it first, or choose another name."
            return false
        }
        documents[index].url = url
        documents[index].fileHash = nil
        // The old file still refers to these.
        documents[index].removedSecrets = []
        guard save(documentID) else {
            if let index = documents.firstIndex(where: { $0.id == documentID }) { documents[index] = old }
            return false
        }
        if let place = documentOrder.firstIndex(of: old.url.path) { documentOrder[place] = url.path }
        listDocument(url)
        return true
    }

    // MARK: - Encryption

    /// Asks for the password of the next locked document after launch.
    func askForNextUnlock() {
        while editor == nil, !unlockQueue.isEmpty {
            let id = unlockQueue.removeFirst()
            if let closed = closedDocuments.first(where: { $0.id == id && $0.isLocked }) { editor = .unlock(closed) }
        }
    }

    @MainActor
    func unlock(_ closed: ClosedDocument, password: String, useTouchID: Bool) async throws {
        let data = try Data(contentsOf: closed.url)
        let derivation = try EncryptedFile.derivation(of: data)
        let key = try await Task.detached { try DocumentKey(password: password, derivation: derivation) }.value
        try finishUnlock(closed, data: data, key: key)
        setTouchID(useTouchID, for: key)
    }

    @MainActor
    func unlockWithTouchID(_ closed: ClosedDocument, context: LAContext) async throws {
        let data = try Data(contentsOf: closed.url)
        let derivation = try EncryptedFile.derivation(of: data)
        context.localizedReason = "unlock “\(closed.name)”"
        let key = try await Task.detached { try TouchID.read(derivation, context: context) }.value
        try finishUnlock(closed, data: data, key: key)
    }

    private func finishUnlock(_ closed: ClosedDocument, data: Data, key: DocumentKey) throws {
        let document = try MeiDocument.decode(EncryptedFile.open(data, with: key))
        try show(OpenDocument(url: closed.url, document: document, saved: document, key: key, fileHash: Self.hash(data)))
        closedDocuments.removeAll { $0.id == closed.id }
    }

    /// Whether a file has a key behind Touch ID on this Mac.
    func hasTouchIDKey(_ closed: ClosedDocument) -> Bool {
        guard let data = try? Data(contentsOf: closed.url), let derivation = try? EncryptedFile.derivation(of: data) else { return false }
        return TouchID.isAvailable && TouchID.hasKey(for: derivation)
    }

    func setTouchID(_ on: Bool, for key: DocumentKey) {
        guard on else { return TouchID.delete(key.derivation) }
        do {
            try TouchID.save(key)
        } catch {
            alertMessage = "Touch ID could not be turned on: \(error.localizedDescription)"
        }
    }

    /// Checks the password of an open, encrypted document.
    @MainActor
    func checkPassword(_ password: String, documentID: String) async throws {
        guard let key = document(id: documentID)?.key else { return }
        let typed = try await Task.detached { try DocumentKey(password: password, derivation: key.derivation) }.value
        if typed != key { throw EncryptedFileError.wrongPassword }
    }

    /// Moves every password of a document from the Keychain into its file, or back.
    /// The file is written straight away, also when Auto-save is off.
    @MainActor
    func setKeepsSecrets(_ on: Bool, documentID: String) async throws {
        guard let open = document(id: documentID), open.document.keepsSecrets != on else { return }
        let refs = Set(open.document.secretRefs)
        if on {
            guard open.key != nil else { throw DocumentMessage("The file needs a password first.") }
            // macOS may ask for permission here, so not on the main thread.
            let found = try await Task.detached { () -> [String: String] in
                var found: [String: String] = [:]
                for ref in refs {
                    do {
                        found[ref] = try Keychain.read(account: ref)
                    } catch Keychain.KeychainError.status(errSecItemNotFound) {
                        continue // Never typed on this Mac.
                    }
                }
                return found
            }.value
            try replaceAndSave(documentID) { doc in
                doc.secrets.merge(found) { mine, _ in mine }
                doc.keepsSecrets = true
            }
            // Only once the file can be read back with all of them.
            guard let now = document(id: documentID), let key = now.key,
                  let written = try? MeiDocument.decode(EncryptedFile.open(Data(contentsOf: now.url), with: key)),
                  found.keys.allSatisfy({ written.secrets[$0] != nil }) else { return }
            let others = Set(documents.filter { $0.id != documentID }.flatMap(\.document.secretRefs))
            found.keys.filter { !others.contains($0) }.forEach(Keychain.delete(account:))
        } else {
            try open.document.secrets.forEach { try Keychain.save($1, account: $0) }
            try replaceAndSave(documentID) { doc in
                doc.secrets = [:]
                doc.keepsSecrets = false
            }
        }
    }

    /// Changes and saves a document, or leaves it as it was.
    private func replaceAndSave(_ documentID: String, _ change: (inout MeiDocument) -> Void) throws {
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return }
        let old = documents[index].document
        change(&documents[index].document)
        guard save(documentID) else {
            if let index = documents.firstIndex(where: { $0.id == documentID }) { documents[index].document = old }
            let reason = alertMessage ?? "The file was not saved."
            alertMessage = nil
            throw DocumentMessage(reason)
        }
    }

    /// Encrypts the file with a new password, or stores it readable again when `password` is nil.
    /// Passwords inside the file then go to the Keychain first.
    /// The file is written straight away, also when Auto-save is off.
    @MainActor
    func setPassword(_ password: String?, documentID: String, useTouchID: Bool) async throws {
        if password == nil { try await setKeepsSecrets(false, documentID: documentID) }
        var key: DocumentKey?
        if let password { key = try await Task.detached { try DocumentKey(newPassword: password) }.value }
        guard let index = documents.firstIndex(where: { $0.id == documentID }) else { return }
        let old = documents[index].key
        documents[index].key = key
        guard save(documentID) else {
            if let index = documents.firstIndex(where: { $0.id == documentID }) { documents[index].key = old }
            let reason = alertMessage ?? "The file was not saved."
            alertMessage = nil
            throw DocumentMessage(reason)
        }
        if let old { TouchID.delete(old.derivation) }
        if let key { setTouchID(useTouchID, for: key) }
    }

    /// Takes an encrypted document out of memory until its password is given again.
    func lock(documentID: String) {
        guard let open = document(id: documentID), open.key != nil, settleChanges(of: open) else { return }
        forget(open)
        closedDocuments.append(ClosedDocument(url: open.url, reason: .locked))
        sortDocuments()
    }
}
