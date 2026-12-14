import MeiConnectCore
import SwiftUI

/// Read-only view of the selected item's effective settings, marking inherited values.
struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let ref = model.selection, let itemID = ref.itemID,
               let doc = model.document(id: ref.documentID)?.document,
               let item = doc.item(withID: itemID) {
                content(item: item, doc: doc, ref: ref)
            } else {
                Text("Select a connection to see its properties.")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }

    private func content(item: Item, doc: MeiDocument, ref: NodeRef) -> some View {
        let effective = doc.effectiveSettings(for: item.id)
        let own = item.settings
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TypeBadge(text: item.type.badge, color: item.type.color)
                Text(item.name).font(.headline)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                if item.type.isConnection {
                    row("Host", item.host, inherited: false)
                }
                row("Transport", transportText(effective.transport, type: item.type == .folder ? .ssh : item.type),
                    inherited: own.transport == nil && effective.transport != nil)
                if effective.transport?.kind == .ssm {
                    row("Target", effective.transport?.target, inherited: own.transport == nil)
                }
                if effective.transport?.kind == .sshJump {
                    row("Jump host", effective.transport?.jumpHost, inherited: own.transport == nil)
                }
                row("User", effective.user ?? effective.login?.username,
                    inherited: own.user == nil && own.login?.username == nil && (effective.user ?? effective.login?.username) != nil)
                row("Port", effective.port.map(String.init), inherited: own.port == nil && effective.port != nil)
                row("Credential", doc.credential(withID: effective.credential)?.name,
                    inherited: own.credential == nil && effective.credential != nil)
                if effective.login?.hasKey == true { row("Key file", effective.login?.keyPath, inherited: own.login == nil) }
                if item.type == .folder || item.usesAWS(with: effective.transport) {
                    row("AWS access key", doc.awsKey(withID: effective.aws?.key)?.name, inherited: own.aws?.key == nil && effective.aws?.key != nil)
                    row("AWS region", effective.aws?.region ?? doc.awsKey(withID: effective.aws?.key)?.region,
                        inherited: own.aws?.region == nil && effective.aws?.region != nil)
                }
            }
            if item.type == .ssh || item.type == .tunnel, case let forwards = item.effectiveForwards, !forwards.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tunnels").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(forwards) { forward in
                        Text(forwardText(forward))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            if let notes = item.notes, !notes.isEmpty {
                Text(notes).font(.callout).foregroundStyle(.secondary)
            }
            if let commands = runCommands(item: item, doc: doc), !commands.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Runs").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(commands, id: \.self) { command in
                        Text(command.shellLine)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
            HStack {
                Button("Edit…") { model.beginEdit(ref) }
                Button("Connect") { model.connect(ref) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runCommands(item: Item, doc: MeiDocument) -> [TerminalCommand]? {
        let options = model.sessions.launchOptions
        switch item.type {
        case .ssh: return (try? TerminalCommandBuilder.build(item: item, in: doc, options: options)).map { [$0] }
        case .tunnel: return try? TunnelCommandBuilder.build(item: item, in: doc, options: options)
        default: return nil
        }
    }

    private func forwardText(_ forward: PortForward) -> String {
        let base = forwardBase(forward)
        guard let note = forward.description, !note.isEmpty else { return base }
        return "\(base)  (\(note))"
    }

    private func forwardBase(_ forward: PortForward) -> String {
        switch forward.location {
        case .local: return "Local \(forward.sourcePort) → \(forward.destination ?? "?")"
        case .remote: return "Remote \(forward.sourcePort) → \(forward.destination ?? "?")"
        case .dynamic: return "SOCKS \(forward.sourcePort)"
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?, inherited: Bool) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text(value).textSelection(.enabled)
                    if inherited { Text("(inherited)").foregroundStyle(.tertiary) }
                }
            }
        }
    }
}
