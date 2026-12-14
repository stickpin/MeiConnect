import Foundation

/// A command ready to run in a terminal: the executable, its arguments and extra environment.
public struct TerminalCommand: Hashable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    /// Directories to put in front of the existing `PATH`.
    public var pathPrefix: [String]

    public init(executable: String, arguments: [String], environment: [String: String] = [:], pathPrefix: [String] = []) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.pathPrefix = pathPrefix
    }

    /// One shell line, safe to paste into `sh`, with the environment set through `env`.
    public var shellLine: String {
        var parts: [String] = []
        if !environment.isEmpty || !pathPrefix.isEmpty {
            parts.append("env")
            if !pathPrefix.isEmpty {
                parts.append("PATH=" + pathPrefix.map(ShellQuote.quote).joined(separator: ":") + ":\"$PATH\"")
            }
            parts += environment.keys.sorted().map { ShellQuote.quote("\($0)=\(environment[$0]!)") }
        }
        parts.append(ShellQuote.quote(executable))
        parts += arguments.map(ShellQuote.quote)
        return parts.joined(separator: " ")
    }

    /// The environment for a child process, given the parent's environment.
    public func processEnvironment(base: [String: String]) -> [String: String] {
        var env = base.merging(environment) { $1 }
        if !pathPrefix.isEmpty {
            let current = base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = (pathPrefix + [current]).joined(separator: ":")
        }
        return env
    }
}

public enum ShellQuote {
    private static let safe = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%_+=:,./-")

