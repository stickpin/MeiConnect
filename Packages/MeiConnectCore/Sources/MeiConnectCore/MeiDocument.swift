import Foundation

/// A `.meiconnect` file: a tree of folders and connections plus the credentials they use.
public struct MeiDocument: Codable, Hashable, Identifiable, Sendable {
    public static let formatID = "meiconnect/1"
    public static let fileExtension = "meiconnect"

    public var format: String
    public var id: String
    public var name: String
    /// Settings every item in the document inherits.
    public var settings: Settings
    public var items: [Item]
    public var credentials: [Credential]
    public var awsKeys: [AWSKey]
    /// Passwords by their `secretRef`, when they are kept in the file instead of the Keychain.
    /// Only for encrypted files: `encoded()` leaves them out.
    public var secrets: [String: String] = [:]
    /// Whether new passwords go into `secrets`.
    public var keepsSecrets = false

    public init(id: String = Item.newID(), name: String, settings: Settings = Settings(),
                items: [Item] = [], credentials: [Credential] = [], awsKeys: [AWSKey] = []) {
        self.format = MeiDocument.formatID
        self.id = id
        self.name = name
        self.settings = settings
        self.items = items
        self.credentials = credentials
        self.awsKeys = awsKeys
    }

    enum CodingKeys: String, CodingKey { case format, id, name, settings, items, credentials, awsKeys, secrets, keepsSecrets }

