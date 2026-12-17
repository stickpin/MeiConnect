import AppKit
import Foundation
import MeiConnectCore
import Observation

/// What to do when a file being copied already exists where it goes.
enum ConflictChoice {
    case replace, keepBoth, skip, stop
}

/// What the overwrite question shows about each of the two files.
struct FileFacts {
    var size: Int64?
    var modified: Date?
    var isFolder = false

    var text: String {
        var parts: [String] = []
        if isFolder { parts.append("folder") } else if let size { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        if let modified { parts.append(modified.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }

    static func local(_ url: URL) -> FileFacts {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
        return FileFacts(size: values?.fileSize.map(Int64.init), modified: values?.contentModificationDate,
                         isFolder: values?.isDirectory == true)
    }
}

/// One copy shown in the transfer list: a file or a folder with everything in it.
@Observable
final class FileTransfer: Identifiable {
    enum Direction { case upload, download }
    enum State: Equatable {
        case waiting, running, done, skipped, cancelled
        case failed(String)
    }

    let id = UUID()
    let name: String
    let direction: Direction
    /// Where it goes, as shown: a server folder or a folder on this Mac.
    let destination: String
    var state: State = .waiting {
        didSet {
            if state == .running, started == nil { started = .now }
            if isFinished, finished == nil { finished = .now }
        }
    }
    /// When copying began and when it ended, for the times in the list.
    private(set) var started: Date?
    private(set) var finished: Date?
    /// Bytes in all, once known.
    var total: Int64 = 0
    /// Items inside a folder that could not be copied; the others still are.
    var problems: [Problem] = []
    /// Files copied, for the summary of a folder.
    var copiedFiles = 0

    struct Problem: Identifiable {
        let id = UUID()
        /// Where it should have gone.
        let path: String
        let message: String
    }
    /// Shared with the copying code, which runs off the main thread.
    @ObservationIgnored let progress = TransferProgress()

    init(name: String, direction: Direction, destination: String) {
        self.name = name
        self.direction = direction
        self.destination = destination
    }

    var isFinished: Bool {
        switch state {
        case .waiting, .running: return false
        default: return true
        }
    }

    func cancel() {
        progress.cancel()
        if state == .waiting { state = .cancelled }
    }
}

/// Bytes copied so far, and whether to stop, for code on any thread.
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var stopped = false

    var done: Int64 { lock.withLock { bytes } }
    var isCancelled: Bool { lock.withLock { stopped } }
    func add(_ count: Int) { lock.withLock { bytes += Int64(count) } }
    func cancel() { lock.withLock { stopped = true } }
}

/// A file browser's connection to one server: the `ssh -s … sftp` process, the folder on
/// show, and the copies on their way.
@MainActor
@Observable
final class FileSession {
    enum State: Equatable {
        case connecting, connected
        case failed(String)
    }

    let title: String
    private(set) var state: State = .connecting
    private(set) var path = ""
    private(set) var home = ""
    private(set) var entries: [SFTPEntry] = []
    private(set) var isLoading = false
    /// Why the folder could not be shown.
    private(set) var listError: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    var showsHidden = UserDefaults.standard.bool(forKey: "filesShowHidden") {
        didSet { UserDefaults.standard.set(showsHidden, forKey: "filesShowHidden") }
    }
    private(set) var transfers: [FileTransfer] = []
    /// What ssh printed: the reason when connecting fails.
    private(set) var log = ""
    /// Called when the connection starts or ends, for the tab's connected mark.
    @ObservationIgnored var onStateChange: ((Bool) -> Void)?
    /// The window for questions, so that they appear as sheets.
    @ObservationIgnored weak var window: NSWindow?

    @ObservationIgnored private let command: TerminalCommand
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var client: SFTPClient?
    @ObservationIgnored private var backStack: [String] = []
    @ObservationIgnored private var forwardStack: [String] = []
    /// Copies run one after another.
    @ObservationIgnored private var queueTail: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    var isRunning: Bool { state == .connected || state == .connecting }
    var visibleEntries: [SFTPEntry] { showsHidden ? entries : entries.filter { !$0.isHidden } }

    /// Where to start instead of the home folder, such as the folder the terminal is in.
    @ObservationIgnored private let startPath: String?

    init(title: String, command: TerminalCommand, startPath: String? = nil) {
        self.title = title
        self.command = command
        self.startPath = startPath
    }

    // MARK: - Connection

    func start() {
        stop()
        generation += 1
        let current = generation
        state = .connecting
        log = ""
        listError = nil
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command.executable] + command.arguments
        process.environment = command.processEnvironment(base: ProcessInfo.processInfo.environment)
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return handle.readabilityHandler = nil }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.appendLog(text) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.ended(generation: current) }
        }
        do {
            try process.run()
        } catch {
            state = .failed("Could not start \(command.executable): \(error.localizedDescription)")
            return
        }
        self.process = process
        let client = SFTPClient(reading: output.fileHandleForReading, writing: input.fileHandleForWriting)
        self.client = client
        onStateChange?(true)
        Task {
            do {
                try await client.start()
                let home = try await client.realPath(".")
                guard current == generation else { return }
                self.home = home
                state = .connected
                if let startPath, startPath != home, (try? await client.list(startPath)) != nil {
                    await load(startPath)
                } else {
                    await load(home)
                }
            } catch {
                guard current == generation else { return }
                // ssh's own words say more than "the connection ended".
                try? await Task.sleep(for: .milliseconds(300))
                fail(error)
            }
        }
    }

    func stop() {
        generation += 1
        transfers.filter { !$0.isFinished }.forEach { $0.cancel() }
        if let process, process.isRunning { process.terminate() }
        process = nil
        client = nil
        if state != .connecting || !log.isEmpty { state = .failed("Disconnected.") }
        onStateChange?(false)
    }

    private func ended(generation: Int) {
        guard generation == self.generation else { return }
        process = nil
        client = nil
        fail(nil)
        onStateChange?(false)
    }

    private func fail(_ error: Error?) {
        let said = log.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
        var message = state == .connected ? "The connection ended." : "Could not connect."
        if said.contains(where: { $0.contains("subsystem request failed") }) {
            message = "The server does not offer SFTP."
        }
        if !said.isEmpty { message += "\n\n" + said.suffix(8).joined(separator: "\n") }
        if said.isEmpty, let error, (error as? SFTPError)?.code != SFTPError.connectionLost {
            message += "\n\n" + error.localizedDescription
        }
        state = .failed(message)
    }

    private func appendLog(_ text: String) {
        log += text
        if log.count > 20_000 { log = String(log.suffix(10_000)) }
    }

    // MARK: - Folders

    func open(_ path: String) {
        guard path != self.path else { return refresh() }
        if !self.path.isEmpty { backStack.append(self.path) }
        forwardStack.removeAll()
        Task { await load(path) }
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(path)
        Task { await load(previous) }
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(path)
        Task { await load(next) }
    }

    func goUp() {
        guard path != "/" else { return }
        open(SFTPClient.parent(of: path))
    }

    func goHome() { open(home) }

    func refresh() {
        Task { await load(path) }
    }

    /// Opens a typed path; "~" is the home folder.
    func open(typed: String) {
        var text = typed.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        if text == "~" { text = home } else if text.hasPrefix("~/") { text = SFTPClient.join(home, String(text.dropFirst(2))) }
        if !text.hasPrefix("/") { text = SFTPClient.join(path, text) }
        guard let client else { return }
        Task {
            do {
                open(try await client.realPath(text))
            } catch {
                show(error, doing: "open “\(typed)”")
            }
        }
    }

    private func load(_ path: String) async {
        guard let client else { return }
        isLoading = true
        defer {
            isLoading = false
            canGoBack = !backStack.isEmpty
            canGoForward = !forwardStack.isEmpty
        }
        do {
            let list = try await client.list(path)
            self.path = path
            entries = list
            listError = nil
        } catch {
            if self.path.isEmpty || self.path == path {
                self.path = path
                entries = []
                listError = error.localizedDescription
            } else {
                show(error, doing: "open \(path)")
            }
        }
    }

    // MARK: - Changing things

    func makeFolder(named name: String) {
        guard let client, let full = childPath(name) else { return }
        Task {
            do {
                try await client.makeDirectory(full)
                await load(path)
            } catch {
                show(error, doing: "create the folder “\(name)”")
            }
        }
    }

    func rename(_ entry: SFTPEntry, to name: String) {
        guard let client, name != entry.name, let full = childPath(name, in: SFTPClient.parent(of: entry.path)) else { return }
        Task {
            do {
                if try await client.existing(full) != nil {
                    return show(message: "“\(name)” already exists here.")
                }
                try await client.rename(entry.path, to: full)
                await load(path)
            } catch {
                show(error, doing: "rename “\(entry.name)”")
            }
        }
    }

    func delete(_ list: [SFTPEntry]) {
        guard let client else { return }
        Task {
            for entry in list {
                do {
                    if entry.isDirectory, !entry.isLink {
                        try await client.removeTree(entry.path)
                    } else {
                        try await client.removeFile(entry.path)
                    }
                } catch {
                    show(error, doing: "delete “\(entry.name)”")
                    break
                }
            }
            await load(path)
        }
    }

    private func childPath(_ name: String, in folder: String? = nil) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
            show(message: "“\(name)” cannot be used as a name.")
            return nil
        }
        return SFTPClient.join(folder ?? path, name)
    }

    // MARK: - Copying

    /// Copies files and folders from this Mac into a server folder.
    func upload(_ urls: [URL], to folder: String? = nil) {
        let folder = folder ?? path
        let batch = Batch(mayHaveMore: urls.count > 1 || urls.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        for url in urls {
            let transfer = FileTransfer(name: url.lastPathComponent, direction: .upload, destination: folder)
            transfer.total = Self.localSize(url)
            enqueue(transfer, batch: batch) { session, client in
                try await session.upload(url, into: folder, client: client, transfer: transfer, batch: batch)
                if folder == session.path { await session.load(session.path) }
            }
        }
    }

    /// Copies server files and folders into a folder on this Mac.
    /// - Parameter finished: called once for each entry, with nil or what went wrong.
    func download(_ list: [SFTPEntry], to folder: URL, finished: ((Error?) -> Void)? = nil) {
        let batch = Batch(mayHaveMore: list.count > 1 || list.contains(where: \.isDirectory))
        for entry in list {
            let transfer = FileTransfer(name: entry.name, direction: .download, destination: folder.path)
            transfer.total = Int64(entry.isDirectory ? 0 : entry.size ?? 0)
            enqueue(transfer, batch: batch, finished: finished) { session, client in
                if entry.isDirectory { transfer.total = try await session.remoteSize(entry.path, client: client) }
                try await session.download(entry, into: folder, client: client, transfer: transfer, batch: batch)
            }
        }
    }

    private static func problemSummary(_ transfer: FileTransfer) -> String {
        let failed = transfer.problems.count
        return "\(transfer.copiedFiles) copied, \(failed) failed"
    }

    /// Copies one item inside a folder. When it fails, asks whether to try again, skip it or stop;
    /// a skipped item is noted with its path for the list at the end.
    private func tolerant(_ path: String, transfer: FileTransfer, batch: Batch, _ work: () async throws -> Void) async throws {
        while true {
            do {
                return try await work()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let message = error.localizedDescription
                if batch.isStopped { throw CancellationError() }
                if !batch.skipsErrors {
                    let (answer, skipAll) = await askError(path: path, message: message, isUpload: transfer.direction == .upload)
                    if answer == .retry { continue }
                    if answer == .stop {
                        transfer.problems.append(.init(path: path, message: message))
                        batch.isStopped = true
                        throw CancellationError()
                    }
                    if skipAll { batch.skipsErrors = true }
                }
                transfer.problems.append(.init(path: path, message: message))
                return
            }
        }
    }

    private enum ErrorAnswer { case retry, skip, stop }

    private func askError(path: String, message: String, isUpload: Bool) async -> (ErrorAnswer, Bool) {
        let alert = NSAlert()
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        alert.messageText = "“\(name)” could not be copied"
        // sftp-server answers "Failure" for anything it has no code for, such as a program that is running.
        let reason = message.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) == "Failure"
            ? "The server refused without saying why (“Failure”). Often the file is in use by a running program, or you may not change it."
            : message
        alert.informativeText = "\(reason)\n\n\(isUpload ? "On the server" : "On this Mac"): \(path)\nCopying into: \(folder)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Stop Copying")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Skip all further errors in this copy"
        alert.suppressionButton?.state = .off
        let response: NSApplication.ModalResponse
        if let window, window.attachedSheet == nil {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else {
            response = alert.runModal()
        }
        switch response {
        case .alertFirstButtonReturn: return (.skip, alert.suppressionButton?.state == .on)
        case .alertSecondButtonReturn: return (.retry, false)
        default: return (.stop, false)
        }
    }

    func clearFinishedTransfers() {
        transfers.removeAll(where: \.isFinished)
    }

    /// One drop or one copy command: "Do this for all remaining files" and Stop Copying last until it is done.
    private final class Batch {
        /// Whether more than one file may be asked about.
        let mayHaveMore: Bool
        var standing: ConflictChoice?
        var isStopped = false
        /// "Skip all further errors" was chosen.
        var skipsErrors = false

        init(mayHaveMore: Bool) { self.mayHaveMore = mayHaveMore }
    }

    private func enqueue(_ transfer: FileTransfer, batch: Batch, finished: ((Error?) -> Void)? = nil,
                         _ work: @escaping (FileSession, SFTPClient) async throws -> Void) {
        transfers.append(transfer)
        let previous = queueTail
        queueTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            if batch.isStopped, transfer.state == .waiting { transfer.state = .cancelled }
            guard transfer.state == .waiting else { return finished?(CancellationError()) ?? () }
            guard let client = self.client else {
                transfer.state = .failed("Not connected.")
                finished?(SFTPError(code: SFTPError.connectionLost, message: "Not connected."))
                return
            }
            transfer.state = .running
            do {
                try await work(self, client)
                if transfer.state == .running {
                    transfer.state = transfer.problems.isEmpty ? .done : .failed(Self.problemSummary(transfer))
                }
                finished?(nil)
            } catch is CancellationError {
                transfer.state = .cancelled
                finished?(CancellationError())
            } catch {
                transfer.state = .failed(error.localizedDescription)
                finished?(error)
            }
        }
    }

    private func upload(_ url: URL, into folder: String, client: SFTPClient, transfer: FileTransfer, batch: Batch) async throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey])
        var target = SFTPClient.join(folder, url.lastPathComponent)
        let existing = try await client.existing(target)
        if values.isDirectory == true {
            // Folders merge; only files inside are asked about.
            if let existing, !existing.isDirectory {
                switch try await choose(for: url.lastPathComponent, in: folder, batch: batch, isUpload: true,
                                        there: FileFacts(size: existing.size.map(Int64.init), modified: existing.modified),
                                        incoming: .local(url)) {
                case .skip: return skipped(transfer)
                case .keepBoth: target = try await freeRemoteName(url.lastPathComponent, in: folder, client: client)
                default: try await client.removeFile(target)
                }
            }
            if try await client.existing(target) == nil { try await client.makeDirectory(target) }
            let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if transfer.progress.isCancelled { throw CancellationError() }
                try await tolerant(SFTPClient.join(target, child.lastPathComponent), transfer: transfer, batch: batch) {
                    try await upload(child, into: target, client: client, transfer: transfer, batch: batch)
                }
            }
            return
        }
        if let existing {
            if existing.isDirectory {
                throw SFTPError(code: 4, message: "A folder named “\(url.lastPathComponent)” already exists in \(folder).")
            }
            switch try await choose(for: url.lastPathComponent, in: folder, batch: batch, isUpload: true,
                                    there: FileFacts(size: existing.size.map(Int64.init), modified: existing.modified),
                                    incoming: .local(url)) {
            case .skip: return skipped(transfer)
            case .keepBoth: target = try await freeRemoteName(url.lastPathComponent, in: folder, client: client)
            default: break
            }
        }
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
        let progress = transfer.progress
        do {
            try await client.upload(url, to: target, permissions: mode, progress: { progress.add($0) },
                                    isCancelled: { progress.isCancelled })
            transfer.copiedFiles += 1
        } catch {
            // A half-copied new file is useless; a replaced one is gone either way.
            if existing == nil { try? await client.removeFile(target) }
            throw error
        }
    }

    private func download(_ entry: SFTPEntry, into folder: URL, client: SFTPClient, transfer: FileTransfer, batch: Batch) async throws {
        let files = FileManager.default
        var target = folder.appendingPathComponent(entry.name)
        var isFolder: ObjCBool = false
        let exists = files.fileExists(atPath: target.path, isDirectory: &isFolder)
        if entry.isDirectory {
            if exists, !isFolder.boolValue {
                switch try await choose(for: entry.name, in: folder.path, batch: batch, isUpload: false,
                                        there: .local(target), incoming: FileFacts(modified: entry.modified, isFolder: true)) {
                case .skip: return skipped(transfer)
                case .keepBoth: target = Self.freeLocalName(entry.name, in: folder)
                default: try files.removeItem(at: target)
                }
            }
            try files.createDirectory(at: target, withIntermediateDirectories: true)
            for child in try await client.list(entry.path).sorted(by: { $0.name < $1.name }) {
                if transfer.progress.isCancelled { throw CancellationError() }
                try await tolerant(child.path, transfer: transfer, batch: batch) {
                    try await download(child, into: target, client: client, transfer: transfer, batch: batch)
                }
            }
            return
        }
        if exists {
            if isFolder.boolValue {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey:
                    "A folder named “\(entry.name)” already exists in \(folder.path)."])
            }
            switch try await choose(for: entry.name, in: folder.path, batch: batch, isUpload: false,
                                    there: .local(target), incoming: FileFacts(size: entry.size.map(Int64.init), modified: entry.modified)) {
            case .skip: return skipped(transfer)
            case .keepBoth: target = Self.freeLocalName(entry.name, in: folder)
            default: break
            }
        }
        // Into a hidden file next to it first, so that a cancelled copy leaves nothing half done.
        let part = folder.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString.prefix(8)).download")
        let progress = transfer.progress
        do {
            try await client.download(entry.path, to: part, progress: { progress.add($0) },
                                      isCancelled: { progress.isCancelled })
            if files.fileExists(atPath: target.path) {
                _ = try files.replaceItemAt(target, withItemAt: part)
            } else {
                try files.moveItem(at: part, to: target)
            }
            if let date = entry.modified {
                try? files.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
            }
            transfer.copiedFiles += 1
        } catch {
            try? files.removeItem(at: part)
            throw error
        }
    }

    private func skipped(_ transfer: FileTransfer) {
        if transfer.state == .running, transfer.progress.done == 0 { transfer.state = .skipped }
    }

    /// Asks what to do with a file that exists where a copy goes. Stop Copying throws `CancellationError`.
    private func choose(for name: String, in folder: String, batch: Batch, isUpload: Bool,
                        there: FileFacts, incoming: FileFacts) async throws -> ConflictChoice {
        if batch.isStopped { throw CancellationError() }
        if let standing = batch.standing { return standing }
        let (choice, forAll) = await askConflict(name: name, folder: folder, batch: batch, isUpload: isUpload,
                                                 there: there, incoming: incoming)
        if choice == .stop {
            batch.isStopped = true
            throw CancellationError()
        }
        if forAll { batch.standing = choice }
        return choice
    }

    private func askConflict(name: String, folder: String, batch: Batch, isUpload: Bool,
                             there: FileFacts, incoming: FileFacts) async -> (ConflictChoice, Bool) {
        let alert = NSAlert()
        let folderName = (folder as NSString).lastPathComponent
        alert.messageText = "“\(name)” already exists in “\(folderName.isEmpty ? folder : folderName)”."
        var thereText = there.text, incomingText = incoming.text
        if let a = there.modified, let b = incoming.modified, a != b {
            if a > b { thereText += "  (newer)" } else { incomingText += "  (newer)" }
        }
        alert.informativeText = "Do you want to replace it?\n\n\(SFTPClient.join(folder, name))\n\n\(isUpload ? "On the server" : "On this Mac"): \(thereText)\nCopying: \(incomingText)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Skip").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Stop Copying")
        if batch.mayHaveMore {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Do this for all remaining files"
            alert.suppressionButton?.state = .off
        }
        let response: NSApplication.ModalResponse
        if let window, window.attachedSheet == nil {
            response = await withCheckedContinuation { continuation in
                alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else {
            response = alert.runModal()
        }
        let forAll = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.replace, forAll)
        case .alertSecondButtonReturn: return (.keepBoth, forAll)
        case .alertThirdButtonReturn: return (.skip, forAll)
        default: return (.stop, false)
        }
    }

    private func freeRemoteName(_ name: String, in folder: String, client: SFTPClient) async throws -> String {
        let taken = Set(try await client.list(folder).map(\.name))
        return SFTPClient.join(folder, keepBothName(name) { taken.contains($0) })
    }

    private static func freeLocalName(_ name: String, in folder: URL) -> URL {
        folder.appendingPathComponent(keepBothName(name) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        })
    }

    private static func localSize(_ url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            return Int64((try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0)
        }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        while let child = walker?.nextObject() as? URL {
            total += Int64((try? child.resourceValues(forKeys: Set(keys)).fileSize) ?? 0)
        }
        return total
    }

    private func remoteSize(_ path: String, client: SFTPClient) async throws -> Int64 {
        var total: Int64 = 0
        for entry in try await client.list(path) {
            total += entry.isDirectory && !entry.isLink ? try await remoteSize(entry.path, client: client) : Int64(entry.size ?? 0)
        }
        return total
    }

    // MARK: - Messages

    private func show(_ error: Error, doing action: String) {
        show(message: "Could not \(action).\n\n\(error.localizedDescription)")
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