    /// Quotes `value` for a POSIX shell, leaving plain words as they are.
    public static func quote(_ value: String) -> String {
        if !value.isEmpty, value.unicodeScalars.allSatisfy({ safe.contains($0) }) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public struct LaunchOptions: Hashable, Sendable {
    public var sshPath: String
    public var awsPath: String
    /// Folder for OpenSSH ControlMaster sockets; nil disables multiplexing.
    public var controlDirectory: String?
    /// Executable that answers `SSH_ASKPASS` prompts from the Keychain; nil disables it.
    public var askpassExecutable: String?
    /// Directories added in front of `PATH`, so `aws` and `session-manager-plugin` are found
    /// when the app was started from Finder.
    public var extraPath: [String]

    public init(sshPath: String = "/usr/bin/ssh",
                awsPath: String = "aws",
                controlDirectory: String? = nil,
                askpassExecutable: String? = nil,
                extraPath: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) {
        self.sshPath = sshPath
        self.awsPath = awsPath
        self.controlDirectory = controlDirectory
        self.askpassExecutable = askpassExecutable
        self.extraPath = extraPath
    }
}

public enum CommandError: Error, Equatable, CustomStringConvertible {
    case notATerminalConnection(ItemType)
    case notAnRDPConnection(ItemType)
    case missingHost
    case missingJumpHost
    case missingSSMTarget
    case noForwards
    case ssmForwardMustBeLocal(Int)
    case incompleteForward(Int)

    public var description: String {
        switch self {
        case .notATerminalConnection(let type): return "\(type.badge) items do not open a terminal."
        case .notAnRDPConnection(let type): return "\(type.badge) items are not remote desktops."
        case .missingJumpHost: return "The connection uses an SSH jump host but none is set."
        case .missingHost: return "The connection has no host."
        case .missingSSMTarget: return "The connection uses AWS SSM but has no target instance."
        case .noForwards: return "The tunnel has no ports to forward."
        case .ssmForwardMustBeLocal(let port): return "Port \(port): AWS SSM port forwarding only supports Local forwards."
        case .incompleteForward(let port): return "Port \(port) needs a port 1-65535 and a host:port destination."
        }
    }
}

/// Environment key the askpass helper reads to find the Keychain item.
public let askpassSecretRefKey = "MEICONNECT_SECRET_REF"
/// Environment key for the Keychain item holding the private key's passphrase.
public let askpassPassphraseRefKey = "MEICONNECT_PASSPHRASE_REF"
/// Set whenever MeiConnect points `SSH_ASKPASS` at itself, so the app binary knows to answer.
public let askpassMarkerKey = "MEICONNECT_ASKPASS"

public enum TerminalCommandBuilder {
    /// Builds the command that opens a terminal for an SSH connection.
    public static func build(item: Item, in document: MeiDocument, options: LaunchOptions = LaunchOptions()) throws -> TerminalCommand {
        guard item.type == .ssh || item.type == .tunnel else { throw CommandError.notATerminalConnection(item.type) }
        let isTunnel = item.type == .tunnel
        let settings = document.effectiveSettings(for: item.id)
        let credential = document.credential(withID: settings.credential)
        let transport = settings.transport ?? .direct

        if !isTunnel, transport.kind == .ssm, (transport.ssmMode ?? .ssh) == .shell {
            return try ssmShell(item: item, settings: settings, transport: transport, options: options)
        }

        // Never load keys into the user's ssh-agent: piled-up agent keys make servers
        // refuse with "Too many authentication failures" before the right key is tried.
        var args: [String] = ["-o", "ServerAliveInterval=30", "-o", "AddKeysToAgent=no"]
        if isTunnel {
            // No shell, no terminal: the connection exists only to carry the forwards.
            args += ["-N", "-T"]
        }
        var env: [String: String] = [:]
        let destinationHost: String

        switch transport.kind {
        case .direct, .sshJump:
            guard let host = item.host?.trimmingCharacters(in: .whitespaces), !host.isEmpty else { throw CommandError.missingHost }
            destinationHost = host
            if let port = settings.port, port != 22 { args += ["-p", String(port)] }
            if transport.kind == .sshJump, let jump = transport.jumpHost, !jump.isEmpty { args += ["-J", jump] }
        case .ssm:
            guard let target = nonEmpty(transport.target) ?? nonEmpty(item.host) else { throw CommandError.missingSSMTarget }
            destinationHost = target
            if let port = settings.port, port != 22 { args += ["-p", String(port)] }
            args += ["-o", "ProxyCommand=" + ssmProxyCommand(aws: settings.aws, options: options)]
        }

        let forwards = item.effectiveForwards
        if isTunnel, forwards.isEmpty { throw CommandError.noForwards }
        for forward in forwards {
            if let forwardArgs = forward.sshArguments { args += forwardArgs }
        }
        if let keyPath = nonEmpty(credential?.keyPath) {
            args += ["-i", keyPath, "-o", "IdentitiesOnly=yes"]
        }
        if let credential, credential.hasPassword, !credential.hasKey {
            args += ["-o", "PreferredAuthentications=keyboard-interactive,password"]
        }
        // A shared ControlMaster would keep forwards alive after the tab closes and
        // ignore edited forwards on reconnect, so connections with forwards get their own.
        if let dir = options.controlDirectory, forwards.isEmpty {
            args += ["-o", "ControlMaster=auto", "-o", "ControlPath=\(dir)/cm-%C", "-o", "ControlPersist=60"]
        }
        let passwordRef = nonEmpty(credential?.secretRef)
        let passphraseRef = nonEmpty(credential?.passphraseRef)
        // A tunnel has no terminal, so even a host-key question must go through askpass.
        if let askpass = options.askpassExecutable, isTunnel || passwordRef != nil || passphraseRef != nil {
            env["SSH_ASKPASS"] = askpass
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env[askpassMarkerKey] = "1"
            if let passwordRef { env[askpassSecretRefKey] = passwordRef }
            if let passphraseRef { env[askpassPassphraseRefKey] = passphraseRef }
        }
        let user = nonEmpty(settings.user) ?? nonEmpty(credential?.username)
        args.append(user.map { "\($0)@\(destinationHost)" } ?? destinationHost)
        return TerminalCommand(executable: options.sshPath, arguments: args, environment: env,
                               pathPrefix: transport.kind == .ssm ? options.extraPath : [])
    }

    /// The `ProxyCommand` that carries SSH over SSM. OpenSSH fills in `%h` and `%p`.
    public static func ssmProxyCommand(aws: AWSSettings?, options: LaunchOptions) -> String {
        var parts = [ShellQuote.quote(options.awsPath), "ssm", "start-session",
                     "--target", "%h", "--document-name", "AWS-StartSSHSession",
                     "--parameters", "portNumber=%p"]
        if let profile = nonEmpty(aws?.profile) { parts += ["--profile", ShellQuote.quote(profile)] }
        if let region = nonEmpty(aws?.region) { parts += ["--region", ShellQuote.quote(region)] }
        return parts.joined(separator: " ")
    }

    private static func ssmShell(item: Item, settings: Settings, transport: Transport, options: LaunchOptions) throws -> TerminalCommand {
        guard let target = nonEmpty(transport.target) ?? nonEmpty(item.host) else { throw CommandError.missingSSMTarget }
        var args = ["ssm", "start-session", "--target", target]
        if let profile = nonEmpty(settings.aws?.profile) { args += ["--profile", profile] }
        if let region = nonEmpty(settings.aws?.region) { args += ["--region", region] }
        return TerminalCommand(executable: options.awsPath, arguments: args, pathPrefix: options.extraPath)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

public enum TunnelCommandBuilder {
    /// The processes a tunnel item runs: one `ssh -N` carrying every forward, or one
    /// AWS SSM port-forwarding session per forward.
    public static func build(item: Item, in document: MeiDocument, options: LaunchOptions = LaunchOptions()) throws -> [TerminalCommand] {
        guard item.type == .tunnel else { throw CommandError.notATerminalConnection(item.type) }
        guard item.tunnel?.usesSSMPortForwarding == true else {
            return [try TerminalCommandBuilder.build(item: item, in: document, options: options)]
        }
        let forwards = item.effectiveForwards
        guard !forwards.isEmpty else { throw CommandError.noForwards }
        let settings = document.effectiveSettings(for: item.id)
        guard let target = nonEmpty(settings.transport?.target) ?? nonEmpty(item.host) else { throw CommandError.missingSSMTarget }
        return try forwards.map { forward in
            guard forward.location == .local else { throw CommandError.ssmForwardMustBeLocal(forward.sourcePort) }
            guard (1...65535).contains(forward.sourcePort),
                  let destination = nonEmpty(forward.destination), PortForward.isHostPort(destination),
                  let colon = destination.lastIndex(of: ":") else {
                throw CommandError.incompleteForward(forward.sourcePort)
            }
            var host = String(destination[..<colon])
            if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            let port = String(destination[destination.index(after: colon)...])
            return ssmPortForward(target: target, host: host, port: port, localPort: forward.sourcePort,
                                  aws: settings.aws, options: options)
        }
    }

    /// One AWS SSM session that listens on `localPort` on this Mac and reaches `host:port`
    /// from the target instance; a local host name means the instance itself.
    static func ssmPortForward(target: String, host: String, port: String, localPort: Int,
                               aws: AWSSettings?, options: LaunchOptions) -> TerminalCommand {
        var args = ["ssm", "start-session", "--target", target]
        if ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) {
            args += ["--document-name", "AWS-StartPortForwardingSession",
                     "--parameters", "portNumber=\(port),localPortNumber=\(localPort)"]
        } else {
            args += ["--document-name", "AWS-StartPortForwardingSessionToRemoteHost",
                     "--parameters", "host=\(host),portNumber=\(port),localPortNumber=\(localPort)"]
        }
        if let profile = nonEmpty(aws?.profile) { args += ["--profile", profile] }
        if let region = nonEmpty(aws?.region) { args += ["--region", region] }
        return TerminalCommand(executable: options.awsPath, arguments: args, pathPrefix: options.extraPath)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
