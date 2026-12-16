import AppKit
import MeiConnectCore
import class SwiftTerm.LocalProcessTerminalView
import SwiftUI

struct SessionAreaView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sessions = model.sessions
        VStack(spacing: 0) {
            // Usually the tabs are in the title bar (see WindowChrome); in full screen there is none.
            if model.titlebarHeight == 0 {
                TabStrip()
            }
            Divider()
            ZStack {
                if sessions.tabs.isEmpty {
                    EmptyStateView()
                }
                // Every terminal stays in the view tree so its process keeps running while hidden.
                ForEach(sessions.tabs) { tab in
                    content(for: tab)
                        .opacity(tab.id == sessions.activeTabID ? 1 : 0)
                        .allowsHitTesting(tab.id == sessions.activeTabID)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(for tab: SessionTab) -> some View {
        switch tab.kind {
        case .terminal:
            if let view = model.sessions.terminalView(for: tab.id) {
                TerminalHost(view: view, isActive: tab.id == model.sessions.activeTabID)
            }
        case .dashboard(let documentID, let folderID):
            DashboardView(documentID: documentID, folderID: folderID)
        case .notice(let text):
            VStack(spacing: 12) {
                Image(systemName: "hammer")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text(tab.title).font(.title3.weight(.semibold))
                Text(text)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .rdp:
            if let session = model.sessions.rdpSession(for: tab.id) {
                RDPTabView(session: session, isActive: tab.id == model.sessions.activeTabID,
                           onClose: { model.closeTab(tab.id) })
                    .id(ObjectIdentifier(session))
            }
        case .files:
            if let session = model.sessions.fileSession(for: tab.id), let local = model.sessions.localPane(for: tab.id) {
                FilesTabView(session: session, local: local, onReconnect: { model.connectUsingSFTP(itemID: tab.itemID) })
                    .id(ObjectIdentifier(session))
            }
        case .tunnel:
            if let run = model.sessions.tunnelRun(for: tab.id) {
                TunnelSessionView(run: run,
                                  onStart: { model.connectItem(id: tab.itemID) },
                                  onClose: { model.closeTab(tab.id) })
            }
        }
    }
}

/// Status of an open Tunnel item: its ports, whether its processes run, and their output.
struct TunnelSessionView: View {
    let run: TunnelRun
    let onStart: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(run.isReady ? Color.green : (run.isRunning ? Color.orange : Color.secondary))
                    .frame(width: 10, height: 10)
                Text(run.itemName).font(.title3.weight(.semibold))
                Text(statusText).foregroundStyle(.secondary)
                Spacer()
                if run.isRunning {
                    Button("Stop") { run.stop() }
                } else {
                    Button("Start") { onStart() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Close") { onClose() }
            }
            Table(run.forwards) {
                TableColumn("Location") { forward in
                    Text(locationName(forward.location))
                }
                .width(80)
                TableColumn("Source port") { forward in
                    Text(String(forward.sourcePort))
                        .foregroundStyle(run.busyPorts.contains(forward.sourcePort) ? Color.orange : Color.primary)
                }
                .width(90)
                TableColumn("Destination") { forward in
                    Text(forward.location == .dynamic ? "SOCKS proxy" : (forward.destination ?? ""))
                        .textSelection(.enabled)
                }
                TableColumn("Description") { forward in
                    Text(forward.description ?? "")
                        .foregroundStyle(.secondary)
                }
                TableColumn("Connect to") { forward in
                    Text(verbatim: forward.location == .remote ? "on the server" : "localhost:\(forward.sourcePort)")
                        .textSelection(.enabled)
                }
            }
            .frame(minHeight: 120, maxHeight: 320)
            Text("Output").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView {
                Text(run.log.isEmpty ? "No messages." : run.log)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var statusText: String {
        if run.isRunning, !run.isReady { return "Connecting…" }
        if run.isRunning {
            return run.processCount > 1 ? "Open, \(run.runningCount) of \(run.processCount) sessions running" : "Open"
        }
        return "Closed"
    }

    private func locationName(_ location: ForwardLocation) -> String {
        switch location {
        case .local: return "Local"
        case .remote: return "Remote"
        case .dynamic: return "SOCKS"
        }
    }
}

/// The top row of the window: the tabs, the Files button and the toolbar buttons, in the title bar.
struct TabStrip: View {
    @Environment(AppModel.self) private var model
    @State private var tabsWidth: CGFloat = 0
    @State private var dragging: UUID?

    var body: some View {
        let sessions = model.sessions
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(sessions.tabs) { tab in
                        TabButton(tab: tab, isActive: tab.id == sessions.activeTabID,
                                  onSelect: { dragging = nil; sessions.activeTabID = tab.id },
                                  onClose: { model.closeTab(tab.id) })
                            .overlay(RightClickMenu { model.tabMenu(tab) })
                            // Drag a tab along the row to put it somewhere else.
                            .onDrag {
                                dragging = tab.id
                                return NSItemProvider(object: tab.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text], delegate: TabDropDelegate(target: tab.id, dragging: $dragging, sessions: sessions))
                        Divider()
                    }
                }
                .frame(maxHeight: .infinity)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: TabsWidthKey.self, value: proxy.size.width)
                })
            }
            // Only as wide as the tabs, so that the rest of the row moves the window.
            .frame(maxWidth: tabsWidth > 0 ? tabsWidth : nil)
            .onPreferenceChange(TabsWidthKey.self) { tabsWidth = $0 }
            WindowDragArea()
                .frame(minWidth: 24, maxWidth: .infinity, maxHeight: .infinity)
            if let tab = model.filesTerminalTab {
                Button { model.connectUsingSFTP(itemID: tab.itemID) } label: {
                    Label("Files", systemImage: "folder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .help("Open this server's files in a tab (⇧⌘F)")
            }
            if model.showToolbar {
                ToolbarButtons()
            }
        }
        .frame(height: max(26, model.titlebarHeight))
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// Moves the dragged tab to where the pointer is, while it moves.
private struct TabDropDelegate: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let sessions: SessionStore

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target else { return }
        withAnimation(.easeOut(duration: 0.15)) { sessions.moveTab(dragging, to: target) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }

    func dropExited(info: DropInfo) {}
}

/// Shows a menu on a right click or Control-click; other clicks go through to the view below.
struct RightClickMenu: NSViewRepresentable {
    let items: () -> [NSMenuItem]

    final class MenuView: NSView {
        var items: () -> [NSMenuItem] = { [] }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isMenuClick = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isMenuClick ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { show(event) }
        override func mouseDown(with event: NSEvent) { show(event) }

        private func show(_ event: NSEvent) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.items = items()
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }

    func makeNSView(context: Context) -> MenuView { MenuView() }
    func updateNSView(_ view: MenuView, context: Context) { view.items = items }
}

private struct TabsWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Connect, New and Properties, at the right end of the tab row. View > Hide Toolbar hides them.
private struct ToolbarButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            Button { model.connect(model.selection) } label: {
                Image(systemName: "play.fill").frame(width: 28, height: 22)
            }
            .disabled(model.selectedItem == nil)
            .help("Connect (⌘↩)")

            Menu {
                NewItemMenu(ref: nil)
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .frame(width: 40, height: 22)
            .help("New connection or folder")

            Button { model.showInspector.toggle() } label: {
                Image(systemName: "sidebar.right").frame(width: 28, height: 22)
            }
            .help("Show properties (⌥⌘P)")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
    }
}

/// One tab: close button, icon and title. Only the active one is bright.
private struct TabButton: View {
    let tab: SessionTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close tab")
            // Outlined once its session has ended, like a disconnected item in the panel.
            ItemGlyph(type: tab.type, filled: tab.isRunning, glyphColor: Color(nsColor: .windowBackgroundColor))
            Text(tab.title)
                .lineLimit(1)
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                // The bold width is reserved, so tabs do not move when the selection changes.
                .fontWeight(isActive ? .semibold : .regular)
                .background(Text(tab.title).fontWeight(.semibold).lineLimit(1).fixedSize().hidden())
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .frame(maxHeight: .infinity)
        .background(isActive ? Color(nsColor: .windowBackgroundColor) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}

/// Hosts a SwiftTerm view that the session store owns, so switching tabs never restarts it.
struct TerminalHost: NSViewRepresentable {
    let view: LocalProcessTerminalView
    let isActive: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { attach(to: container) }
        if isActive {
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }

    private func attach(to container: NSView) {
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

struct EmptyStateView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No open sessions").font(.title3.weight(.semibold))
            Text("Double-click a connection, or select it and press ⌘↩.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    let documentID: String
    let folderID: String
    @State private var selected = Set<Item.ID>()

    var body: some View {
        let doc = model.document(id: documentID)?.document
        let folder = doc?.item(withID: folderID)
        let rows = folder?.children ?? []
        VStack(alignment: .leading, spacing: 12) {
            Text(folder?.name ?? "Folder").font(.title2.weight(.semibold))
            if let doc {
                let s = doc.effectiveSettings(for: folderID)
                Text(summary(s, doc)).foregroundStyle(.secondary)
            }
            Table(rows, selection: $selected) {
                TableColumn("Name") { item in
                    ItemRow(item: item, viaSSM: false)
                }
                TableColumn("Transport") { item in
                    Text(transportText(doc?.effectiveSettings(for: item.id).transport, type: item.type))
                }
                TableColumn("Target") { item in
                    Text(target(item, doc: doc)).font(.system(.body, design: .monospaced))
                }
            }
            .contextMenu(forSelectionType: Item.ID.self) { _ in
                EmptyView()
            } primaryAction: { ids in
                // Double-click connects, like the sidebar.
                if let id = ids.first { model.connect(NodeRef(documentID: documentID, itemID: id)) }
            }
        }
        .padding(20)
    }

    private func summary(_ s: ItemSettings, _ doc: MeiDocument?) -> String {
        var parts: [String] = []
        if let key = doc?.awsKey(withID: s.aws?.key) { parts.append("AWS access key \(key.name)") }
        if let region = s.aws?.region { parts.append("region \(region)") }
        if let user = s.user { parts.append("user \(user)") }
        return parts.isEmpty ? "Folder" : "Inherits " + parts.joined(separator: ", ")
    }

    private func target(_ item: Item, doc: MeiDocument?) -> String {
        let transport = doc?.effectiveSettings(for: item.id).transport
        if transport?.kind == .ssm { return transport?.target ?? item.host ?? "" }
        return item.host ?? ""
    }
}

func transportText(_ transport: Transport?, type: ItemType) -> String {
    guard type != .folder else { return "" }
    switch transport?.kind ?? .direct {
    case .direct: return "Direct"
    case .sshJump: return "SSH jump host" + (transport?.jumpHost.map { " \($0)" } ?? "")
    case .ssm where type == .rdp: return "AWS SSM"
    case .ssm: return (transport?.ssmMode ?? .ssh) == .shell ? "AWS SSM shell" : "AWS SSM (SSH over SSM)"
    }
}
