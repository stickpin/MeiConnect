import AppKit
import MeiConnectCore
import SwiftUI

struct EditorSheet: View {
    let request: EditorRequest

    var body: some View {
        switch request {
        case .item(let ref, let item, let isNew):
            ItemEditorView(ref: ref, original: item, isNew: isNew)
        case .document(let id):
            DocumentEditorView(documentID: id)
        case .credentials(let id):
            CredentialsEditorView(documentID: id)
        case .protection(let id):
            ProtectionView(documentID: id)
        case .unlock(let closed):
            UnlockView(closed: closed)
        case .royalImport(let royal):
            RoyalImportView(royal: royal)
        }
    }
}

// MARK: - Binding helpers

extension Binding where Value == String? {
    /// Edits an optional string as text; an empty field means "inherit".
    var orEmpty: Binding<String> {
        Binding<String>(
            get: { wrappedValue ?? "" },
            set: { wrappedValue = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        )
    }
}

extension Binding where Value == Int? {
    var asText: Binding<String> {
        Binding<String>(
            get: { wrappedValue.map(String.init) ?? "" },
            set: { wrappedValue = Int($0.trimmingCharacters(in: .whitespaces)) }
        )
    }
}

/// Transport choice including "inherit from folder".
enum TransportChoice: String, CaseIterable, Identifiable {
    case inherit, direct, sshJump, ssm
    var id: String { rawValue }
    var label: String {
        switch self {
        case .inherit: return "Inherit"
        case .direct: return "Direct"
        case .sshJump: return "SSH jump host"
        case .ssm: return "AWS SSM"
        }
    }
}

// MARK: - Item editor

struct ItemEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let ref: NodeRef
    let original: Item
    let isNew: Bool
    /// The item as the form first showed it.
    private let start: Item
    @State private var item: Item
    @State private var pasteMessage: String?
    /// The login as the form first showed it, and as it is now.
    @State private var startLogin: LoginDraft?
    @State private var changedLogin: LoginDraft?
    @State private var keychainError: String?

    init(ref: NodeRef, original: Item, isNew: Bool) {
        self.ref = ref
        self.original = original
        self.isNew = isNew
        var start = original
        // Early tunnel items held one forward in their own fields; edit it as a list row.
        if start.type == .tunnel, (start.forwards ?? []).isEmpty, let legacy = start.tunnel?.legacyForward {
            start.forwards = [legacy]
            start.tunnel?.localPort = nil
            start.tunnel?.remoteHost = nil
            start.tunnel?.remotePort = nil
        }
        self.start = start
        _item = State(initialValue: start)
    }

    private var document: MeiDocument? { model.document(id: ref.documentID)?.document }

    /// What this item would get from its folders if a field is left empty.
    private var inherited: ItemSettings {
        guard let doc = document else { return ItemSettings() }
        if isNew {
            return ref.itemID.map { doc.effectiveSettings(for: $0) } ?? doc.settings
        }
        return doc.inheritedSettings(for: item.id)
    }

    private var inheritedLogin: String? {
        inherited.login.map { $0.username ?? "folder’s login" } ?? document?.credential(withID: inherited.credential)?.name
    }

    private var login: Binding<LoginDraft> {
        Binding(get: { changedLogin ?? startLogin ?? firstLogin }, set: { changedLogin = $0 })
    }

    private var firstLogin: LoginDraft { LoginDraft(start.settings, inheritsLogin: inheritedLogin != nil, hasSecret: { document?.hasSecret($0) ?? false }) }

    private func save() {
        var item = item
        var secrets: [String: String] = [:]
        if let changedLogin, changedLogin != startLogin {
            var others = document
            if !isNew { others?.remove(id: item.id) }
            secrets = changedLogin.apply(to: &item.settings, inheritsLogin: inheritedLogin != nil, sharedRefs: Set(others?.secretRefs ?? []))
        }
        if isNew || item != start || !secrets.isEmpty {
            do {
                try model.commit(item, ref: ref, isNew: isNew, secrets: secrets)
            } catch {
                keychainError = "Could not save to the Keychain: \(error.localizedDescription)"
                return
            }
        }
        dismiss()
    }

