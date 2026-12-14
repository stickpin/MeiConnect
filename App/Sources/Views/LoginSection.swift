import AppKit
import MeiConnectCore
import SwiftUI

/// The login in an item's editor while it is being edited. Typed passwords are stored
/// when the item is saved, and only then.
struct LoginDraft: Equatable {
    enum Choice: Hashable {
        case inherit, own
        case saved(String)
    }

    var choice: Choice
    var username: String
    var keyPath: String
    var password = ""
    var passphrase = ""
    var hasPassword: Bool
    var hasPassphrase: Bool
    /// Set by Remove. A password that is only missing on this Mac keeps its name in the document.
    var removesPassword = false
    var removesPassphrase = false
    /// A user name beside a credential, or beside what the folder provides.
    var otherUser: String

    /// - Parameter inheritsLogin: whether folders or the document provide a login.
    init(_ settings: ItemSettings, inheritsLogin: Bool, hasSecret: (String?) -> Bool) {
        let user = settings.user ?? ""
        let login = settings.login
        if let id = settings.credential {
            choice = .saved(id)
        } else if login != nil || !inheritsLogin {
            choice = .own
        } else {
            choice = .inherit
        }
        let isOwn = choice == .own
        username = isOwn ? (user.isEmpty ? login?.username ?? "" : user) : ""
        keyPath = login?.keyPath ?? ""
        hasPassword = hasSecret(login?.secretRef)
        hasPassphrase = hasSecret(login?.passphraseRef)
        otherUser = isOwn ? "" : user
    }

    /// Writes the login into `settings`.
    /// - Parameter sharedRefs: stored passwords that other connections use too, such as after duplicating one.
    /// - Returns: the typed passwords, to be stored under their names.
    func apply(to settings: inout ItemSettings, inheritsLogin: Bool, sharedRefs: Set<String>) -> [String: String] {
        var secrets: [String: String] = [:]
        let old = settings.login
        settings.credential = nil
        settings.login = nil
        settings.user = otherUser.isEmpty ? nil : otherUser
        switch choice {
        case .inherit: break
        case .saved(let id): settings.credential = id
        case .own:
            settings.user = nil
            var login = Credential(id: old?.id ?? Item.newID(), name: "", username: username.isEmpty ? nil : username,
                                   keyPath: keyPath.trimmingCharacters(in: .whitespaces).isEmpty ? nil : keyPath)
            login.secretRef = Self.name(password, keep: !removesPassword, old: old?.secretRef, kind: "password", sharedRefs, &secrets)
            if login.hasKey {
                login.passphraseRef = Self.name(passphrase, keep: !removesPassphrase, old: old?.passphraseRef, kind: "passphrase", sharedRefs, &secrets)
            }
            // An empty login still means something when there is one to inherit: not to use that.
            if inheritsLogin || login != Credential(id: login.id, name: "") { settings.login = login }
        }
        return secrets
    }

    private static func name(_ secret: String, keep: Bool, old: String?, kind: String, _ sharedRefs: Set<String>,
                             _ secrets: inout [String: String]) -> String? {
        guard !secret.isEmpty else { return keep ? old : nil }
        let ref = old.flatMap { sharedRefs.contains($0) ? nil : $0 } ?? "login-\(Item.newID())-\(kind)"
        secrets[ref] = secret
        return ref
    }
}

struct LoginSection: View {
    @Binding var draft: LoginDraft
    @Binding var port: Int?
    let type: ItemType
    let credentials: [Credential]
    let inherited: ItemSettings
    /// What the inherited login is called, if there is one.
    let inheritedLogin: String?
    let portPrompt: Text
    let storedText: String
    /// RDP needs a key only for a jump host.
    let showsKey: Bool

    var body: some View {
        Section(type == .folder ? "Login for items inside" : "Login") {
            Picker("Log in with", selection: choice) {
                if inheritedLogin != nil || draft.choice == .inherit {
                    Text("Inherit (\(inheritedLogin ?? "none"))").tag(LoginDraft.Choice.inherit)
                }
                Text("User name and password").tag(LoginDraft.Choice.own)
                if !credentials.isEmpty {
                    Divider()
                    ForEach(credentials) { Text($0.name).tag(LoginDraft.Choice.saved($0.id)) }
                }
            }
            if draft.choice == .own {
                TextField("User name", text: $draft.username,
                          prompt: Text(inherited.user.map { "\($0) (inherited)" } ?? (type == .rdp ? "user or DOMAIN\\user" : "")))
                secret("Password", $draft.password, draft.hasPassword, $draft.removesPassword, empty: type == .folder ? "optional" : "asks when empty")
                if showsKey {
                    HStack {
                        TextField("Key file", text: $draft.keyPath, prompt: Text("optional, such as ~/.ssh/id_ed25519"))
                        Button("Choose…") { KeyFilePanel.choose().map { draft.keyPath = $0 } }
                    }
                    if !key.isEmpty {
                        if !FileManager.default.fileExists(atPath: (key as NSString).expandingTildeInPath) {
                            Label("This file does not exist.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                        secret("Passphrase", $draft.passphrase, draft.hasPassphrase, $draft.removesPassphrase, empty: "optional")
                    }
                }
            } else if !draft.otherUser.isEmpty {
                HStack {
                    TextField("Other user name", text: $draft.otherUser)
                    Button("Remove") { draft.otherUser = "" }
                }
            }
            TextField("Port", text: $port.asText, prompt: portPrompt)
        }
    }

    private var key: String { draft.keyPath.trimmingCharacters(in: .whitespaces) }

    /// Changing from a credential to an own login starts with its user name and key.
    private var choice: Binding<LoginDraft.Choice> {
        Binding(get: { draft.choice }, set: { new in
            if new == .own, draft.username.isEmpty, draft.keyPath.isEmpty, case .saved(let id) = draft.choice,
               let credential = credentials.first(where: { $0.id == id }) {
                draft.username = draft.otherUser.isEmpty ? credential.username ?? "" : draft.otherUser
                draft.keyPath = credential.keyPath ?? ""
                draft.otherUser = ""
            }
            draft.choice = new
        })
    }

    private func secret(_ label: String, _ text: Binding<String>, _ exists: Bool, _ removes: Binding<Bool>, empty: String) -> some View {
        let isStored = exists && !removes.wrappedValue
        return HStack {
            SecureField(label, text: text, prompt: Text(isStored ? storedText : empty))
            if isStored { Button("Remove") { removes.wrappedValue = true } }
        }
    }
}

enum KeyFilePanel {
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}
