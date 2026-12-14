import Foundation

/// Reads a Royal TSX document (`.rtsz`, XML) into MeiConnect's own items.
/// Royal TSX encrypts passwords and embedded keys, so those are not read.
public struct RoyalImport: Sendable {
    public struct Skipped: Hashable, Sendable {
        public var name: String
        public var reason: String
    }

    public enum Failure: LocalizedError, Equatable {
        case notADocument
        public var errorDescription: String? {
            "This is not a Royal TSX document that MeiConnect can read. If it is encrypted with a password, save a copy without one in Royal TSX and import that."
        }
    }

    public private(set) var name = ""
    public private(set) var items: [Item] = []
    public private(set) var credentials: [Credential] = []
    /// Ids of the credentials that had a password or passphrase in Royal TSX.
    public private(set) var needPassword: Set<String> = []
    public private(set) var skipped: [Skipped] = []
    /// Things that were imported, but not completely.
    public private(set) var remarks: [String] = []
    /// Objects in Royal TSX's trash, which are left out.
    public private(set) var trashCount = 0

    public func count(_ type: ItemType) -> Int {
        func count(_ items: [Item]) -> Int { items.reduce(0) { $0 + ($1.type == type ? 1 : 0) + count($1.children ?? []) } }
        return count(items)
    }

    /// A document of its own with everything that was read.
    public var document: MeiDocument { MeiDocument(name: name, items: items, credentials: credentials) }

    // MARK: - Reading

    private typealias Fields = [String: String]

    private var records: [(type: String, fields: Fields)] = []
    private var royalCredentials: [String: String] = [:]
    private var inlineCredentials: [String: String] = [:]
    private var missingFolders: Set<String> = []
    private let exists: @Sendable (String) -> Bool

    /// - Parameter exists: whether a file or folder is on this Mac. The path is complete, without `~`.
    public init(_ data: Data, exists: @escaping @Sendable (String) -> Bool = { _ in true }) throws {
        self.exists = exists
        let reader = RecordReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.root == "RTSZDocument",
              let root = reader.records.first(where: { $0.type == "RoyalDocument" }) else { throw Failure.notADocument }
        records = reader.records
        name = Self.text(root.fields, "Name") ?? "Royal TSX"

        for record in records where record.type == "RoyalCredential" { addCredential(record.fields) }
        let parents = Dictionary(grouping: records.filter { $0.type != "RoyalDocument" }) { $0.fields["ParentID"] ?? "" }
        var visited: Set<String> = []
        items = children(of: root.fields["ID"] ?? "", in: parents, visited: &visited)
        if !missingFolders.isEmpty {
            remarks.append("Shared folders that are not on this Mac were left out: \(missingFolders.sorted().joined(separator: ", "))")
        }
        let keys = credentials.filter { $0.keyPath.map { !isThere($0) } ?? false }.map(\.name)
        if !keys.isEmpty {
            remarks.append("The key file of these credentials is not on this Mac: \(keys.joined(separator: "; "))")
        }
        records = []
    }

    private func isThere(_ path: String) -> Bool { exists((path as NSString).expandingTildeInPath) }

    private mutating func children(of id: String, in parents: [String: [(type: String, fields: Fields)]], visited: inout Set<String>) -> [Item] {
        guard visited.insert(id).inserted else { return [] }
        let sorted = (parents[id] ?? []).enumerated().sorted {
            let a = Int($0.element.fields["PositionNr"] ?? "") ?? 0, b = Int($1.element.fields["PositionNr"] ?? "") ?? 0
            return (a, $0.offset) < (b, $1.offset)
        }
        var result: [Item] = []
        for (_, record) in sorted {
            let fields = record.fields
            let name = Self.text(fields, "Name") ?? "Unnamed"
            switch record.type {
            case "RoyalTrash":
                trashCount += Self.countAll(under: fields["ID"] ?? "", in: parents)
            case "RoyalFolder":
                var folder = Item(type: .folder, name: name)
                folder.settings = login(fields)
                folder.notes = Self.notes(fields)
                folder.children = children(of: fields["ID"] ?? "", in: parents, visited: &visited)
                result.append(folder)
            case "RoyalCredential", "RoyalDocument":
                break
            default:
                do {
                    result.append(try connection(record.type, fields, name))
                } catch let reason as Reason {
                    skipped.append(Skipped(name: name, reason: reason.text))
                } catch {}
            }
        }
        return result
    }

