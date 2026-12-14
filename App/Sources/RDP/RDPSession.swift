import AppKit
import MeiConnectCore
import Observation

/// One RDP tab: the helper that forwards the port (if any), the connection, and what the tab shows.
@Observable
final class RDPSession: NSObject {
    enum Phase {
        /// Waiting for a user name and password, with the reason when an earlier try failed.
        case signIn(String?)
        case connecting(String)
        case certificate(MeiRDPCertificate, hasChanged: Bool)
        case connected
        case ended(String)
    }

    static let retinaKey = "rdpRetina"
    static let clipboardKey = "rdpClipboard"
    private static let trustedKey = "rdpTrustedCertificates"

    let itemName: String
    private(set) var phase: Phase = .connecting("Connecting…")
    /// Messages of the ssh or aws helper, shown when something goes wrong.
    private(set) var log = ""
    var username: String
    var password = ""

    @ObservationIgnored let view = RDPView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
    @ObservationIgnored var onStateChange: ((Bool) -> Void)?

    @ObservationIgnored private let makePlan: (_ localPort: Int) throws -> RDPPlan
    @ObservationIgnored private let workDirectory: URL
    @ObservationIgnored private var plan: RDPPlan?
    @ObservationIgnored private var client: MeiRDPClient?
    @ObservationIgnored private var helper: Process?
    @ObservationIgnored private var certificateReply: ((Bool) -> Void)?
    @ObservationIgnored private var clipboardTimer: Timer?
    @ObservationIgnored private var clipboardCount = -1
    /// Bumped whenever an attempt starts or stops, so events of an old one are ignored.
    @ObservationIgnored private var attempt = 0

    var isRunning: Bool {
        switch phase {
        case .connecting, .certificate, .connected: return true
        case .signIn, .ended: return false
        }
    }

    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    /// - Parameter makePlan: builds the plan for a free local port. Throws when the item is incomplete.
    init(itemName: String, workDirectory: URL, makePlan: @escaping (Int) throws -> RDPPlan) throws {
        self.itemName = itemName
        self.workDirectory = workDirectory
        self.makePlan = makePlan
        let plan = try makePlan(0)
        username = plan.username ?? ""
        if let ref = plan.passwordRef { password = (try? Keychain.read(account: ref)) ?? "" }
        super.init()
        view.session = self
    }

    /// Reconnecting does not ask again for what was typed in this tab.
    func keepSignIn(of old: RDPSession) {
        guard password.isEmpty, username.isEmpty || username == old.username else { return }
        username = old.username
        password = old.password
    }

