import Foundation

/// How to reach an RDP server: the address to connect to and, unless it is reached directly,
/// the helper process that forwards a local port to it.
public struct RDPPlan: Hashable, Sendable {
    /// Where the RDP client connects; 127.0.0.1 when a helper forwards the port.
    public var connectHost: String
    public var connectPort: Int
    /// The server itself, for certificates and Windows authentication.
    public var serverName: String
    public var serverPort: Int
    public var helper: TerminalCommand?
    public var username: String?
    /// Keychain account of the Windows password, if one is stored.
    public var passwordRef: String?
    /// Whether to share the clipboard; nil when the connection does not say.
    public var clipboard: Bool?
    public var folders: [SharedFolder] = []

    /// - Parameter localPort: a free port on this Mac, used only when a helper is needed.
    public static func build(item: Item, in document: MeiDocument, localPort: Int,
                             options: LaunchOptions = LaunchOptions()) throws -> RDPPlan {
        guard item.type == .rdp else { throw CommandError.notAnRDPConnection(item.type) }
        let settings = document.effectiveSettings(for: item.id)
        let credential = document.credential(withID: settings.credential)
        let transport = settings.transport ?? .direct
        let port = settings.port ?? ItemType.rdp.defaultPort
        let host = nonEmpty(item.host)
        var plan = RDPPlan(connectHost: "127.0.0.1", connectPort: localPort, serverName: host ?? "", serverPort: port,
                           helper: nil, username: nonEmpty(settings.user) ?? nonEmpty(credential?.username),
                           passwordRef: nonEmpty(credential?.secretRef),
                           clipboard: item.rdp?.clipboard, folders: SharedFolder.list(item.rdp?.folders ?? []))

        switch transport.kind {
        case .direct:
            guard let host else { throw CommandError.missingHost }
            plan.connectHost = host
            plan.connectPort = port
        case .sshJump:
            guard let host else { throw CommandError.missingHost }
            guard let jump = nonEmpty(transport.jumpHost) else { throw CommandError.missingJumpHost }
            plan.helper = sshHelper(jump: jump, host: host, port: port, localPort: localPort,
                                    credential: credential, options: options)
        case .ssm:
            guard let target = nonEmpty(transport.target) ?? host else { throw CommandError.missingSSMTarget }
            // Without a host, or with the instance's own id as host, the instance is the server.
            let destination = host.flatMap { $0 == target ? nil : $0 } ?? "localhost"
            plan.serverName = host ?? target
            plan.helper = TunnelCommandBuilder.ssmPortForward(
                target: target, host: destination, port: String(port), localPort: localPort,
                aws: settings.aws, options: options)
        }
        return plan
    }

    /// `ssh -N -L` through the jump host. With a list such as `a,b`, the last one opens the port.
    private static func sshHelper(jump: String, host: String, port: Int, localPort: Int,
                                  credential: Credential?, options: LaunchOptions) -> TerminalCommand {
        var hops = jump.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let last = hops.isEmpty ? jump : hops.removeLast()
        let destination = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var args = ["-N", "-T", "-o", "ServerAliveInterval=30", "-o", "AddKeysToAgent=no",
                    "-o", "ExitOnForwardFailure=yes", "-L", "127.0.0.1:\(localPort):\(destination):\(port)"]
        if !hops.isEmpty { args += ["-J", hops.joined(separator: ",")] }
        if let keyPath = nonEmpty(credential?.keyPath) { args += ["-i", keyPath, "-o", "IdentitiesOnly=yes"] }
        args.append(last.contains("://") ? last : "ssh://\(last)")
        // The credential's password belongs to Windows, so ssh asks for its own when it needs one.
        var env: [String: String] = [:]
        if let askpass = options.askpassExecutable {
            env["SSH_ASKPASS"] = askpass
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env[askpassMarkerKey] = "1"
            if let ref = nonEmpty(credential?.passphraseRef) { env[askpassPassphraseRefKey] = ref }
        }
        return TerminalCommand(executable: options.sshPath, arguments: args, environment: env)
    }

    /// Splits `DOMAIN\user`. A name such as `user@domain` stays whole, as Windows expects.
    public static func splitUser(_ name: String) -> (domain: String?, user: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let slash = trimmed.firstIndex(of: "\\") else { return (nil, trimmed) }
        let domain = String(trimmed[..<slash])
        return (domain.isEmpty ? nil : domain, String(trimmed[trimmed.index(after: slash)...]))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