    private var effectiveTransport: Transport? { item.settings.transport ?? inherited.transport }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TypeBadge(text: item.type.badge, color: item.type.color)
                Text(isNew ? "New \(item.type == .folder ? "folder" : "connection")" : "Edit \(original.name)")
                    .font(.headline)
                Spacer()
            }
            .padding()

            Form {
                Section("General") {
                    TextField("Name", text: $item.name)
                    if item.type.isConnection {
                        TextField("Host", text: $item.host.orEmpty,
                                  prompt: Text(effectiveTransport?.kind == .ssm ? "optional with SSM" : "hostname or IP"))
                    }
                    TextField("Notes", text: $item.notes.orEmpty, axis: .vertical)
                        .lineLimit(1...3)
                }

                transportSection

                LoginSection(draft: login, port: $item.settings.port, type: item.type, credentials: document?.credentials ?? [],
                             inherited: inherited, inheritedLogin: inheritedLogin,
                             portPrompt: prompt(inherited.port.map(String.init), fallback: String(item.type.defaultPort)),
                             readSecret: { document?.readSecret($0) },
                             showsKey: item.type != .rdp || effectiveTransport?.kind == .sshJump || !login.wrappedValue.keyPath.isEmpty)

                // A folder's values are for the connections in it.
                if item.type == .folder || item.usesAWS(with: effectiveTransport) {
                    AWSSection(settings: $item.settings, documentID: ref.documentID, inherited: inherited.aws)
                }

                if item.type == .rdp {
                    RDPOptionsSection(options: $item.rdp)
                }

                if item.type == .tunnel {
                    tunnelSection
                }

                if item.type == .ssh || item.type == .tunnel {
                    forwardsSection
                }
            }
            .formStyle(.grouped)

            HStack {
                if let error = keychainError ?? validationError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(validationError != nil)
            }
            .padding()
        }
        .resizableWindow("itemEditor", min: CGSize(width: 780, height: 560), first: CGSize(width: 840, height: 740))
        .onAppear { startLogin = firstLogin }
    }

    private var transportChoice: Binding<TransportChoice> {
        Binding(
            get: {
                switch item.settings.transport?.kind {
                case nil: return .inherit
                case .direct: return .direct
                case .sshJump: return .sshJump
                case .ssm: return .ssm
                }
            },
            set: { choice in
                let old = item.settings.transport
                switch choice {
                case .inherit: item.settings.transport = nil
                case .direct: item.settings.transport = Transport(kind: .direct)
                case .sshJump: item.settings.transport = Transport(kind: .sshJump, jumpHost: old?.jumpHost)
                case .ssm: item.settings.transport = Transport(kind: .ssm, target: old?.target, ssmMode: old?.ssmMode ?? .ssh)
                }
            }
        )
    }

    private func transportBinding<T>(_ keyPath: WritableKeyPath<Transport, T?>) -> Binding<T?> {
        Binding(
            get: { item.settings.transport?[keyPath: keyPath] },
            set: { value in
                var transport = item.settings.transport ?? inherited.transport ?? Transport(kind: .direct)
                transport[keyPath: keyPath] = value
                item.settings.transport = transport
            }
        )
    }

    private var transportSection: some View {
        Section("Transport") {
            Picker("Connect through", selection: transportChoice) {
                ForEach(TransportChoice.allCases) { choice in
                    Text(choice == .inherit ? inheritLabel(transportText(inherited.transport, type: .ssh)) : choice.label)
                        .tag(choice)
                }
            }
            switch effectiveTransport?.kind ?? .direct {
            case .direct:
                EmptyView()
            case .sshJump:
                TextField("Jump host", text: transportBinding(\.jumpHost).orEmpty, prompt: Text("user@bastion:22"))
            case .ssm:
                TextField("Target instance", text: transportBinding(\.target).orEmpty, prompt: Text("i-0123456789abcdef0"))
                if item.type == .ssh || item.type == .folder {
                    Picker("SSM mode", selection: transportBinding(\.ssmMode)) {
                        Text("SSH over SSM").tag(Optional(SSMMode.ssh))
                        Text("Session Manager shell").tag(Optional(SSMMode.shell))
                    }
                }
                Text("MeiConnect starts the session itself, with the access key chosen under AWS below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var forwards: Binding<[PortForward]> {
        Binding(get: { item.forwards ?? [] }, set: { item.forwards = $0.isEmpty ? nil : $0 })
    }

    private var isSSMShell: Bool {
        effectiveTransport?.kind == .ssm && (effectiveTransport?.ssmMode ?? .ssh) == .shell
    }

    private var forwardsSection: some View {
        Section {
            if item.type == .ssh, isSSMShell {
                Text("Tunnels need SSH. Switch SSM mode to \"SSH over SSM\" to use them.")
                    .foregroundStyle(.secondary)
            } else {
                if !forwards.wrappedValue.isEmpty {
                    forwardColumns(
                        location: Text("Location").padding(.leading, Self.menuInset), port: Text("Source port"),
                        destination: Text("Destination"), description: Text("Description"),
                        ip: Text("IP").padding(.leading, Self.menuInset), remove: Color.clear.frame(height: 1))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(forwards) { $forward in
                    forwardColumns(
                        location: Picker("Location", selection: $forward.location) {
                            Text("Local").tag(ForwardLocation.local)
                            Text("Remote").tag(ForwardLocation.remote)
                            Text("SOCKS").tag(ForwardLocation.dynamic)
                        }
                        .fixedSize(),
                        port: TextField("Port", value: $forward.sourcePort, format: .number.grouping(.never)),
                        destination: TextField("Destination", text: $forward.destination.orEmpty,
                                               prompt: Text(forward.location == .dynamic ? "any (SOCKS)" : "host:port"))
                            .disabled(forward.location == .dynamic),
                        description: TextField("Description", text: $forward.description.orEmpty,
                                               prompt: Text("Optional")),
                        ip: Picker("IP", selection: $forward.ipProtocol) {
                            Text("Auto").tag(ForwardIPProtocol.auto)
                            Text("IPv4").tag(ForwardIPProtocol.ipv4)
                            Text("IPv6").tag(ForwardIPProtocol.ipv6)
                        }
                        .fixedSize(),
                        remove: Button {
                            forwards.wrappedValue.removeAll { $0.id == forward.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove"))
                        .labelsHidden()
                }
                HStack {
                    Button("Add") {
                        let next = (forwards.wrappedValue.map(\.sourcePort).max() ?? 45000) + 1
                        forwards.wrappedValue.append(PortForward(sourcePort: next))
                    }
                    Button("Add from Clipboard") { pasteForwards() }
                        .help("Paste lines like 45001:10.0.0.5:3389 # description, -L 45001:10.0.0.5:3389 or a whole ssh -L … command")
                    Spacer()
                    if let pasteMessage {
                        Text(pasteMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Tunnels (port forwarding)")
        } footer: {
            Text("Local forwards listen on this Mac and reach the destination from the server. They open with the connection and close with it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Pop-up menus draw their text this far inside their frame; their headers match it.
    private static let menuInset: CGFloat = 12

    /// One line of the port list. The header and every row share these widths, so they line up.
    private func forwardColumns(location: some View, port: some View, destination: some View,
                                description: some View, ip: some View, remove: some View) -> some View {
        HStack(spacing: 14) {
            location.frame(width: 100, alignment: .leading)
            port.frame(width: 70, alignment: .leading)
            destination.frame(maxWidth: .infinity, alignment: .leading)
            description.frame(maxWidth: .infinity, alignment: .leading)
            ip.frame(width: 80, alignment: .leading)
            remove.frame(width: 20)
        }
    }

    private func pasteForwards() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        let result = PortForward.parse(text)
        forwards.wrappedValue += result.forwards
        var message = "Added \(result.forwards.count)"
        if !result.rejected.isEmpty { message += ", skipped \(result.rejected.count) unreadable line(s)" }
        pasteMessage = message
    }

    private var usesSSMPortForwarding: Bool { item.tunnel?.usesSSMPortForwarding ?? false }

    private var tunnelSection: some View {
        Section {
            Picker("Open tunnels with", selection: Binding(
                get: { usesSSMPortForwarding ? TunnelMode.ssmRemoteHost : TunnelMode.sshLocal },
                set: { mode in
                    var spec = item.tunnel ?? TunnelSpec(mode: mode)
                    spec.mode = mode
                    item.tunnel = spec
                })) {
                Text("SSH connection (no terminal)").tag(TunnelMode.sshLocal)
                Text("AWS SSM port forwarding").tag(TunnelMode.ssmRemoteHost)
            }
            Toggle("Start automatically when needed", isOn: Binding(
                get: { item.tunnel?.autoStart ?? false },
                set: { value in
                    var spec = item.tunnel ?? TunnelSpec(mode: .sshLocal)
                    spec.autoStart = value
                    item.tunnel = spec
                }))
        } header: {
            Text("Tunnel")
        } footer: {
            Text(usesSSMPortForwarding
                 ? "Each port runs its own SSM session to the target instance (AWS-StartPortForwardingSessionToRemoteHost, or AWS-StartPortForwardingSession for localhost). Only Local forwards are possible."
                 : "Opens one SSH connection through the transport above, with every port below, and no terminal.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func tunnelBinding<T>(_ keyPath: WritableKeyPath<TunnelSpec, T?>) -> Binding<T?> {
        Binding(
            get: { item.tunnel?[keyPath: keyPath] },
            set: { value in
                var spec = item.tunnel ?? TunnelSpec(mode: .sshLocal)
                spec[keyPath: keyPath] = value
                item.tunnel = spec
            }
        )
    }

    private var validationError: String? {
        if item.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Name is required" }
        guard item.type.isConnection else { return nil }
        if item.type == .tunnel, (item.forwards ?? []).isEmpty {
            return "Add at least one port to forward"
        }
        if item.type == .tunnel, usesSSMPortForwarding, let bad = (item.forwards ?? []).first(where: { $0.location != .local }) {
            return "Port \(bad.sourcePort): SSM port forwarding supports Local forwards only"
        }
        if item.type == .tunnel || (item.type == .ssh && !isSSMShell) {
            let list = item.forwards ?? []
            if let bad = list.first(where: { $0.sshArguments == nil }) {
                return "Tunnel on port \(bad.sourcePort) needs a port 1-65535 and a host:port destination"
            }
            let local = list.filter { $0.location != .remote }.map(\.sourcePort)
            if let dup = local.first(where: { port in local.filter { $0 == port }.count > 1 }) {
                return "Source port \(dup) is used twice"
            }
        }
        let kind = effectiveTransport?.kind ?? .direct
        if kind == .ssm {
            let target = effectiveTransport?.target ?? item.host
            if (target ?? "").isEmpty { return "SSM needs a target instance" }
        } else if (item.host ?? "").isEmpty {
            return "Host is required"
        }
        return nil
    }

    private func prompt(_ inheritedValue: String?, fallback: String? = nil) -> Text {
        if let inheritedValue { return Text("\(inheritedValue) (inherited)") }
        return Text(fallback ?? "")
    }

    private func inheritLabel(_ value: String?) -> String {
        value.map { "Inherit (\($0))" } ?? "Inherit"
    }
}

// MARK: - Document editor

struct DocumentEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let documentID: String
    @State private var name = ""
    @State private var settings = ItemSettings()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Document") {
                    TextField("Name", text: $name)
                    if let url = model.document(id: documentID)?.url {
                        LabeledContent("File", value: url.path)
                    }
                }
                Section("Defaults for every connection") {
                    TextField("User", text: $settings.user.orEmpty)
                    Picker("Credential", selection: $settings.credential) {
                        Text("None").tag(String?.none)
                        ForEach(model.document(id: documentID)?.document.credentials ?? []) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                AWSSection(settings: $settings, documentID: documentID, inherited: nil)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.mutate(documentID) { doc in
                        doc.name = name
                        doc.settings = settings
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty)
            }
            .padding()
        }
        .resizableWindow("documentEditor", min: CGSize(width: 520, height: 440), first: CGSize(width: 600, height: 540))
        .onAppear {
            if let doc = model.document(id: documentID)?.document {
                name = doc.name
                settings = doc.settings
            }
        }
    }
}

/// The AWS access key and region that connections over AWS SSM use.
struct AWSSection: View {
    @Environment(AppModel.self) private var model
    @Binding var settings: ItemSettings
    let documentID: String
    let inherited: AWSSettings?
    @State private var showsCredentials = false

    private var document: MeiDocument? { model.document(id: documentID)?.document }
    private var keys: [AWSKey] { document?.awsKeys ?? [] }
    private var key: AWSKey? { document?.awsKey(withID: settings.awsKey ?? inherited?.key) }

    var body: some View {
        Section("AWS") {
            HStack {
                Picker("Access key", selection: $settings.awsKey) {
                    Text(document?.awsKey(withID: inherited?.key).map { "Inherit (\($0.name))" } ?? "None").tag(String?.none)
                    ForEach(keys) { Text($0.name).tag(Optional($0.id)) }
                }
                Button(keys.isEmpty ? "Add…" : "Edit…") { showsCredentials = true }
                    .help("The access keys are under Credentials")
            }
            TextField("Region", text: $settings.awsRegion.orEmpty,
                      prompt: Text(inherited?.region.map { "\($0) (inherited)" } ?? key?.region.map { "\($0) (from the access key)" } ?? "such as eu-central-1"))
        }
        .sheet(isPresented: $showsCredentials) {
            CredentialsEditorView(documentID: documentID, start: .awsKey(key?.id ?? keys.first?.id))
        }
    }
}

extension Item {
    /// Whether connecting starts AWS SSM sessions, so that the access key and region matter.
    func usesAWS(with transport: Transport?) -> Bool {
        transport?.kind == .ssm || (type == .tunnel && tunnel?.usesSSMPortForwarding == true)
    }
}
