import AppKit
import Foundation
import MeiConnectCore
import Observation
import SwiftTerm

struct SessionTab: Identifiable, Hashable {
    enum Kind: Hashable {
        case terminal
        case dashboard(documentID: String, folderID: String)
        case notice(String)
        case tunnel
        case rdp
    }

    let id = UUID()
    var title: String
    var type: ItemType
    var kind: Kind
    var isRunning = true
    /// The connection this tab belongs to, for reopening and the connected mark in the panel.
    var itemID: String?

    /// True while the tab has a live session (not a folder page or a notice).
    var isConnection: Bool { isRunning && (kind == .terminal || kind == .tunnel || kind == .rdp) }
}

/// A session running in iTerm2. Its launcher script writes its process id to a file and then
/// becomes ssh, so the id stays valid until the session ends.
final class ExternalSession {
    let itemID: String
    private let pidFile: URL
    private var pid: pid_t?
    private var source: DispatchSourceProcess?

    init(itemID: String, pidFile: URL) {
        self.itemID = itemID
        self.pidFile = pidFile
    }

    /// Calls `onEnd` on the main queue once the session has ended, or never started.
    func watch(attemptsLeft: Int = 75, onEnd: @escaping () -> Void) {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else {
            guard attemptsLeft > 0 else { return onEnd() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self.watch(attemptsLeft: attemptsLeft - 1, onEnd: onEnd)
            }
            return
        }
        try? FileManager.default.removeItem(at: pidFile)
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            self?.pid = nil
            self?.source?.cancel()
            self?.source = nil
            onEnd()
        }
        self.pid = pid
        self.source = source
        source.resume()
        // It may have ended before the watch began.
        if kill(pid, 0) != 0, errno == ESRCH {
            self.pid = nil
            source.cancel()
            self.source = nil
            onEnd()
        }
    }

    /// `pid` is cleared the moment the process ends, so this never signals another program.
    func stop() {
        if let pid { kill(pid, SIGHUP) }
    }
}

/// Open session tabs, and launching sessions in iTerm2 or the built-in terminal.
@Observable
final class SessionStore {
    var tabs: [SessionTab] = []
    var activeTabID: UUID?
    /// iTerm2 sessions started from MeiConnect that are still running.
    private(set) var externalSessions: [ExternalSession] = []

    /// Connections that end when MeiConnect quits; iTerm2 sessions do not.
    var openConnectionCount: Int { tabs.filter(\.isConnection).count }

    /// Items with a running session, here or in iTerm2.
    var connectedItemIDs: Set<String> {
        Set(tabs.filter(\.isConnection).compactMap(\.itemID) + externalSessions.map(\.itemID))
    }

    var defaultTerminal: TerminalApp {
        didSet { UserDefaults.standard.set(defaultTerminal.rawValue, forKey: "defaultTerminal") }
    }

    /// Used by new sessions, and applied to the open ones when it changes.
    var terminalFont = TerminalFont.load() {
        didSet {
            guard terminalFont != oldValue else { return }
            terminalFont.save()
            let font = terminalFont.nsFont
            terminals.values.forEach { $0.font = font }
        }
    }

    @ObservationIgnored private var terminals: [UUID: LocalProcessTerminalView] = [:]
    @ObservationIgnored private var delegates: [UUID: TerminalDelegate] = [:]
    private var tunnelRuns: [UUID: TunnelRun] = [:]
    private var rdpSessions: [UUID: RDPSession] = [:]

