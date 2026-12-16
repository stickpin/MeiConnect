import Foundation

/// Kind of an item in a MeiConnect document tree.
public enum ItemType: String, Codable, CaseIterable, Sendable {
    case folder
    case ssh
    case rdp
    case sftp
    case tunnel

    public var isConnection: Bool { self != .folder }

    public var badge: String {
        switch self {
        case .folder: return "DIR"
        case .ssh: return "SSH"
        case .rdp: return "RDP"
        case .sftp: return "SFTP"
        case .tunnel: return "TUN"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .rdp: return 3389
        default: return 22
        }
    }
}

/// How MeiConnect reaches a host.
public enum TransportKind: String, Codable, CaseIterable, Sendable {
    case direct
    case sshJump = "ssh-jump"
    case ssm
}

/// What an SSM terminal connection runs.
public enum SSMMode: String, Codable, CaseIterable, Sendable {
    /// SSH carried over SSM with the `AWS-StartSSHSession` document.
    case ssh
    /// A plain Session Manager shell (`StartSession` with no document).
    case shell
}

public enum TunnelMode: String, Codable, CaseIterable, Sendable {
    case sshLocal = "ssh-local"
    case sshRemote = "ssh-remote"
    case sshDynamic = "ssh-dynamic"
    case ssmPort = "ssm-port"
    case ssmRemoteHost = "ssm-remote-host"
}

public struct AWSSettings: Codable, Hashable, Sendable {
    /// Id of an `AWSKey` in the document.
    public var key: String?
    /// Used instead of the key's own region.
    public var region: String?

    public init(key: String? = nil, region: String? = nil) {
        self.key = key
        self.region = region
    }

    func merged(over base: AWSSettings?) -> AWSSettings {
        AWSSettings(key: key ?? base?.key, region: region ?? base?.region)
    }
}

/// An AWS access key that connections over AWS SSM use. Its secret is stored like a password.
public struct AWSKey: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var accessKeyID: String
    /// Name of the stored Secret Access Key.
    public var secretRef: String?
    /// The region of connections that do not set one.
    public var region: String?

    public init(id: String = Item.newID(), name: String, accessKeyID: String = "", secretRef: String? = nil, region: String? = nil) {
        self.id = id
        self.name = name
        self.accessKeyID = accessKeyID
        self.secretRef = secretRef
        self.region = region
    }
}

public struct Transport: Codable, Hashable, Sendable {
    public var kind: TransportKind
    /// SSM target, usually an instance id such as `i-0abc1234`.
    public var target: String?
    public var ssmMode: SSMMode?
    /// Jump host for `ssh -J`, such as `user@bastion:22`.
    public var jumpHost: String?

    public init(kind: TransportKind, target: String? = nil, ssmMode: SSMMode? = nil, jumpHost: String? = nil) {
        self.kind = kind
        self.target = target
        self.ssmMode = ssmMode
        self.jumpHost = jumpHost
    }

    public static let direct = Transport(kind: .direct)
}

/// Settings a folder passes down to everything inside it. Each field left `nil` is inherited.
public struct Settings: Codable, Hashable, Sendable {
    public var aws: AWSSettings?
    public var user: String?
    public var port: Int?
    /// Id of a `Credential` in the document.
    public var credential: String?
    /// A login of its own, instead of a credential from the document's list. Its name is empty.
    public var login: Credential?
    public var transport: Transport?

    public init(aws: AWSSettings? = nil, user: String? = nil, port: Int? = nil,
                credential: String? = nil, login: Credential? = nil, transport: Transport? = nil) {
        self.aws = aws
        self.user = user
        self.port = port
        self.credential = credential
        self.login = login
        self.transport = transport
    }

    public var isEmpty: Bool { self == Settings() }

    /// `aws.key` and `aws.region` for editing: `aws` goes away when both are empty.
    public var awsKey: String? {
        get { aws?.key }
        set { if newValue != aws?.key { setAWS(AWSSettings(key: newValue, region: aws?.region)) } }
    }

    public var awsRegion: String? {
        get { aws?.region }
        set { if newValue != aws?.region { setAWS(AWSSettings(key: aws?.key, region: newValue)) } }
    }

    private mutating func setAWS(_ new: AWSSettings) {
        aws = new == AWSSettings() ? nil : new
    }

    /// Returns these settings with every `nil` field filled from `base`.
    public func merged(over base: Settings) -> Settings {
        // A credential or login replaces the inherited one as a whole, so that no password
        // ends up with another login's user name.
        let hasLogin = credential != nil || login != nil
        let hasLoginUser = !(login?.username ?? "").isEmpty
        return Settings(
            aws: aws.map { $0.merged(over: base.aws) } ?? base.aws,
            user: user ?? (hasLoginUser ? nil : base.user),
            port: port ?? base.port,
            credential: hasLogin ? credential : base.credential,
            login: hasLogin ? login : base.login,
            transport: transport ?? base.transport
        )
    }
}