    private static func countAll(under id: String, in parents: [String: [(type: String, fields: Fields)]]) -> Int {
        var count = 0, open = [id], seen: Set<String> = []
        while let next = open.popLast() {
            guard seen.insert(next).inserted else { continue }
            let children = parents[next] ?? []
            count += children.count
            open += children.map { $0.fields["ID"] ?? "" }
        }
        return count
    }

    // MARK: - Connections

    private struct Reason: Error { var text: String }

    private mutating func connection(_ type: String, _ fields: Fields, _ name: String) throws -> Item {
        if Self.flag(fields, "IsConnectionTemplate") { throw Reason(text: "is a template") }
        var item: Item
        switch type {
        case "RoyalSSHConnection": item = try ssh(fields, name)
        case "RoyalRDSConnection": item = try rdp(fields, name)
        case "RoyalFileTransferConnection":
            guard let host = Self.text(fields, "URI") else { throw Reason(text: "has no address") }
            guard Int(fields["Port"] ?? "") ?? 22 != 21 else { throw Reason(text: "FTP is not supported") }
            item = Item(type: .sftp, name: name, host: host)
            item.settings = login(fields)
            item.settings.port = port(fields, "Port", standard: 22)
        default:
            let kind = type.replacingOccurrences(of: "Royal", with: "").replacingOccurrences(of: "Connection", with: "")
            throw Reason(text: "\(kind) connections are not supported")
        }
        item.notes = Self.notes(fields)
        return item
    }

    private mutating func ssh(_ fields: Fields, _ name: String) throws -> Item {
        let kind = fields["ConnectionType"]?.split(separator: ";").first.map { $0.lowercased() } ?? "ssh"
        if Self.flag(fields, "IsSerialPortConnection") || kind.hasPrefix("serial") { throw Reason(text: "serial connections are not supported") }
        if Self.flag(fields, "IsTelnetConnection") || kind == "telnet" { throw Reason(text: "Telnet is not supported") }
        if kind == "custom" {
            guard let command = Self.text(fields, "CustomCommandOSX") else { throw Reason(text: "has no command") }
            var item = try customSSH(command, name)
            // The name may have its user and key in ~/.ssh/config. A login that Royal TSX stored
            // beside the command is only used while its key is there, because it may be out of date.
            if item.settings.user == nil, let key = Self.keyPath(fields["CredentialKeyFile"]), isThere(key) {
                item.settings.credential = login(fields).credential
            }
            return item
        }
        guard kind == "ssh" else { throw Reason(text: "the connection type “\(kind)” is not supported") }
        guard let host = Self.text(fields, "URI") else { throw Reason(text: "has no address") }
        var item = Item(type: .ssh, name: name, host: host)
        item.settings = login(fields)
        item.settings.port = port(fields, "Port", standard: 22)
        noteGateway(fields, "SecureGatewayUsageMode", name)
        if Self.text(fields, "SSHAdditionalOptions") != nil || Self.text(fields, "SSHRemoteCommand") != nil {
            remarks.append("\(name): its extra SSH options were left out.")
        }
        let forwards = (fields["SSHForwardedPorts"] ?? "").split(separator: ",").map(String.init)
        var list: [PortForward] = []
        for text in forwards where !text.trimmingCharacters(in: .whitespaces).isEmpty {
            if let forward = Self.forward(text) { list.append(forward) } else { remarks.append("\(name): the tunnel “\(text)” could not be read.") }
        }
        if !list.isEmpty { item.forwards = list }
        return item
    }