    init() {
        defaultTerminal = TerminalApp(rawValue: UserDefaults.standard.string(forKey: "defaultTerminal") ?? "") ?? .iterm2
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tunnelRuns.values.forEach { $0.stop() }
            self?.rdpSessions.values.forEach { $0.stop() }
        }
    }

    static var workDirectory: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".meiconnect", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    var launchOptions: LaunchOptions {
        let defaults = UserDefaults.standard
        return LaunchOptions(
            sshPath: defaults.string(forKey: "sshPath").flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/ssh",
            awsPath: defaults.string(forKey: "awsPath").flatMap { $0.isEmpty ? nil : $0 } ?? "aws",
            controlDirectory: Self.workDirectory.path,
            askpassExecutable: Bundle.main.executablePath
        )
    }

    static var isITerm2Installed: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: ITerm2.bundleIdentifier) != nil
    }

    var activeTab: SessionTab? { tabs.first { $0.id == activeTabID } }

    // MARK: - Opening

    func connect(item: Item, in document: MeiDocument) throws {
        switch item.type {
        case .ssh:
            let command = try TerminalCommandBuilder.build(item: item, in: document, options: launchOptions)
            let terminal = document.effectiveSettings(for: item.id).terminal ?? defaultTerminal
            if terminal == .iterm2, Self.isITerm2Installed {
                try openInITerm2(command, item: item)
            } else {
                openBuiltinTerminal(command, item: item)
            }
        case .rdp:
            try openRDP(item: item, in: document)
        case .sftp:
            addTab(SessionTab(title: item.name, type: .sftp, kind: .notice(
                "The SFTP browser is planned for milestone 4.")))
        case .tunnel:
            try openTunnel(item: item, in: document)
        case .folder:
            break
        }
    }

    /// Local and SOCKS forward ports that something on this Mac already listens on.
    /// ssh only prints a warning for these and keeps the session open, so we tell the user.
    static func busyLocalPorts(_ forwards: [PortForward]) -> [Int] {
        forwards.filter { $0.location != .remote }.map(\.sourcePort).filter(isListening(port:))
    }

    /// True when something on this Mac accepts connections on 127.0.0.1 or [::1] at `port`.
    /// A connect test, unlike a bind test, is not fooled by old connections in TIME_WAIT.
    static func isListening(port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return connects(family: AF_INET, port: port) || connects(family: AF_INET6, port: port)
    }

    private static func connects(family: Int32, port: Int) -> Bool {
        let fd = socket(family, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if family == AF_INET {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(port).bigEndian)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }
        var addr = sockaddr_in6()
        addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(UInt16(port).bigEndian)
        addr.sin6_addr = in6addr_loopback
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0
            }
        }
    }

    func openDashboard(documentID: String, folder: Item) {
        if let existing = tabs.first(where: { $0.kind == .dashboard(documentID: documentID, folderID: folder.id) }) {
            activeTabID = existing.id
            return
        }
        addTab(SessionTab(title: folder.name, type: .folder, kind: .dashboard(documentID: documentID, folderID: folder.id)))
    }

    // MARK: - Tunnels

    private func openTunnel(item: Item, in document: MeiDocument) throws {
        let commands = try TunnelCommandBuilder.build(item: item, in: document, options: launchOptions)
        // Reopening an item whose tunnels are up just shows them; a stopped one restarts
        // with the item's current ports, so edits take effect.
        if let existing = tabs.first(where: { $0.kind == .tunnel && $0.itemID == item.id }) {
            activeTabID = existing.id
            if tunnelRuns[existing.id]?.isRunning == true { return }
            tunnelRuns[existing.id] = nil
            startTunnel(item: item, commands: commands, tabID: existing.id)
            return
        }
        var tab = SessionTab(title: item.name, type: .tunnel, kind: .tunnel)
        tab.itemID = item.id
        addTab(tab)
        startTunnel(item: item, commands: commands, tabID: tab.id)
    }

    private func startTunnel(item: Item, commands: [TerminalCommand], tabID id: UUID) {
        let run = TunnelRun(itemName: item.name, forwards: item.effectiveForwards, commands: commands)
        run.onStateChange = { [weak self] running in
            guard let self, let index = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[index].isRunning = running
        }
        tunnelRuns[id] = run
        run.start()
    }

    func tunnelRun(for id: UUID) -> TunnelRun? {
        tunnelRuns[id]
    }

    // MARK: - RDP

    private func openRDP(item: Item, in document: MeiDocument) throws {
        let options = launchOptions
        let session = try RDPSession(itemName: item.name, workDirectory: Self.workDirectory) { port in
            try RDPPlan.build(item: item, in: document, localPort: port, options: options)
        }
        let id: UUID
        // Like a tunnel: an open desktop is shown again, an ended one reconnects with the item's
        // current settings.
        if let existing = tabs.first(where: { $0.kind == .rdp && $0.itemID == item.id }) {
            activeTabID = existing.id
            if rdpSessions[existing.id]?.isRunning == true { return }
            id = existing.id
            if let old = rdpSessions[id] { session.keepSignIn(of: old) }
        } else {
            var tab = SessionTab(title: item.name, type: .rdp, kind: .rdp)
            tab.itemID = item.id
            addTab(tab)
            id = tab.id
        }
        session.onStateChange = { [weak self] running in
            guard let self, let index = self.tabs.firstIndex(where: { $0.id == id }) else { return }
            self.tabs[index].isRunning = running
        }
        rdpSessions[id] = session
        session.start()
    }

    func rdpSession(for id: UUID?) -> RDPSession? {
        id.flatMap { rdpSessions[$0] }
    }

    private func addTab(_ tab: SessionTab) {
        tabs.append(tab)
        activeTabID = tab.id
    }

    func close(_ id: UUID) {
        if let view = terminals.removeValue(forKey: id) {
            view.terminate()
        }
        delegates.removeValue(forKey: id)
        tunnelRuns.removeValue(forKey: id)?.stop()
        rdpSessions.removeValue(forKey: id)?.stop()
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if activeTabID == id {
            activeTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
    }

    /// Ends every session of an item, here and in iTerm2.
    func disconnect(itemID: String) {
        tabs.filter { $0.isConnection && $0.itemID == itemID }.map(\.id).forEach(close)
        externalSessions.filter { $0.itemID == itemID }.forEach { $0.stop() }
    }

    // MARK: - iTerm2

    private func openInITerm2(_ command: TerminalCommand, item: Item) throws {
        let title = item.name
        let launchDir = Self.workDirectory.appendingPathComponent("launch", isDirectory: true)
        try FileManager.default.createDirectory(at: launchDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let script = launchDir.appendingPathComponent("\(UUID().uuidString).sh")
        let pidFile = script.deletingPathExtension().appendingPathExtension("pid")
        try ITerm2.launcherScript(for: command, title: title, pidFile: pidFile.path).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let source = ITerm2.appleScript(runningScriptAt: script.path, title: title)
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            try? FileManager.default.removeItem(at: script)
            let message = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
            throw SessionError.iTerm2(message)
        }
        let session = ExternalSession(itemID: item.id, pidFile: pidFile)
        externalSessions.append(session)
        session.watch { [weak self] in
            self?.externalSessions.removeAll { $0 === session }
        }
    }

    // MARK: - Built-in terminal

    private func openBuiltinTerminal(_ command: TerminalCommand, item: Item) {
        var tab = SessionTab(title: item.name, type: .ssh, kind: .terminal)
        tab.itemID = item.id
        let view = SessionTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        view.font = terminalFont.nsFont
        view.getTerminal().setCursorStyle(.steadyBlock)
        view.fontSmoothing = false // Thin strokes on the dark background, like RoyalTSX.
        view.nativeBackgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
        view.nativeForegroundColor = NSColor(calibratedWhite: 0.88, alpha: 1)
        let delegate = TerminalDelegate(tabID: tab.id, store: self)
        view.processDelegate = delegate
        terminals[tab.id] = view
        delegates[tab.id] = delegate
        addTab(tab)

        var env = command.processEnvironment(base: ProcessInfo.processInfo.environment)
        env["TERM"] = "xterm-256color"
        let envList = env.map { "\($0.key)=\($0.value)" }
        // `/usr/bin/env` finds `aws` through PATH when the executable is not a full path.
        view.startProcess(executable: "/usr/bin/env", args: [command.executable] + command.arguments,
                          environment: envList, execName: nil)
    }

    /// SwiftTerm reports the raw `waitpid` status; turn it into an exit code or signal.
    static func describeExit(_ status: Int32?) -> String {
        guard let status else { return "Session ended." }
        let signal = status & 0x7f
        if signal == 0 {
            let code = (status >> 8) & 0xff
            if code == 0 { return "Session ended." }
            if code == 255 { return "Session ended with an SSH error (exit code 255). Check the messages above." }
            return "Session ended (exit code \(code))."
        }
        return "Session ended (signal \(signal))."
    }

    func terminalView(for id: UUID) -> LocalProcessTerminalView? {
        terminals[id]
    }

    fileprivate func processEnded(_ id: UUID, exitCode: Int32?) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].isRunning = false
        if let view = terminals[id] {
            view.feed(text: "\r\n[MeiConnect] " + Self.describeExit(exitCode) + "\r\n")
        }
    }
}

enum SessionError: LocalizedError {
    case iTerm2(String)

    var errorDescription: String? {
        switch self {
        case .iTerm2(let message):
            return "iTerm2 could not open the session: \(message). Check that MeiConnect may control iTerm2 in System Settings > Privacy & Security > Automation."
        }
    }
}

private final class TerminalDelegate: NSObject, LocalProcessTerminalViewDelegate {
    let tabID: UUID
    weak var store: SessionStore?

    init(tabID: UUID, store: SessionStore) {
        self.tabID = tabID
        self.store = store
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let id = tabID
        DispatchQueue.main.async { [weak self] in
            self?.store?.processEnded(id, exitCode: exitCode)
        }
    }
}