public struct TunnelSpec: Codable, Hashable, Sendable {
    public var mode: TunnelMode
    public var localPort: Int?
    public var remoteHost: String?
    public var remotePort: Int?
    public var autoStart: Bool?

    public init(mode: TunnelMode, localPort: Int? = nil, remoteHost: String? = nil, remotePort: Int? = nil, autoStart: Bool? = nil) {
        self.mode = mode
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.autoStart = autoStart
    }

    /// True when each forward runs as its own AWS SSM port-forwarding session
    /// instead of riding on one SSH connection.
    public var usesSSMPortForwarding: Bool { mode == .ssmPort || mode == .ssmRemoteHost }

    /// The single forward described by early tunnel items, before they held a list.
    public var legacyForward: PortForward? {
        guard let localPort else { return nil }
        switch mode {
        case .sshDynamic:
            return PortForward(location: .dynamic, sourcePort: localPort)
        case .sshRemote:
            guard let remotePort else { return nil }
            return PortForward(location: .remote, sourcePort: localPort, destination: "\(remoteHost ?? "localhost"):\(remotePort)")
        case .sshLocal, .ssmPort, .ssmRemoteHost:
            guard let remotePort else { return nil }
            return PortForward(location: .local, sourcePort: localPort, destination: "\(remoteHost ?? "localhost"):\(remotePort)")
        }
    }
}

/// Which side of an SSH connection listens for a port forward.
public enum ForwardLocation: String, Codable, CaseIterable, Sendable {
    /// `-L`: listen on this Mac, forward to a destination reachable from the server.
    case local
    /// `-R`: listen on the server, forward to a destination reachable from this Mac.
    case remote
    /// `-D`: a SOCKS proxy on this Mac.
    case dynamic
}

public enum ForwardIPProtocol: String, Codable, CaseIterable, Sendable {
    case auto, ipv4, ipv6
}