    /// Connects, or asks for the user name and password first when one is missing.
    func start() {
        stopEverything()
        if username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty {
            set(.signIn(nil))
            return
        }
        guard let port = LocalPort.free() else {
            set(.ended("No free port was found on this Mac."))
            return
        }
        do {
            let plan = try makePlan(port)
            self.plan = plan
            log = ""
            if let command = plan.helper {
                try startHelper(command, plan: plan)
            } else {
                // The tab needs a moment to get its size, which becomes the desktop's size.
                let current = attempt
                set(.connecting("Connecting to \(plan.serverName)…"))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.attempt == current else { return }
                    self.startClient(plan)
                }
            }
        } catch {
            set(.ended(error.localizedDescription))
        }
    }

    func stop() {
        guard isRunning else { return }
        stopEverything()
        set(.ended("Disconnected."))
    }

    func answerCertificate(trust: Bool) {
        guard let reply = certificateReply else { return }
        certificateReply = nil
        if trust, case .certificate(let certificate, _) = phase {
            var trusted = UserDefaults.standard.dictionary(forKey: Self.trustedKey) ?? [:]
            trusted[serverKey] = certificate.fingerprint
            UserDefaults.standard.set(trusted, forKey: Self.trustedKey)
            set(.connecting("Signing in…"))
            reply(true)
        } else {
            reply(false)
            stopEverything()
            set(.ended("The server's certificate was not trusted."))
        }
    }

    // MARK: - Private

    private var serverKey: String { plan.map { "\($0.serverName):\($0.serverPort)" } ?? "" }

    private func set(_ new: Phase) {
        phase = new
        onStateChange?(isRunning)
    }

    private func stopEverything() {
        attempt += 1
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        certificateReply = nil
        client?.delegate = nil
        client?.stop()
        client = nil
        view.client = nil
        // Ends the helper with everything it started, such as the Session Manager plugin.
        if let helper, helper.isRunning { helper.terminate() }
        helper = nil
    }

    private func startHelper(_ command: TerminalCommand, plan: RDPPlan) throws {
        let current = attempt
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [command.executable] + command.arguments
        process.environment = command.processEnvironment(base: ProcessInfo.processInfo.environment)
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self, self.attempt == current else { return }
                self.log = String((self.log + text).suffix(20_000))
            }
        }
        process.terminationHandler = { [weak self] _ in
            // A moment later, so its last messages are in the log.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, self.attempt == current, self.isRunning else { return }
                self.stopEverything()
                self.set(.ended("The connection to the server's network ended."))
            }
        }
        try process.run()
        helper = process
        set(.connecting(command.executable.hasSuffix("ssh") ? "Connecting to the jump host…" : "Opening the AWS SSM session…"))
        waitForHelper(plan: plan, attempt: current)
    }

    /// No time limit: ssh may be asking for a password. Cancel ends it.
    private func waitForHelper(plan: RDPPlan, attempt current: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.attempt == current else { return }
            if LocalPort.isTaken(plan.connectPort) {
                self.set(.connecting("Connecting to \(plan.serverName)…"))
                self.startClient(plan)
            } else {
                self.waitForHelper(plan: plan, attempt: current)
            }
        }
    }

    private func startClient(_ plan: RDPPlan) {
        let (domain, user) = RDPPlan.splitUser(username)
        let configuration = MeiRDPConfiguration()
        configuration.host = plan.connectHost
        configuration.port = UInt16(clamping: plan.connectPort)
        configuration.serverName = plan.serverName
        configuration.username = user
        configuration.domain = domain
        configuration.password = password
        configuration.scalePercent = UserDefaults.standard.bool(forKey: Self.retinaKey) && view.backingScale > 1 ? 200 : 100
        configuration.sharesClipboard = plan.clipboard
            ?? UserDefaults.standard.object(forKey: Self.clipboardKey) as? Bool ?? true
        configuration.sharedFolders = Dictionary(uniqueKeysWithValues: plan.folders.filter { folder in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) && isFolder.boolValue
        }.map { ($0.name, $0.path) })
        configuration.configDirectory = workDirectory.appendingPathComponent("freerdp").path
        view.pixelScale = CGFloat(configuration.scalePercent) / 100
        let size = view.desktopSize
        configuration.width = size.width
        configuration.height = size.height

        let client = MeiRDPClient(configuration: configuration)
        client.delegate = self
        self.client = client
        client.start()
    }

    /// Offers what was copied on this Mac, only while the tab has the keyboard.
    func shareClipboard() {
        let pasteboard = NSPasteboard.general
        guard isConnected, view.hasKeyboard, pasteboard.changeCount != clipboardCount else { return }
        clipboardCount = pasteboard.changeCount
        client?.offerClipboardText(pasteboard.string(forType: .string) ?? "")
    }
}

extension RDPSession: MeiRDPClientDelegate {
    func rdpClientDidConnect(_ client: MeiRDPClient) {
        guard client === self.client else { return }
        set(.connected)
        view.client = client
        clipboardCount = -1
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.shareClipboard() }
        // The tab may have changed its size since the connection began.
        view.sendDesktopSize()
        view.takeKeyboard()
    }

    func rdpClientDidUpdateFrame(_ client: MeiRDPClient) {
        guard client === self.client else { return }
        view.needsDisplay = true
    }

    func rdpClient(_ client: MeiRDPClient, didChange cursor: NSCursor) {
        guard client === self.client else { return }
        view.desktopCursor = cursor
    }

    func rdpClient(_ client: MeiRDPClient, verifyCertificate certificate: MeiRDPCertificate, reply: @escaping (Bool) -> Void) {
        guard client === self.client else { return reply(false) }
        let known = (UserDefaults.standard.dictionary(forKey: Self.trustedKey) ?? [:])[serverKey] as? String
        if let known, known == certificate.fingerprint { return reply(true) }
        certificateReply = reply
        set(.certificate(certificate, hasChanged: known != nil))
    }

    func rdpClient(_ client: MeiRDPClient, didReceiveClipboardText text: String) {
        guard client === self.client else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        clipboardCount = pasteboard.changeCount
    }

    func rdpClient(_ client: MeiRDPClient, didEndWithCode code: UInt32, message: String, signInFailed: Bool) {
        guard client === self.client else { return }
        stopEverything()
        if signInFailed {
            password = ""
            set(.signIn(message))
        } else {
            set(.ended(message))
        }
    }
}
