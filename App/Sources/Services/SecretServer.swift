import Foundation
import MeiConnectCore

/// Hands passwords that are kept in an open document to MeiConnect's own helper processes
/// (askpass and SSM sessions). Those are started by `ssh`, so they can't look into the document.
/// Passwords in the Keychain don't come this way: the helpers read them there themselves.
///
/// A helper gets a ticket in its environment that is good for the secrets of its connection, for a few
/// minutes. The socket is in a folder that only this user can open.
final class SecretServer {
    static let shared = SecretServer()
    static let socketKey = "MEICONNECT_SOCKET"
    static let ticketKey = "MEICONNECT_TICKET"
    private static let lifetime: TimeInterval = 600

    private struct Grant { var secrets: [String: String]; var until: Date }

    private let queue = DispatchQueue(label: "app.meiconnect.secrets")
    private var grants: [String: Grant] = [:]
    private var source: DispatchSourceRead?
    private let path = SessionStore.workDirectory.appendingPathComponent("secrets-\(getpid()).sock").path

    /// The command with a ticket for the secrets it refers to, when the document keeps them itself.
    func prepare(_ command: TerminalCommand, in document: MeiDocument) -> TerminalCommand {
        let refs = [askpassSecretRefKey, askpassPassphraseRefKey, awsSecretRefKey].compactMap { command.environment[$0] }
        let secrets = document.secrets.filter { refs.contains($0.key) }
        guard !secrets.isEmpty, queue.sync(execute: start) else { return command }
        let ticket = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        queue.async {
            self.grants = self.grants.filter { $0.value.until > Date() }
            self.grants[ticket] = Grant(secrets: secrets, until: Date() + Self.lifetime)
        }
        queue.asyncAfter(deadline: .now() + Self.lifetime) { self.grants[ticket] = nil }
        var command = command
        command.environment[Self.socketKey] = path
        command.environment[Self.ticketKey] = ticket
        return command
    }

    func stop() {
        queue.sync {
            grants = [:]
            source?.cancel()
            source = nil
            unlink(path)
        }
    }

    private func start() -> Bool {
        if source != nil { return true }
        // Left over from a MeiConnect that did not get to quit properly.
        let folder = SessionStore.workDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("secrets-") {
            let pid = pid_t(name.dropFirst("secrets-".count).prefix { $0.isNumber }) ?? 0
            if pid == getpid() || pid <= 0 || kill(pid, 0) != 0 { unlink(folder.appendingPathComponent(name).path) }
        }
        let server = socket(AF_UNIX, SOCK_STREAM, 0)
        guard server >= 0 else { return false }
        _ = fcntl(server, F_SETFD, FD_CLOEXEC)
        guard Self.withAddress(path, { bind(server, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(server, 16) == 0 else {
            close(server)
            return false
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: server, queue: queue)
        source.setEventHandler { [weak self] in self?.answer(accept(server, nil, nil)) }
        source.setCancelHandler { close(server) }
        source.resume()
        self.source = source
        return true
    }

    private func answer(_ client: Int32) {
        guard client >= 0 else { return }
        defer { close(client) }
        Self.setLimits(client)
        // Only MeiConnect's own program gets an answer.
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        var buffer = [CChar](repeating: 0, count: 4096)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
              proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0,
              let own = Bundle.main.executableURL?.resolvingSymlinksInPath().path,
              URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path == own else { return }
        let lines = String(decoding: Self.readAll(client, limit: 1024), as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.count == 2, let grant = grants[lines[0]], grant.until > Date(), let secret = grant.secrets[lines[1]] else { return }
        Self.writeAll(client, Data(secret.utf8))
    }

    // MARK: - The helper's side

    /// Reads a secret in a helper process: from the MeiConnect that started it, or from the Keychain.
    static func read(_ ref: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        if let path = env[socketKey], let ticket = env[ticketKey], let secret = ask(path, ticket, ref) { return secret }
        return try? Keychain.read(account: ref)
    }

    private static func ask(_ path: String, _ ticket: String, _ ref: String) -> String? {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        guard client >= 0 else { return nil }
        defer { close(client) }
        setLimits(client)
        guard withAddress(path, { connect(client, $0, $1) }) == 0 else { return nil }
        writeAll(client, Data("\(ticket)\n\(ref)\n".utf8))
        shutdown(client, SHUT_WR)
        let answer = readAll(client, limit: 1 << 20)
        return answer.isEmpty ? nil : String(decoding: answer, as: UTF8.self)
    }

    // MARK: - Sockets

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    private static func setLimits(_ socket: Int32) {
        var limit = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func readAll(_ socket: Int32, limit: Int) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let count = Darwin.read(socket, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }

    private static func writeAll(_ socket: Int32, _ data: Data) {
        var rest = data[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            rest = rest.dropFirst(count)
        }
    }
}

extension MeiDocument {
    /// A stored password: from the document itself, or from the Keychain.
    func readSecret(_ ref: String?) -> String? {
        ref.flatMap { secrets[$0] ?? (try? Keychain.read(account: $0)) }
    }

    func hasSecret(_ ref: String?) -> Bool {
        ref.map { secrets[$0] != nil || Keychain.exists(account: $0) } ?? false
    }

    /// Where a stored password is, for the text in a password field.
    var storedText: String { keepsSecrets ? "stored in this file (type to replace)" : "stored in Keychain (type to replace)" }
}