/// One port forward carried by an SSH connection, like RoyalTSX's Tunnels page.
public struct PortForward: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var location: ForwardLocation
    public var sourcePort: Int
    /// `host:port`, such as `10.0.192.169:3389`. Unused for dynamic forwards.
    public var destination: String?
    public var ipProtocol: ForwardIPProtocol
    /// What the forward is for, such as "web-1 RDP".
    public var description: String?

    public init(id: String = Item.newID(), location: ForwardLocation = .local, sourcePort: Int,
                destination: String? = nil, ipProtocol: ForwardIPProtocol = .auto, description: String? = nil) {
        self.id = id
        self.description = description
        self.location = location
        self.sourcePort = sourcePort
        self.destination = destination
        self.ipProtocol = ipProtocol
    }

    /// The `ssh` option and its value, such as `["-L", "127.0.0.1:45001:10.0.0.5:3389"]`,
    /// or nil when the forward is incomplete.
    public var sshArguments: [String]? {
        guard (1...65535).contains(sourcePort) else { return nil }
        let bind: String
        switch ipProtocol {
        case .auto: bind = ""
        // Loopback on both sides, so choosing an IP version never opens the port to a network.
        case .ipv4: bind = "127.0.0.1:"
        case .ipv6: bind = "[::1]:"
        }
        switch location {
        case .dynamic:
            return ["-D", "\(bind)\(sourcePort)"]
        case .local, .remote:
            guard let destination = destination?.trimmingCharacters(in: .whitespaces),
                  Self.isHostPort(destination) else { return nil }
            return [location == .local ? "-L" : "-R", "\(bind)\(sourcePort):\(destination)"]
        }
    }

    /// Reads forwards pasted as text, one per line, in any of these forms:
    /// `45001:10.0.0.5:3389`, `-L 45001:10.0.0.5:3389`, `-L127.0.0.1:45001:10.0.0.5:3389`,
    /// `-R 9000:localhost:8080`, `-D 1080`, `LocalForward 45001 10.0.0.5:3389`.
    /// Lines that can't be read are returned in `rejected`.
    public static func parse(_ text: String) -> (forwards: [PortForward], rejected: [String]) {
        var forwards: [PortForward] = []
        var rejected: [String] = []
        // A whole `ssh -L … -L …` command line is split into one forward per option.
        let normalized = text
            .replacingOccurrences(of: " -L", with: "\n-L")
            .replacingOccurrences(of: " -R", with: "\n-R")
            .replacingOccurrences(of: " -D", with: "\n-D")
        for raw in normalized.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line == "ssh" { continue }
            // `45001:10.0.0.5:3389  # web-1 RDP`: text after " #" becomes the description.
            var note: String?
            if let mark = line.range(of: " #") {
                note = line[mark.upperBound...].trimmingCharacters(in: .whitespaces)
                line = line[..<mark.lowerBound].trimmingCharacters(in: .whitespaces)
            }
            if var forward = parseLine(line) {
                forward.description = (note?.isEmpty ?? true) ? nil : note
                forwards.append(forward)
            } else {
                rejected.append(line)
            }
        }
        return (forwards, rejected)
    }

    private static func parseLine(_ line: String) -> PortForward? {
        var location = ForwardLocation.local
        var spec = line
        let lower = line.lowercased()
        if lower.hasPrefix("localforward ") || lower.hasPrefix("remoteforward ") {
            location = lower.hasPrefix("local") ? .local : .remote
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3 else { return nil }
            spec = "\(parts[1]):\(parts[2])"
        } else if lower.hasPrefix("dynamicforward ") {
            location = .dynamic
            spec = String(line.dropFirst("dynamicforward ".count)).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("-L") || line.hasPrefix("-R") || line.hasPrefix("-D") {
            location = line.hasPrefix("-L") ? .local : (line.hasPrefix("-R") ? .remote : .dynamic)
            spec = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            // In a pasted command line, the destination host may follow the last option.
            spec = spec.split(separator: " ").first.map(String.init) ?? spec
        }
        if location == .dynamic {
            let parts = spec.split(separator: ":")
            guard let last = parts.last, let port = Int(last) else { return nil }
            let bind = parts.count > 1 ? parts.dropLast().joined(separator: ":") : ""
            return PortForward(location: .dynamic, sourcePort: port, ipProtocol: protocolFor(bind: bind))
        }
        // [bind:]port:host:hostport, where host may be [ipv6].
        var bind = ""
        var rest = spec
        if let first = rest.split(separator: ":", maxSplits: 1).first, Int(first) == nil {
            // Leading bind address, possibly bracketed IPv6.
            if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                bind = String(rest[...close])
                rest = String(rest[rest.index(after: close)...]).trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            } else {
                bind = String(first)
                rest = String(rest.dropFirst(first.count + 1))
            }
        }
        let pieces = rest.split(separator: ":", maxSplits: 1).map(String.init)
        guard pieces.count == 2, let port = Int(pieces[0]) else { return nil }
        let forward = PortForward(location: location, sourcePort: port, destination: pieces[1], ipProtocol: protocolFor(bind: bind))
        return forward.sshArguments == nil ? nil : forward
    }

    private static func protocolFor(bind: String) -> ForwardIPProtocol {
        if bind.isEmpty || bind == "localhost" || bind == "*" { return .auto }
        return bind.contains(":") ? .ipv6 : .ipv4
    }

    /// Accepts `host:port` and `[ipv6]:port`.
    public static func isHostPort(_ value: String) -> Bool {
        guard let colon = value.lastIndex(of: ":") else { return false }
        let host = value[..<colon]
        guard let port = Int(value[value.index(after: colon)...]), (1...65535).contains(port), !host.isEmpty else { return false }
        if host.hasPrefix("[") { return host.hasSuffix("]") && host.count > 2 }
        return !host.contains(":") && !host.contains(" ")
    }
}

/// What an RDP connection shares with the server.
public struct RDPOptions: Codable, Hashable, Sendable {
    /// Copy and paste between this Mac and the server; nil follows the app's setting.
    public var clipboard: Bool?
    /// Folders on this Mac that the server sees as drives, such as `/Volumes/Archive/Work`.
    public var folders: [String]?

    public init(clipboard: Bool? = nil, folders: [String]? = nil) {
        self.clipboard = clipboard
        self.folders = folders
    }

    public var isEmpty: Bool { clipboard == nil && (folders ?? []).isEmpty }
}

/// A folder on this Mac with the name its drive has on the server.
public struct SharedFolder: Hashable, Sendable {
    public var name: String
    public var path: String

    /// Names each folder's drive after the folder. Drive names cannot hold spaces or `:<>"/\|`,
    /// and a second folder of the same name gets a number.
    public static func list(_ paths: [String]) -> [SharedFolder] {
        var used: Set<String> = []
        var seen: Set<String> = []
        var result: [SharedFolder] = []
        for raw in paths {
            let path = (raw.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            guard path.hasPrefix("/"), seen.insert(path).inserted else { continue }
            let forbidden = CharacterSet(charactersIn: ":<>\"/\\| ").union(.controlCharacters)
            let base = path == "/" ? "Mac" : (path as NSString).lastPathComponent
                .components(separatedBy: forbidden).joined(separator: "_")
            var name = base
            var number = 2
            while !used.insert(name.lowercased()).inserted {
                name = "\(base)_\(number)"
                number += 1
            }
            result.append(SharedFolder(name: name, path: path))
        }
        return result
    }
}

/// A folder or a connection.
public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var type: ItemType
    public var name: String
    public var host: String?
    public var settings: Settings
    public var tunnel: TunnelSpec?
    /// Port forwards opened with an SSH connection.
    public var forwards: [PortForward]?
    public var rdp: RDPOptions?
    public var notes: String?
    public var children: [Item]?

