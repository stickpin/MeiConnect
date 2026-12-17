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
        case files
    }

    let id = UUID()
    var title: String
    var type: ItemType
    var kind: Kind
    var isRunning = true
    /// The connection this tab belongs to, for reopening and the connected mark in the panel.
    var itemID: String?

    /// True while the tab has a live session (not a folder page or a notice).
    var isConnection: Bool { isRunning && (kind == .terminal || kind == .tunnel || kind == .rdp || kind == .files) }
}

/// Open session tabs, and launching sessions in them.
@Observable
final class SessionStore {
    var tabs: [SessionTab] = []
    var activeTabID: UUID?

    /// Connections that end when MeiConnect quits.
    var openConnectionCount: Int { tabs.filter(\.isConnection).count }

    /// Items with a running session.
    var connectedItemIDs: Set<String> {
        Set(tabs.filter(\.isConnection).compactMap(\.itemID))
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
    private var fileSessions: [UUID: FileSession] = [:]
    /// The Mac side of each files tab.
    private var localPanes: [UUID: LocalFiles] = [:]
    /// The folder each terminal is in, when its shell says so.
    @ObservationIgnored private var terminalDirectories: [UUID: String] = [:]

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tunnelRuns.values.forEach { $0.stop() }
            self?.rdpSessions.values.forEach { $0.stop() }
            MainActor.assumeIsolated {
                self?.fileSessions.values.forEach { $0.stop() }
            }
            SecretServer.shared.stop()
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
            ssmExecutable: Bundle.main.executablePath ?? "MeiConnect",
            controlDirectory: Self.workDirectory.path,
            askpassExecutable: Bundle.main.executablePath
        )
    }

    var activeTab: SessionTab? { tabs.first { $0.id == activeTabID } }

    // MARK: - Opening

    func connect(item: Item, in document: MeiDocument) throws {
        switch item.type {
        case .ssh:
            let command = try TerminalCommandBuilder.build(item: item, in: document, options: launchOptions)
            openTerminal(SecretServer.shared.prepare(command, in: document), item: item)
        case .rdp:
            try openRDP(item: item, in: document)
        case .sftp:
            try openFiles(item: item, in: document)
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
            .map { SecretServer.shared.prepare($0, in: document) }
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

    /// Starts a tunnel tab again with the item's current ports, after they changed.
    func restartTunnel(tabID id: UUID, item: Item, in document: MeiDocument) throws {
        let commands = try TunnelCommandBuilder.build(item: item, in: document, options: launchOptions)
            .map { SecretServer.shared.prepare($0, in: document) }
        tunnelRuns[id]?.stop()
        startTunnel(item: item, commands: commands, tabID: id)
    }

    func tunnelRun(for id: UUID) -> TunnelRun? {
        tunnelRuns[id]
    }

    // MARK: - Files

    /// A tab with only the server's files: for SFTP connections, and for SSH connections without a terminal.
    func openFiles(item: Item, in document: MeiDocument) throws {
        let command = SecretServer.shared.prepare(
            try TerminalCommandBuilder.build(item: item, in: document, options: launchOptions, sftp: true), in: document)
        // Beside the connection's terminal, starting in its folder when the shell said which.
        let terminal = tabs.lastIndex(where: { $0.kind == .terminal && $0.itemID == item.id })
        let start = terminal.flatMap { terminalDirectories[tabs[$0].id] }
        // Like a tunnel: an open browser is shown again, an ended one connects anew.
        let id: UUID
        if let existing = tabs.first(where: { $0.kind == .files && $0.itemID == item.id }) {
            activeTabID = existing.id
            if MainActor.assumeIsolated({ fileSessions[existing.id]?.isRunning == true }) { return }
            id = existing.id
        } else {
            var tab = SessionTab(title: item.type == .sftp ? item.name : "\(item.name) — Files", type: .sftp, kind: .files)
            tab.itemID = item.id
            if let terminal {
                tabs.insert(tab, at: terminal + 1)
                activeTabID = tab.id
            } else {
                addTab(tab)
            }
            id = tab.id
        }
        MainActor.assumeIsolated {
            fileSessions[id]?.stop()
            if localPanes[id] == nil { localPanes[id] = LocalFiles(rememberingFor: item.id) }
            let session = FileSession(title: item.name, command: command, startPath: start)
            session.onStateChange = { [weak self] running in
                guard let self, let index = self.tabs.firstIndex(where: { $0.id == id }) else { return }
                self.tabs[index].isRunning = running
            }
            fileSessions[id] = session
            session.start()
        }
    }

    func fileSession(for id: UUID) -> FileSession? {
        fileSessions[id]
    }

    func localPane(for id: UUID) -> LocalFiles? {
        localPanes[id]
    }

    fileprivate func directoryChanged(_ tabID: UUID, to directory: String?) {
        guard let directory else { return }
        // OSC 7 sends file://host/path.
        let path = directory.hasPrefix("/") ? directory : URL(string: directory)?.path
        if let path, !path.isEmpty { terminalDirectories[tabID] = path }
    }

    // MARK: - RDP

    private func openRDP(item: Item, in document: MeiDocument) throws {
        let options = launchOptions
        let session = try RDPSession(itemName: item.name, workDirectory: Self.workDirectory, readSecret: document.readSecret) { port in
            var plan = try RDPPlan.build(item: item, in: document, localPort: port, options: options)
            plan.helper = plan.helper.map { SecretServer.shared.prepare($0, in: document) }
            return plan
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

    /// Puts a tab where another one is, when tabs are dragged into a new order.
    func moveTab(_ id: UUID, to target: UUID) {
        guard id != target, let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: to)
    }

    func close(_ id: UUID) {
        if let view = terminals.removeValue(forKey: id) {
            view.terminate()
        }
        delegates.removeValue(forKey: id)
        tunnelRuns.removeValue(forKey: id)?.stop()
        rdpSessions.removeValue(forKey: id)?.stop()
        if let files = fileSessions.removeValue(forKey: id) { MainActor.assumeIsolated { files.stop() } }
        localPanes[id] = nil
        terminalDirectories[id] = nil
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        if activeTabID == id {
            activeTabID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
    }

    /// Ends every session of an item.
    func disconnect(itemID: String) {
        tabs.filter { $0.isConnection && $0.itemID == itemID }.map(\.id).forEach(close)
    }

    // MARK: - Terminal

    /// Starts an ended terminal tab's session again, in the same tab and below its old output.
    func reconnectTerminal(tabID id: UUID, item: Item, in document: MeiDocument) throws {
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].kind == .terminal, !tabs[index].isRunning,
              let view = terminals[id] as? SessionTerminalView else { return }
        let command = SecretServer.shared.prepare(
            try TerminalCommandBuilder.build(item: item, in: document, options: launchOptions), in: document)
        view.onReconnect = nil
        view.feed(text: "\r\n[MeiConnect] Reconnecting…\r\n\r\n")
        tabs[index].isRunning = true
        tabs[index].title = item.name
        activeTabID = id
        start(command, in: view)
    }

    private func start(_ command: TerminalCommand, in view: LocalProcessTerminalView) {
        var env = command.processEnvironment(base: ProcessInfo.processInfo.environment)
        env["TERM"] = "xterm-256color"
        let envList = env.map { "\($0.key)=\($0.value)" }
        // `/usr/bin/env` finds `ssh` through PATH when Settings has only its name.
        view.startProcess(executable: "/usr/bin/env", args: [command.executable] + command.arguments,
                          environment: envList, execName: nil)
    }

    /// Called with a tab's id when Return is pressed in its ended terminal.
    @ObservationIgnored var onReconnectRequest: ((UUID) -> Void)?

    private func openTerminal(_ command: TerminalCommand, item: Item) {
        var tab = SessionTab(title: item.name, type: .ssh, kind: .terminal)
        tab.itemID = item.id
        let view = SessionTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        _ = SessionTerminalView.optionMonitor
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
        start(command, in: view)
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
            view.feed(text: "\r\n[MeiConnect] " + Self.describeExit(exitCode) + " Press Return to reconnect.\r\n")
            (view as? SessionTerminalView)?.onReconnect = { [weak self] in self?.onReconnectRequest?(id) }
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
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        let id = tabID
        DispatchQueue.main.async { [weak self] in self?.store?.directoryChanged(id, to: directory) }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let id = tabID
        DispatchQueue.main.async { [weak self] in
            self?.store?.processEnded(id, exitCode: exitCode)
        }
    }
}