    /// `ssh name`, with the options that MeiConnect knows. The name may come from `~/.ssh/config`.
    private func customSSH(_ command: String, _ name: String) throws -> Item {
        let unsupported = Reason(text: "runs its own command, which MeiConnect cannot do")
        var words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, (words.removeFirst() as NSString).lastPathComponent == "ssh",
              !command.contains(where: { "\"'\\|;&$`<>".contains($0) }) else { throw unsupported }
        var item = Item(type: .ssh, name: name)
        var forwards: [PortForward] = []
        while !words.isEmpty {
            let word = words.removeFirst()
            guard word.hasPrefix("-") else {
                guard item.host == nil else { throw unsupported }
                let parts = word.split(separator: "@", maxSplits: 1).map(String.init)
                item.host = parts.last
                if parts.count == 2 { item.settings.user = parts[0] }
                continue
            }
            guard let option = word.dropFirst().first, "plJLRD".contains(option) else { throw unsupported }
            let value = word.count > 2 ? String(word.dropFirst(2)) : (words.isEmpty ? "" : words.removeFirst())
            switch option {
            case "p": item.settings.port = Int(value)
            case "l": item.settings.user = value
            case "J": item.settings.transport = Transport(kind: .sshJump, jumpHost: value)
            default:
                guard let forward = PortForward.parse("-\(option) \(value)").forwards.first else { throw unsupported }
                forwards.append(forward)
            }
        }
        guard item.host != nil else { throw unsupported }
        if !forwards.isEmpty { item.forwards = forwards }
        return item
    }