    public init(id: String = Item.newID(), type: ItemType, name: String, host: String? = nil,
                settings: Settings = Settings(), tunnel: TunnelSpec? = nil, forwards: [PortForward]? = nil,
                rdp: RDPOptions? = nil, notes: String? = nil, children: [Item]? = nil) {
        self.id = id
        self.type = type
        self.name = name
        self.host = host
        self.settings = settings
        self.tunnel = tunnel
        self.forwards = forwards
        self.rdp = rdp
        self.notes = notes
        self.children = type == .folder ? (children ?? []) : children
    }

    /// The forwards this item opens: its list, or the single forward of an early tunnel item.
    public var effectiveForwards: [PortForward] {
        if let forwards, !forwards.isEmpty { return forwards }
        if type == .tunnel, let legacy = tunnel?.legacyForward { return [legacy] }
        return []
    }

    public static func newID() -> String {
        UUID().uuidString.lowercased()
    }

    enum CodingKeys: String, CodingKey {
        case id, type, name, host, settings, tunnel, forwards, rdp, notes, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(ItemType.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        tunnel = try c.decodeIfPresent(TunnelSpec.self, forKey: .tunnel)
        forwards = try c.decodeIfPresent([PortForward].self, forKey: .forwards)
        rdp = try c.decodeIfPresent(RDPOptions.self, forKey: .rdp)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        children = try c.decodeIfPresent([Item].self, forKey: .children)
        if type == .folder, children == nil { children = [] }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(type, forKey: .type)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(host, forKey: .host)
        if !settings.isEmpty { try c.encode(settings, forKey: .settings) }
        try c.encodeIfPresent(tunnel, forKey: .tunnel)
        if let forwards, !forwards.isEmpty { try c.encode(forwards, forKey: .forwards) }
        if let rdp, !rdp.isEmpty { try c.encode(rdp, forKey: .rdp) }
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(children, forKey: .children)
    }
}

/// A reusable login: a username with a password, a private key, or both
/// (as when a server asks for a key and then a password).
/// It holds only the names of its secrets. They are in the macOS Keychain, or in the document's `secrets`.
public struct Credential: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var username: String?
    /// Name of the stored secret holding the password, if one is stored.
    public var secretRef: String?
    /// Private key path, such as `~/.ssh/id_ed25519`.
    public var keyPath: String?
    /// Name of the stored secret holding the private key's passphrase, if one is stored.
    public var passphraseRef: String?

    public init(id: String = Item.newID(), name: String, username: String? = nil,
                secretRef: String? = nil, keyPath: String? = nil, passphraseRef: String? = nil) {
        self.id = id
        self.name = name
        self.username = username
        self.secretRef = secretRef
        self.keyPath = keyPath
        self.passphraseRef = passphraseRef
    }

    public var hasPassword: Bool { !(secretRef ?? "").isEmpty }
    public var hasKey: Bool { !(keyPath ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    enum CodingKeys: String, CodingKey { case id, name, username, secretRef, keyPath, passphraseRef, kind }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        username = try c.decodeIfPresent(String.self, forKey: .username)
        secretRef = try c.decodeIfPresent(String.self, forKey: .secretRef)
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath)
        passphraseRef = try c.decodeIfPresent(String.self, forKey: .passphraseRef)
        // Early files had one secret per credential and a "kind"; for "ssh-key" it was the passphrase.
        if try c.decodeIfPresent(String.self, forKey: .kind) == "ssh-key", passphraseRef == nil {
            passphraseRef = secretRef
            secretRef = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(username, forKey: .username)
        try c.encodeIfPresent(secretRef, forKey: .secretRef)
        try c.encodeIfPresent(keyPath, forKey: .keyPath)
        try c.encodeIfPresent(passphraseRef, forKey: .passphraseRef)
    }
}

extension Item {
    /// Whether connecting starts an AWS SSM session, which needs a target instance, an access key and a region.
    public func needsSSMTarget(with transport: Transport?) -> Bool {
        guard type.isConnection else { return false }
        if type == .tunnel { return tunnel?.usesSSMPortForwarding == true || transport?.kind == .ssm }
        return transport?.kind == .ssm
    }
}