    private static let withSecrets = CodingUserInfoKey(rawValue: "meiconnect.withSecrets")!

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        guard format.hasPrefix("meiconnect/") else { throw DocumentError.unsupportedFormat(format) }
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? Item.newID()
        name = try c.decode(String.self, forKey: .name)
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? []
        credentials = try c.decodeIfPresent([Credential].self, forKey: .credentials) ?? []
        awsKeys = try c.decodeIfPresent([AWSKey].self, forKey: .awsKeys) ?? []
        secrets = try c.decodeIfPresent([String: String].self, forKey: .secrets) ?? [:]
        keepsSecrets = try c.decodeIfPresent(Bool.self, forKey: .keepsSecrets) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(format, forKey: .format)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        if !settings.isEmpty { try c.encode(settings, forKey: .settings) }
        try c.encode(items, forKey: .items)
        try c.encode(credentials, forKey: .credentials)
        if !awsKeys.isEmpty { try c.encode(awsKeys, forKey: .awsKeys) }
        if encoder.userInfo[Self.withSecrets] as? Bool == true {
            if !secrets.isEmpty { try c.encode(secrets, forKey: .secrets) }
            if keepsSecrets { try c.encode(true, forKey: .keepsSecrets) }
        }
    }

    // MARK: - Reading and writing

    public static func decode(_ data: Data) throws -> MeiDocument {
        try JSONDecoder().decode(MeiDocument.self, from: data)
    }

    /// - Parameter withSecrets: includes the passwords. Only for data that is encrypted next.
    public func encoded(withSecrets: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        encoder.userInfo[Self.withSecrets] = withSecrets
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func load(from url: URL) throws -> MeiDocument {
        try decode(Data(contentsOf: url))
    }

    public func save(to url: URL) throws {
        try encoded().write(to: url, options: .atomic)
    }

    // MARK: - Tree queries

    /// The chain of items from the top level down to the item with `id`, both included.
    public func path(to id: String) -> [Item]? {
        func search(_ items: [Item], trail: [Item]) -> [Item]? {
            for item in items {
                let next = trail + [item]
                if item.id == id { return next }
                if let children = item.children, let found = search(children, trail: next) { return found }
            }
            return nil
        }
        return search(items, trail: [])
    }

    public func item(withID id: String) -> Item? {
        path(to: id)?.last
    }

    public func credential(withID id: String?) -> Credential? {
        guard let id else { return nil }
        return credentials.first { $0.id == id }
    }

    /// What effective settings log in with: their own login, or a credential of the list.
    public func credential(for settings: Settings) -> Credential? {
        settings.login ?? credential(withID: settings.credential)
    }

    public func awsKey(withID id: String?) -> AWSKey? {
        guard let id else { return nil }
        return awsKeys.first { $0.id == id }
    }

    /// Every stored secret the document refers to. Duplicated connections share theirs.
    public var secretRefs: [String] {
        var all = credentials + [settings.login].compactMap { $0 }
        func walk(_ items: [Item]) {
            for item in items {
                if let login = item.settings.login { all.append(login) }
                walk(item.children ?? [])
            }
        }
        walk(items)
        return (all.flatMap { [$0.secretRef, $0.passphraseRef] } + awsKeys.map(\.secretRef)).compactMap { $0 }
    }

    /// Forgets the passwords that nothing in the document refers to any more.
    public mutating func dropUnusedSecrets() {
        guard !secrets.isEmpty else { return }
        let used = Set(secretRefs)
        secrets = secrets.filter { used.contains($0.key) }
    }

    /// The credentials that only one connection uses. Those of a folder or the document are not among them.
    public var singleUseCredentials: [Credential] {
        var uses: [String: Int] = [:]
        // Two uses, so that what is meant for many connections never counts as single.
        if let id = settings.credential { uses[id, default: 0] += 2 }
        func walk(_ items: [Item]) {
            for item in items {
                if let id = item.settings.credential { uses[id, default: 0] += item.type == .folder ? 2 : 1 }
                walk(item.children ?? [])
            }
        }
        walk(items)
        return credentials.filter { uses[$0.id] == 1 }
    }

    /// Moves every single-use credential into its connection, with its stored passwords.
    public mutating func moveSingleUseCredentials() {
        let moving = Dictionary(singleUseCredentials.map { ($0.id, $0) }) { first, _ in first }
        func walk(_ items: inout [Item]) {
            for index in items.indices {
                if let id = items[index].settings.credential, var login = moving[id] {
                    login.name = ""
                    if let user = items[index].settings.user, !user.isEmpty { login.username = user }
                    items[index].settings.user = nil
                    items[index].settings.credential = nil
                    items[index].settings.login = login
                }
                if items[index].children != nil { walk(&items[index].children!) }
            }
        }
        walk(&items)
        credentials.removeAll { moving[$0.id] != nil }
    }

    /// Connections over AWS SSM used to take the instance from Host when Target instance was empty.
    /// Writes it into Target instance; for Remote Desktop, a Host equal to the target still means the instance itself.
    /// - Returns: how many connections changed.
    @discardableResult
    public mutating func copySSMHostsToTargets() -> Int {
        var changes: [(String, Transport)] = []
        for item in allConnections {
            guard let host = item.host?.trimmingCharacters(in: .whitespaces), !host.isEmpty else { continue }
            let transport = effectiveSettings(for: item.id).transport
            guard item.needsSSMTarget(with: transport), (transport?.target ?? "").trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var own = transport ?? Transport(kind: item.type == .tunnel ? .direct : .ssm)
            own.target = host
            changes.append((item.id, own))
        }
        for (id, transport) in changes {
            _ = Self.modify(&items, id: id) { item in
                item.settings.transport = transport
                return true
            }
        }
        return changes.count
    }

    /// The settings that apply to an item once everything it inherits is filled in.
    public func effectiveSettings(for id: String) -> Settings {
        guard let path = path(to: id) else { return settings }
        return path.reduce(settings) { inherited, item in item.settings.merged(over: inherited) }
    }

    /// The settings an item inherits from its document and folders, without its own.
    public func inheritedSettings(for id: String) -> Settings {
        guard let path = path(to: id) else { return settings }
        return path.dropLast().reduce(settings) { inherited, item in item.settings.merged(over: inherited) }
    }

    /// Every connection in the document, depth first.
    public var allConnections: [Item] {
        var result: [Item] = []
        func walk(_ items: [Item]) {
            for item in items {
                if item.type.isConnection { result.append(item) }
                if let children = item.children { walk(children) }
            }
        }
        walk(items)
        return result
    }

    // MARK: - Tree edits

    /// Inserts `item` into the folder with `folderID`, or at the top level when `folderID` is nil.
    @discardableResult
    public mutating func insert(_ item: Item, into folderID: String?) -> Bool {
        guard let folderID else {
            items.append(item)
            return true
        }
        return Self.modify(&items, id: folderID) { folder in
            guard folder.type == .folder else { return false }
            folder.children = (folder.children ?? []) + [item]
            return true
        }
    }

    /// Replaces the item with the same id, keeping its children.
    @discardableResult
    public mutating func update(_ item: Item) -> Bool {
        Self.modify(&items, id: item.id) { existing in
            let children = existing.children
            existing = item
            if existing.type == .folder { existing.children = item.children ?? children ?? [] }
            return true
        }
    }

    @discardableResult
    public mutating func remove(id: String) -> Item? {
        Self.remove(&items, id: id)
    }

    /// Moves the item with `id` to `place`. An item that is dropped into the folder it is
    /// already in keeps its place. A folder cannot go into itself.
    @discardableResult
    public mutating func move(id: String, to place: DropPlace) -> Bool {
        guard canMove(id: id, to: place), let current = path(to: id) else { return false }
        if case .into(let folderID) = place, current.dropLast().last?.id == folderID { return false }
        guard let item = remove(id: id) else { return false }
        switch place {
        case .into(let folderID): insert(item, into: folderID)
        case .before(let sibling): Self.insert(item, next: sibling, offset: 0, in: &items)
        case .after(let sibling): Self.insert(item, next: sibling, offset: 1, in: &items)
        case .top: items.insert(item, at: 0)
        case .bottom: items.append(item)
        }
        return true
    }

    public func canMove(id: String, to place: DropPlace) -> Bool {
        guard item(withID: id) != nil else { return false }
        switch place {
        case .top, .bottom: return true
        case .into(let target), .before(let target), .after(let target):
            guard let path = path(to: target), !path.contains(where: { $0.id == id }) else { return false }
            if case .into = place { return path.last?.type == .folder }
            return true
        }
    }

    @discardableResult
    static func insert(_ item: Item, next sibling: String, offset: Int, in items: inout [Item]) -> Bool {
        if let index = items.firstIndex(where: { $0.id == sibling }) {
            items.insert(item, at: index + offset)
            return true
        }
        for index in items.indices where items[index].children != nil {
            if insert(item, next: sibling, offset: offset, in: &items[index].children!) { return true }
        }
        return false
    }

    private static func modify(_ items: inout [Item], id: String, _ change: (inout Item) -> Bool) -> Bool {
        for index in items.indices {
            if items[index].id == id { return change(&items[index]) }
            if items[index].children != nil, modify(&items[index].children!, id: id, change) { return true }
        }
        return false
    }

    private static func remove(_ items: inout [Item], id: String) -> Item? {
        if let index = items.firstIndex(where: { $0.id == id }) { return items.remove(at: index) }
        for index in items.indices where items[index].children != nil {
            if let found = remove(&items[index].children!, id: id) { return found }
        }
        return nil
    }
}

/// Where a dragged item goes. The ids are those of a folder or of the item next to it.
public enum DropPlace: Hashable, Sendable {
    case into(String), before(String), after(String)
    /// The document's top level, as its first or last item.
    case top, bottom
}

public enum DocumentError: Error, Equatable, CustomStringConvertible {
    case unsupportedFormat(String)

    public var description: String {
        switch self {
        case .unsupportedFormat(let format): return "Unsupported document format \"\(format)\"."
        }
    }
}