    /// `45001L=10.0.0.5:3389`, `9000R=localhost:80` or `1080D`, perhaps with 4 or 6 in front for the IP version
    /// as in PuTTY (`4L45001`).
    static func forward(_ text: String) -> PortForward? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1).map(String.init)
        guard let source = parts.first, let letter = source.first(where: \.isLetter),
              let location: ForwardLocation = ["L": .local, "R": .remote, "D": .dynamic][letter.uppercased()] else { return nil }
        let sides = source.split(separator: letter, omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2 else { return nil }
        let version = sides[1].isEmpty ? "" : sides[0]
        guard let port = Int(sides[1].isEmpty ? sides[0] : sides[1]),
              let ip: ForwardIPProtocol = ["": .auto, "4": .ipv4, "6": .ipv6][version] else { return nil }
        let forward = PortForward(location: location, sourcePort: port,
                                  destination: location == .dynamic ? nil : parts.count > 1 ? parts[1] : nil, ipProtocol: ip)
        return forward.sshArguments == nil ? nil : forward
    }

    private mutating func rdp(_ fields: Fields, _ name: String) throws -> Item {
        guard let host = Self.text(fields, "URI") else { throw Reason(text: "has no address") }
        var item = Item(type: .rdp, name: name, host: host)
        item.settings = login(fields)
        item.settings.port = port(fields, "RDPPort", standard: 3389)
        var options = RDPOptions()
        if fields["RedirectClipboard"]?.lowercased() == "false" { options.clipboard = false }
        if Self.flag(fields, "RedirectDrives") {
            let all = (fields["Drives"] ?? "").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let there = all.filter(isThere)
            missingFolders.formUnion(Set(all).subtracting(there))
            if !there.isEmpty { options.folders = there }
        }
        if !options.isEmpty { item.rdp = options }
        noteGateway(fields, "GatewayUsageMethod", name)
        noteGateway(fields, "SecureGatewayUsageMode", name)
        return item
    }

    private mutating func noteGateway(_ fields: Fields, _ key: String, _ name: String) {
        if let mode = Self.text(fields, key), mode != "0" {
            remarks.append("\(name): its gateway was left out. Set it under Transport.")
        }
    }

    // MARK: - Logins

    private mutating func addCredential(_ fields: Fields) {
        var credential = Credential(name: Self.text(fields, "Name") ?? "Unnamed")
        credential.username = Self.text(fields, "UserName")
        credential.keyPath = Self.keyPath(fields["PrivateKeyPath"])
        if credential.keyPath == nil, fields["PrivateKeyMode"] == "2", Self.text(fields, "PrivateKeyContent") != nil {
            remarks.append("\(credential.name): its private key is stored inside the Royal TSX document and was left out. Choose the key file.")
        }
        credentials.append(credential)
        if Self.text(fields, "Password") != nil || Self.text(fields, "Passphrase") != nil { needPassword.insert(credential.id) }
        if let id = fields["ID"] { royalCredentials[id] = credential.id }
    }

    /// Modes: 2 is a login of its own, 3 a credential by id, 4 a credential by name.
    private mutating func login(_ fields: Fields) -> Settings {
        var settings = Settings()
        guard !Self.flag(fields, "CredentialFromParent") else { return settings }
        switch fields["CredentialMode"] {
        case "3": settings.credential = fields["CredentialId"].flatMap { royalCredentials[$0] }
        case "4":
            let name = Self.text(fields, "CredentialName")
            settings.credential = credentials.first { $0.name == name }?.id
        case "2":
            let user = Self.text(fields, "CredentialUsername")
            let key = Self.keyPath(fields["CredentialKeyFile"]) ?? Self.keyPath(fields["PrivateKeyPath"])
            let secret = ["CredentialPassword", "CredentialPassphrase", "Passphrase"].compactMap { Self.text(fields, $0) }.joined(separator: " ")
            guard key != nil || !secret.isEmpty else {
                settings.user = user
                return settings
            }
            settings.credential = inlineCredential(user: user, key: key, secret: secret, connection: Self.text(fields, "Name"))
        default: break
        }
        return settings
    }

    /// Connections share a credential when user name, key and password are the same. The password
    /// stays unreadable, but two that differ must not end up as one.
    private mutating func inlineCredential(user: String?, key: String?, secret: String, connection: String?) -> String {
        let shared = "\(user ?? "")\n\(key ?? "")\n\(secret)"
        if let id = inlineCredentials[shared] { return id }
        let parts = [user, key.map { ($0 as NSString).lastPathComponent }].compactMap { $0 }.joined(separator: ", ")
        var first = parts.isEmpty ? "Login" : parts
        if !secret.isEmpty, let connection { first += " (\(connection))" }
        var name = first, number = 2
        while credentials.contains(where: { $0.name == name }) {
            name = "\(first) \(number)"
            number += 1
        }
        let credential = Credential(name: name, username: user, keyPath: key)
        credentials.append(credential)
        inlineCredentials[shared] = credential.id
        if !secret.isEmpty { needPassword.insert(credential.id) }
        return credential.id
    }

    // MARK: - Fields

    private static func text(_ fields: Fields, _ key: String) -> String? {
        let value = fields[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    private static func flag(_ fields: Fields, _ key: String) -> Bool { fields[key]?.lowercased() == "true" }

    private func port(_ fields: Fields, _ key: String, standard: Int) -> Int? {
        guard let port = Int(fields[key] ?? ""), (1...65535).contains(port), port != standard else { return nil }
        return port
    }

    private static func keyPath(_ value: String?) -> String? {
        let path = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return path.isEmpty ? nil : (path as NSString).abbreviatingWithTildeInPath
    }

    private static func notes(_ fields: Fields) -> String? {
        let notes = text(fields, "Notes").flatMap { $0.contains("<") || $0.hasPrefix("{\\rtf") ? nil : $0 }
        let all = [text(fields, "Description"), notes].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }
}

/// Collects the objects directly below the root element, each with the text of its fields.
private final class RecordReader: NSObject, XMLParserDelegate {
    var root: String?
    var records: [(type: String, fields: [String: String])] = []
    private var depth = 0
    private var field = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        switch depth {
        case 1: root = name
        case 2: records.append((name, [:]))
        case 3: field = ""
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters text: String) { if depth == 3 { field += text } }

    func parser(_ parser: XMLParser, foundCDATA data: Data) { if depth == 3 { field += String(decoding: data, as: UTF8.self) } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 3, !records.isEmpty { records[records.count - 1].fields[name] = field }
        depth -= 1
    }
}

extension MeiDocument {
    /// Puts everything from an import into a new folder, and adds its credentials.
    public mutating func add(_ royal: RoyalImport, folderName: String) {
        items.append(Item(type: .folder, name: folderName, children: royal.items))
        var names = Set(credentials.map(\.name))
        for var credential in royal.credentials {
            if names.contains(credential.name) { credential.name += " (Royal TSX)" }
            names.insert(credential.name)
            credentials.append(credential)
        }
    }
}
