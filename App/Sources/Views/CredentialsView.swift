import AppKit
import MeiConnectCore
import SwiftUI

/// A document's credentials and AWS access keys: the list on the left, the selected one on the right.
struct CredentialsEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    enum Start {
        case first
        /// An AWS key, or a new one.
        case awsKey(String?)
    }

    let documentID: String
    var start = Start.first
    @State private var search = ""
    /// The credential being edited. A new one is only in the document once it is saved.
    @State private var draft: Credential?
    /// The same for an AWS access key. Only one of the two is set; `password` is then its secret.
    @State private var awsDraft: AWSKey?
    @State private var password = ""
    @State private var passphrase = ""
    @State private var hasStoredPassword = false
    @State private var hasStoredPassphrase = false
    @FocusState private var nameFocused: Bool

    private var document: MeiDocument? { model.document(id: documentID)?.document }
    private var credentials: [Credential] { document?.credentials ?? [] }
    private var saved: Credential? { credentials.first { $0.id == draft?.id } }
    private var isNew: Bool { draft != nil && saved == nil }
    private var awsKeys: [AWSKey] { document?.awsKeys ?? [] }
    private var savedAWS: AWSKey? { awsKeys.first { $0.id == awsDraft?.id } }

    private var hasChanges: Bool {
        if let awsDraft { return !password.isEmpty || awsDraft != (savedAWS ?? AWSKey(id: awsDraft.id, name: "")) }
        guard let draft else { return false }
        return !password.isEmpty || !passphrase.isEmpty || draft != (saved ?? Credential(id: draft.id, name: ""))
    }

    private var canSave: Bool {
        if let awsDraft {
            guard !awsDraft.accessKeyID.isEmpty, !password.isEmpty || awsDraft.secretRef != nil else { return false }
        }
        return hasChanges && !((draft?.name ?? awsDraft?.name)?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "key.horizontal").font(.system(size: 22)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Credentials").font(.title3.weight(.semibold))
                    Text("Logins and AWS access keys that the connections in “\(document?.name ?? "")” can use").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 250)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if document?.singleUseCredentials.isEmpty == false {
                    Button("Move Into Connections…") { moveSingleUse() }
                        .help("Put credentials that only one connection uses into that connection")
                }
                if hasChanges { Text("Unsaved changes").foregroundStyle(.secondary) }
                Spacer()
                Button("Revert") { awsDraft == nil ? load(saved) : loadAWS(savedAWS) }.disabled(!hasChanges)
                Button("Save") { save() }.keyboardShortcut(hasChanges ? .defaultAction : nil).disabled(!canSave)
                Button("Done") { if settleChanges() { dismiss() } }.keyboardShortcut(hasChanges ? nil : .defaultAction)
            }
            .padding(14)
        }
        .resizableWindow("credentials", min: CGSize(width: 760, height: 500), first: CGSize(width: 880, height: 620))
        .onAppear {
            switch start {
            case .first: credentials.isEmpty ? loadAWS(awsKeys.first) : load(credentials.first)
            case .awsKey(let id): id == nil ? addNewAWS() : loadAWS(awsKeys.first { $0.id == id })
            }
        }
        .onExitCommand { if settleChanges() { dismiss() } }
    }

    // MARK: - List

    private var shown: [Credential] {
        let found = credentials.filter { cred in
            search.isEmpty || [cred.name, cred.username ?? "", cred.keyPath ?? ""].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        return isNew ? found + [draft!] : found
    }

    private var shownAWS: [AWSKey] {
        let found = awsKeys.filter { key in
            search.isEmpty || [key.name, key.accessKeyID].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        return awsDraft != nil && savedAWS == nil ? found + [awsDraft!] : found
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            SearchField(text: $search).padding(10)
            List(selection: Binding(get: { draft?.id ?? awsDraft?.id }, set: select)) {
                Section("Logins") {
                    ForEach(shown) { cred in
                        let selected = cred.id == draft?.id
                        CredentialRow(credential: cred, isSelected: selected)
                            .tag(cred.id)
                            .listRowBackground(SelectionBackground(isSelected: selected))
                    }
                }
                Section("AWS access keys") {
                    ForEach(shownAWS) { key in
                        let selected = key.id == awsDraft?.id
                        VStack(alignment: .leading, spacing: 1) {
                            Text(key.name.isEmpty ? "New access key" : key.name).lineLimit(1)
                            Text(key.accessKeyID).font(.caption).opacity(0.7).lineLimit(1)
                        }
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.vertical, 3)
                        .tag(key.id)
                        .listRowBackground(SelectionBackground(isSelected: selected))
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack(spacing: 4) {
                Menu {
                    Button("New Login") { addNew() }
                    Button("New AWS Access Key") { addNewAWS() }
                } label: {
                    Image(systemName: "plus").frame(width: 24, height: 20)
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New credential")
                Button { deleteSelected() } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .help("Delete the selected credential")
                    .disabled(draft == nil && awsDraft == nil)
                Spacer()
                Text("\(credentials.count + awsKeys.count)").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func select(_ id: String?) {
        guard let id, id != draft?.id, id != awsDraft?.id, settleChanges() else { return }
        if let key = awsKeys.first(where: { $0.id == id }) { return loadAWS(key) }
        load(credentials.first { $0.id == id })
    }

    // MARK: - Form

    @ViewBuilder
    private var detail: some View {
        if draft != nil {
            Form {
                Section("General") {
                    TextField("Name", text: field(\.name), prompt: Text("such as Production admin")).focused($nameFocused)
                }
                Section("Credentials") {
                    TextField("User name", text: field(\.username).orEmpty, prompt: Text("user or DOMAIN\\user"))
                    HStack {
                        SecureField("Password", text: $password, prompt: secretPrompt(hasStoredPassword))
                        if hasStoredPassword {
                            Button("Remove") { removePassword() }.help("Remove the stored password")
                        }
                    }
                }
                Section {
                    HStack {
                        TextField("Key file", text: field(\.keyPath).orEmpty, prompt: Text("optional, such as ~/.ssh/id_ed25519"))
                        Button("Choose…") { chooseKey() }
                    }
                    if keyIsMissing {
                        Label("This file does not exist.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    HStack {
                        SecureField("Passphrase", text: $passphrase, prompt: secretPrompt(hasStoredPassphrase))
                            .disabled(draft?.hasKey != true)
                        if hasStoredPassphrase {
                            Button("Remove") { removePassphrase() }.help("Remove the stored passphrase")
                        }
                    }
                } header: {
                    Text("SSH private key")
                } footer: {
                    Text("With a key and a password, SSH tries the key first and then the password, so servers that require both work too. \(document?.keepsSecrets == true ? "Passwords are kept in this encrypted file." : "Passwords are kept in your macOS Keychain, never in the document file.")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !isNew {
                    Section("Used by") {
                        Text(users.isEmpty ? "Nothing yet" : users.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .id(draft?.id)
        } else if awsDraft != nil {
            awsForm
        } else {
            VStack(spacing: 10) {
                Text(credentials.isEmpty ? "No credentials yet" : "No credential selected").foregroundStyle(.secondary)
                Button("New Login") { addNew() }
                Button("New AWS Access Key") { addNewAWS() }
            }
        }
    }

    private var awsForm: some View {
        Form {
            Section("General") {
                TextField("Name", text: awsField(\.name), prompt: Text("such as Production")).focused($nameFocused)
            }
            Section {
                TextField("Access Key ID", text: awsField(\.accessKeyID), prompt: Text("AKIA…"))
                SecureField("Secret Access Key", text: $password, prompt: Text(hasStoredPassword ? document?.storedText ?? "" : "required"))
                TextField("Region", text: awsField(\.region).orEmpty, prompt: Text("such as eu-central-1"))
            } header: {
                Text("AWS access key")
            } footer: {
                Text("For connections over AWS SSM. Choose it under AWS in a connection, or in a folder for everything inside. A connection or folder can set another region. MeiConnect does not read ~/.aws.\n\(document?.keepsSecrets == true ? "The secret is kept in this encrypted file." : "The secret is kept in your macOS Keychain, never in the document file.")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if savedAWS != nil {
                Section("Used by") {
                    Text(users.isEmpty ? "Nothing yet" : users.joined(separator: ", ")).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .id(awsDraft?.id)
    }

    private func awsField<T>(_ keyPath: WritableKeyPath<AWSKey, T>) -> Binding<T> {
        Binding(get: { (awsDraft ?? AWSKey(name: ""))[keyPath: keyPath] }, set: { awsDraft?[keyPath: keyPath] = $0 })
    }

    private func field<T>(_ keyPath: WritableKeyPath<Credential, T>) -> Binding<T> {
        Binding(get: { (draft ?? Credential(name: ""))[keyPath: keyPath] }, set: { draft?[keyPath: keyPath] = $0 })
    }

    private func secretPrompt(_ isStored: Bool) -> Text {
        Text(isStored ? document?.storedText ?? "" : "optional")
    }

    private var keyIsMissing: Bool {
        guard let draft, draft.hasKey, let path = draft.keyPath?.trimmingCharacters(in: .whitespaces) else { return false }
        return !FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath)
    }

    /// The document, folders and connections that name this credential themselves.
    private var users: [String] {
        guard let document, let id = draft?.id ?? awsDraft?.id else { return [] }
        func uses(_ settings: ItemSettings) -> Bool { settings.credential == id || settings.awsKey == id }
        var names = uses(document.settings) ? ["Whole document"] : []
        func walk(_ items: [Item]) {
            for item in items {
                if uses(item.settings) { names.append(item.name) }
                walk(item.children ?? [])
            }
        }
        walk(document.items)
        return names
    }

    // MARK: - Changes

    private func load(_ cred: Credential?) {
        draft = cred
        awsDraft = nil
        password = ""
        passphrase = ""
        hasStoredPassword = document?.hasSecret(cred?.secretRef) ?? false
        hasStoredPassphrase = document?.hasSecret(cred?.passphraseRef) ?? false
    }

    private func loadAWS(_ key: AWSKey?) {
        load(nil)
        awsDraft = key
        hasStoredPassword = document?.hasSecret(key?.secretRef) ?? false
    }

    private func addNewAWS() {
        guard settleChanges() else { return }
        search = ""
        loadAWS(AWSKey(name: ""))
        nameFocused = true
    }

    private func addNew() {
        guard settleChanges() else { return }
        search = ""
        load(Credential(name: ""))
        nameFocused = true
    }

    /// Asks about unsaved changes before the form shows something else. False to stay.
    private func settleChanges() -> Bool {
        guard hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes to “\(displayName)”?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard canSave else {
                nameFocused = true
                return false
            }
            return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    private var displayName: String { (draft?.name ?? awsDraft?.name).map { $0.isEmpty ? "New credential" : $0 } ?? "" }

    @discardableResult
    private func save() -> Bool {
        if awsDraft != nil { return saveAWS() }
        guard var cred = draft else { return false }
        var secrets: [String: String] = [:]
        do {
            if !password.isEmpty {
                // Never reuse the passphrase's Keychain item: migrated key credentials
                // keep their passphrase under the old "cred-<id>" name.
                var ref = cred.secretRef ?? "cred-\(cred.id)-password"
                if ref == cred.passphraseRef { ref = "cred-\(cred.id)-password" }
                secrets[ref] = password
                cred.secretRef = ref
            }
            if !passphrase.isEmpty, cred.hasKey {
                var ref = cred.passphraseRef ?? "cred-\(cred.id)-passphrase"
                if ref == cred.secretRef { ref = "cred-\(cred.id)-passphrase" }
                secrets[ref] = passphrase
                cred.passphraseRef = ref
            }
            try store(cred, secrets: secrets)
        } catch {
            return failed(error)
        }
        load(cred)
        return true
    }

    private func saveAWS() -> Bool {
        guard var key = awsDraft else { return false }
        key.accessKeyID = key.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        key.region = key.region?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = key.secretRef ?? "aws-\(key.id)-secret"
        key.secretRef = ref
        let secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try model.mutate(documentID, storing: secret.isEmpty ? [:] : [ref: secret]) { doc in
                if let index = doc.awsKeys.firstIndex(where: { $0.id == key.id }) {
                    doc.awsKeys[index] = key
                } else {
                    doc.awsKeys.append(key)
                }
            }
        } catch {
            return failed(error)
        }
        loadAWS(key)
        return true
    }

    private func failed(_ error: Error) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Could not save to the Keychain."
        alert.informativeText = error.localizedDescription
        alert.runModal()
        return false
    }

    private func store(_ cred: Credential, secrets: [String: String] = [:], removedSecrets: [String] = []) throws {
        try model.mutate(documentID, storing: secrets, removedSecrets: removedSecrets) { doc in
            if let index = doc.credentials.firstIndex(where: { $0.id == cred.id }) {
                doc.credentials[index] = cred
            } else {
                doc.credentials.append(cred)
            }
        }
    }

    /// Removes only the password, and leaves other edits in the form unsaved.
    private func removePassword() {
        guard var cred = saved, let ref = cred.secretRef else { return }
        cred.secretRef = nil
        draft?.secretRef = nil
        hasStoredPassword = false
        try? store(cred, removedSecrets: [ref])
    }

    private func removePassphrase() {
        guard var cred = saved, let ref = cred.passphraseRef else { return }
        cred.passphraseRef = nil
        draft?.passphraseRef = nil
        hasStoredPassphrase = false
        try? store(cred, removedSecrets: [ref])
    }

    private func deleteSelected() {
        let usage = users.isEmpty ? "" : users.count <= 5 ? " It is used by: \(users.joined(separator: ", "))."
            : " \(users.count) connections and folders use it, such as \(users.prefix(3).joined(separator: ", "))."
        if awsDraft != nil {
            if let key = savedAWS {
                guard Confirmation.agreeToDelete(key.name, message: "Its stored secret is deleted too." + usage) else { return }
                model.mutate(documentID) { $0.awsKeys.removeAll { $0.id == key.id } }
            }
            return loadAWS(awsKeys.first)
        }
        guard let cred = saved else { return load(credentials.first) }
        guard Confirmation.agreeToDelete(cred.name, message: "Its stored passwords are deleted too." + usage) else { return }
        let index = credentials.firstIndex { $0.id == cred.id } ?? 0
        model.mutate(documentID, removedSecrets: [cred.secretRef, cred.passphraseRef].compactMap { $0 }) {
            $0.credentials.removeAll { $0.id == cred.id }
        }
        load(credentials.isEmpty ? nil : credentials[min(index, credentials.count - 1)])
    }

    private func chooseKey() { KeyFilePanel.choose().map { draft?.keyPath = $0 } }

    /// Moves every credential that only one connection uses into that connection.
    private func moveSingleUse() {
        guard settleChanges() else { return }
        let count = document?.singleUseCredentials.count ?? 0
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Move 1 credential into its connection?" : "Move \(count) credentials into their connections?"
        alert.informativeText = "Only one connection uses each of them. User name, password and key then appear in the connection itself, and the credentials leave this list. The other \(credentials.count - count) stay here."
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.mutate(documentID) { $0.moveSingleUseCredentials() }
        load(credentials.first)
    }
}

private struct CredentialRow: View {
    let credential: Credential
    let isSelected: Bool

    private var subtitle: String {
        if let user = credential.username, !user.isEmpty { return user }
        if credential.hasKey { return ((credential.keyPath ?? "") as NSString).lastPathComponent }
        return "No user name"
    }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(credential.name.isEmpty ? "New credential" : credential.name).lineLimit(1)
                Text(subtitle).font(.caption).opacity(0.7).lineLimit(1)
            }
            Spacer(minLength: 4)
            if credential.hasPassword { Image(systemName: "ellipsis.rectangle").help("Password") }
            if credential.hasKey { Image(systemName: "key").help("SSH private key") }
        }
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .imageScale(.small)
        .padding(.vertical, 3)
    }
}
