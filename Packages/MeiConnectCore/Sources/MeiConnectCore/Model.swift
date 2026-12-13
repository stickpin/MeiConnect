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

/// Where terminal sessions open.
public enum TerminalApp: String, Codable, CaseIterable, Sendable {
    case iterm2
    case builtin
}

public enum TunnelMode: String, Codable, CaseIterable, Sendable {
    case sshLocal = "ssh-local"
    case sshRemote = "ssh-remote"
    case sshDynamic = "ssh-dynamic"
    case ssmPort = "ssm-port"
    case ssmRemoteHost = "ssm-remote-host"
}

public struct AWSSettings: Codable, Hashable, Sendable {
    public var profile: String?
    public var region: String?

    public init(profile: String? = nil, region: String? = nil) {
        self.profile = profile
        self.region = region
    }

    func merged(over base: AWSSettings?) -> AWSSettings {
        AWSSettings(profile: profile ?? base?.profile, region: region ?? base?.region)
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
    public var transport: Transport?
    public var terminal: TerminalApp?

    public init(aws: AWSSettings? = nil, user: String? = nil, port: Int? = nil,
                credential: String? = nil, transport: Transport? = nil, terminal: TerminalApp? = nil) {
        self.aws = aws
        self.user = user
        self.port = port
        self.credential = credential
        self.transport = transport
        self.terminal = terminal
    }

    public var isEmpty: Bool { self == Settings() }

    /// Returns these settings with every `nil` field filled from `base`.
    public func merged(over base: Settings) -> Settings {
        Settings(
            aws: aws.map { $0.merged(over: base.aws) } ?? base.aws,
            user: user ?? base.user,
            port: port ?? base.port,
            credential: credential ?? base.credential,
            transport: transport ?? base.transport,
            terminal: terminal ?? base.terminal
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
}

/// A folder or a connection.
public struct Item: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var type: ItemType
    public var name: String
    public var host: String?
    public var settings: Settings
    public var tunnel: TunnelSpec?
    public var notes: String?
    public var children: [Item]?

    public init(id: String = Item.newID(), type: ItemType, name: String, host: String? = nil,
                settings: Settings = Settings(), tunnel: TunnelSpec? = nil, notes: String? = nil,
                children: [Item]? = nil) {
        self.id = id
        self.type = type
        self.name = name
        self.host = host
        self.settings = settings
        self.tunnel = tunnel
        self.notes = notes
        self.children = type == .folder ? (children ?? []) : children
    }

    public static func newID() -> String {
        UUID().uuidString.lowercased()
    }

    enum CodingKeys: String, CodingKey {
        case id, type, name, host, settings, tunnel, notes, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(ItemType.self, forKey: .type)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decodeIfPresent(String.self, forKey: .host)
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        tunnel = try c.decodeIfPresent(TunnelSpec.self, forKey: .tunnel)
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
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(children, forKey: .children)
    }
}

public enum CredentialKind: String, Codable, CaseIterable, Sendable {
    case password
    case sshKey = "ssh-key"
}

/// A reusable login. The secret itself lives in the macOS Keychain under `secretRef`.
public struct Credential: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var kind: CredentialKind
    public var username: String?
    /// Private key path for `ssh-key` credentials.
    public var keyPath: String?
    /// Keychain account name of the password or key passphrase, if one is stored.
    public var secretRef: String?

    public init(id: String = Item.newID(), name: String, kind: CredentialKind, username: String? = nil,
                keyPath: String? = nil, secretRef: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.username = username
        self.keyPath = keyPath
        self.secretRef = secretRef
    }
}
