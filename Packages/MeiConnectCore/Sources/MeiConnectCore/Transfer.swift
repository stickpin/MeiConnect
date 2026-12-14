import Foundation

/// An item on its way to another document, with the credentials, AWS keys and secrets it needs.
public struct Transfer: Sendable {
    public var item: Item
    var credentials: [Credential]
    var awsKeys: [AWSKey]
    /// What the item inherited where it comes from.
    var inherited: Settings
    var sourceName: String

    /// The stored secrets that the new document needs.
    public var secretRefs: [String] {
        MeiDocument(name: "", items: [item], credentials: credentials, awsKeys: awsKeys).secretRefs
    }
}

extension MeiDocument {
    /// Prepares an item for another document. Nothing changes in this one.
    public func transfer(of id: String) -> Transfer? {
        guard let item = item(withID: id) else { return nil }
        let inherited = inheritedSettings(for: id)
        var credentialIDs = Set([inherited.credential].compactMap { $0 })
        var keyIDs = Set([inherited.aws?.key].compactMap { $0 })
        func walk(_ item: Item) {
            if let id = item.settings.credential { credentialIDs.insert(id) }
            if let id = item.settings.aws?.key { keyIDs.insert(id) }
            (item.children ?? []).forEach(walk)
        }
        walk(item)
        return Transfer(item: item, credentials: credentials.filter { credentialIDs.contains($0.id) },
                        awsKeys: awsKeys.filter { keyIDs.contains($0.id) }, inherited: inherited, sourceName: name)
    }

    /// Adds an item from another document, so that it connects as it did there: settings that it
    /// inherited and would not inherit here are written into it.
    /// - Parameters:
    ///   - secrets: the values of the transfer's `secretRefs`, as far as they are known.
    ///   - known: reads a secret of this document, to find credentials that are here already.
    /// - Returns: the item's id here, and the secrets to store under their new names.
    public mutating func add(_ transfer: Transfer, at place: DropPlace, newIDs: Bool, secrets: [String: String],
                             known: (String) -> String?) -> (id: String, secrets: [String: String])? {
        var item = transfer.item
        var stored: [String: String] = [:]
        var refs: [String: String] = [:]
        // A secret that is not on this Mac keeps its name, so it works again where it is.
        func move(_ ref: String?) -> String? {
            guard let ref, let value = secrets[ref] else { return ref }
            let new = refs[ref] ?? "moved-\(Item.newID())"
            refs[ref] = new
            stored[new] = value
            return new
        }
        func sameSecret(_ theirs: String?, _ mine: String?) -> Bool {
            theirs == mine || (theirs.flatMap { secrets[$0] }).map { $0 == mine.flatMap(known) } ?? false
        }
        func freeName(_ name: String, _ used: [String]) -> String {
            used.contains(name) ? renamed(name) : name
        }
        func renamed(_ name: String) -> String { "\(name) (\(transfer.sourceName))" }

        // Only what is used in the end is added, see below.
        var credentialIDs: [String: String] = [:]
        var newCredentials: [Credential] = []
        for var credential in transfer.credentials {
            let old = credential.id
            if let same = credentials.first(where: {
                [credential.name, renamed(credential.name)].contains($0.name) && $0.username == credential.username && $0.keyPath == credential.keyPath
                    && sameSecret(credential.secretRef, $0.secretRef) && sameSecret(credential.passphraseRef, $0.passphraseRef)
            }) {
                credentialIDs[old] = same.id
                continue
            }
            credential.id = Item.newID()
            credential.name = freeName(credential.name, credentials.map(\.name))
            credentialIDs[old] = credential.id
            newCredentials.append(credential)
        }
        var keyIDs: [String: String] = [:]
        var newKeys: [AWSKey] = []
        for var key in transfer.awsKeys {
            let old = key.id
            if let same = awsKeys.first(where: {
                $0.accessKeyID == key.accessKeyID && $0.region == key.region && sameSecret(key.secretRef, $0.secretRef)
            }) {
                keyIDs[old] = same.id
                continue
            }
            key.id = Item.newID()
            key.name = freeName(key.name, awsKeys.map(\.name))
            keyIDs[old] = key.id
            newKeys.append(key)
        }
        func translate(_ settings: inout Settings) {
            settings.credential = settings.credential.flatMap { credentialIDs[$0] }
            if let key = settings.awsKey { settings.awsKey = keyIDs[key] }
        }

        func renew(_ item: inout Item) {
            if newIDs || self.item(withID: item.id) != nil { item.id = Item.newID() }
            translate(&item.settings)
            for index in (item.children ?? []).indices { renew(&item.children![index]) }
        }
        renew(&item)
        var there = transfer.inherited
        translate(&there)

        let added = item.id
        switch place {
        case .into(let folder): guard insert(item, into: folder) else { return nil }
        case .before(let sibling): guard Self.insert(item, next: sibling, offset: 0, in: &items) else { return nil }
        case .after(let sibling): guard Self.insert(item, next: sibling, offset: 1, in: &items) else { return nil }
        case .top: items.insert(item, at: 0)
        case .bottom: items.append(item)
        }

        // Fill in what it no longer inherits.
        let before = item.settings.merged(over: there)
        let now = item.settings.merged(over: inheritedSettings(for: added))
        if before.credential != now.credential || before.login != now.login, before.credential != nil || before.login != nil {
            item.settings.credential = before.credential
            item.settings.login = before.login
        }
        if before.user != now.user { item.settings.user = before.user ?? item.settings.user }
        if before.port != now.port { item.settings.port = before.port ?? item.settings.port }
        if before.transport != now.transport { item.settings.transport = before.transport ?? Transport.direct }
        if before.awsKey != now.awsKey { item.settings.awsKey = before.awsKey ?? item.settings.awsKey }
        if before.awsRegion != now.awsRegion { item.settings.awsRegion = before.awsRegion ?? item.settings.awsRegion }

        func storeLogins(_ item: inout Item) {
            if var login = item.settings.login {
                login.secretRef = move(login.secretRef)
                login.passphraseRef = move(login.passphraseRef)
                item.settings.login = login
            }
            for index in (item.children ?? []).indices { storeLogins(&item.children![index]) }
        }
        storeLogins(&item)
        update(item)

        var usedCredentials = Set<String>(), usedKeys = Set<String>()
        func collect(_ item: Item) {
            if let id = item.settings.credential { usedCredentials.insert(id) }
            if let id = item.settings.awsKey { usedKeys.insert(id) }
            (item.children ?? []).forEach(collect)
        }
        collect(item)
        for var credential in newCredentials where usedCredentials.contains(credential.id) {
            credential.secretRef = move(credential.secretRef)
            credential.passphraseRef = move(credential.passphraseRef)
            credentials.append(credential)
        }
        for var key in newKeys where usedKeys.contains(key.id) {
            key.secretRef = move(key.secretRef)
            awsKeys.append(key)
        }
        return (added, stored)
    }
}
