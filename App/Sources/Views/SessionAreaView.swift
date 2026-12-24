import AppKit
import MeiConnectCore
import class SwiftTerm.LocalProcessTerminalView
import SwiftUI

extension EnvironmentValues {
    /// False in the tabs that are kept running behind the one on show.
    @Entry var isActiveTab = true
}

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
                        .environment(\.isActiveTab, tab.id == sessions.activeTabID)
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
                                  onClose: { model.closeTab(tab.id) },
                                  onAdd: { forward in model.changeForwards(tabID: tab.id) { $0.append(forward) } },
                                  onRemove: { ids in model.changeForwards(tabID: tab.id) { $0.removeAll { ids.contains($0.id) } } })
            }
        }
    }
}

/// Status of an open Tunnel item: its ports, whether its processes run, and their output.
struct TunnelSessionView: View {
    let run: TunnelRun
    let onStart: () -> Void
    let onClose: () -> Void
    let onAdd: (PortForward) -> Void
    let onRemove: (Set<String>) -> Void
    @State private var selection = Set<String>()
    @State private var adding = false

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
            Table(run.forwards, selection: $selection) {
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
            HStack(spacing: 0) {
                Button { adding = true } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    .help("Add a port. The tunnel reconnects with it.")
                Button { remove() } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                    .disabled(selection.isEmpty)
                    .help("Remove the selected ports. The tunnel reconnects without them.")
                Text("Changes are saved in the connection and the tunnel reconnects.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 10)
            }
            .buttonStyle(.borderless)
            .padding(.top, -6)
            .sheet(isPresented: $adding) {
                AddForwardSheet(taken: Set(run.forwards.filter { $0.location != .remote }.map(\.sourcePort))) { forward in
                    adding = false
                    if let forward { onAdd(forward) }
                }
            }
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

    private func remove() {
        let chosen = run.forwards.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return }
        if chosen.count > 1 {
            let alert = NSAlert()
            alert.messageText = "Remove \(chosen.count) ports?"
            alert.informativeText = "They are removed from the connection, and the tunnel reconnects."
            alert.addButton(withTitle: "Remove")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        selection = []
        onRemove(Set(chosen.map(\.id)))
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

/// Asks for one more port of a tunnel. A line like `45001:10.0.0.5:3389 # web` or `-L …` can also be pasted.
private struct AddForwardSheet: View {
    let taken: Set<Int>
    let done: (PortForward?) -> Void
    @State private var location = ForwardLocation.local
    @State private var ipProtocol = ForwardIPProtocol.auto
    @State private var port = ""
    @State private var destination = ""
    @State private var description = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Port").font(.headline)
            Form {
                Picker("Location", selection: $location) {
                    Text("Local").tag(ForwardLocation.local)
                    Text("Remote").tag(ForwardLocation.remote)
                    Text("SOCKS").tag(ForwardLocation.dynamic)
                }
                Picker("IP", selection: $ipProtocol) {
                    Text("Auto").tag(ForwardIPProtocol.auto)
                    Text("IPv4").tag(ForwardIPProtocol.ipv4)
                    Text("IPv6").tag(ForwardIPProtocol.ipv6)
                }
                TextField("Source port", text: $port, prompt: Text("48080 or paste a line"))
                    .onChange(of: port) { _, text in pasted(text) }
                if location != .dynamic {
                    TextField("Destination", text: $destination, prompt: Text("host:port"))
                }
                TextField("Description", text: $description, prompt: Text("Optional"))
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Add and Reconnect") { done(forward) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(forward == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    /// A pasted forward line fills in all fields.
    private func pasted(_ text: String) {
        guard text.contains(":") || text.contains(" "), let parsed = PortForward.parse(text).forwards.first else { return }
        location = parsed.location
        ipProtocol = parsed.ipProtocol
        port = String(parsed.sourcePort)
        destination = parsed.destination ?? ""
        if let text = parsed.description { description = text }
    }

    private var portNumber: Int? { Int(port.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }

    private var problem: String? {
        if !port.isEmpty, portNumber == nil { return "The source port is a number from 1 to 65535." }
        if let number = portNumber, location != .remote, taken.contains(number) { return "This tunnel already uses local port \(number)." }
        let target = destination.trimmingCharacters(in: .whitespaces)
        if location != .dynamic, !target.isEmpty {
            let parts = target.split(separator: ":")
            if parts.count < 2 || Int(parts.last!) == nil { return "The destination is host:port, such as 10.0.0.5:80." }
        }
        return nil
    }

    private var forward: PortForward? {
        guard problem == nil, let number = portNumber else { return nil }
        let target = destination.trimmingCharacters(in: .whitespaces)
        if location != .dynamic, target.isEmpty { return nil }
        let text = description.trimmingCharacters(in: .whitespaces)
        return PortForward(location: location, sourcePort: number, destination: location == .dynamic ? nil : target,
                           ipProtocol: ipProtocol, description: text.isEmpty ? nil : text)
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
            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(sessions.tabs) { tab in
                        TabButton(tab: tab, isActive: tab.id == sessions.activeTabID,
                                  onSelect: { dragging = nil; sessions.activeTabID = tab.id },
                                  onClose: { model.closeTab(tab.id) })
                            .id(tab.id)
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
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: TabsWidthKey.self, value: geometry.size.width)
                })
                // Trackpad swipes and the mouse wheel, also up and down, move the row sideways.
                .background(TabRowScrolling())
            }
            // The tab that becomes active, also a new one, slides into view.
            .onChange(of: sessions.activeTabID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
            }
            .onChange(of: sessions.tabs.count) { _, _ in
                guard let id = sessions.activeTabID else { return }
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) } }
            }
            }
            // Only as wide as the tabs, so that the rest of the row moves the window.
            .frame(maxWidth: tabsWidth > 0 ? tabsWidth : nil)
            // The tabs get the free width first; the empty part beside them only what is left.
            .layoutPriority(1)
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

/// Scrolls the tab row with a trackpad swipe or the mouse wheel. A vertical swipe or a plain
/// wheel moves it sideways too, as there is nothing to scroll up or down. Events elsewhere, and
/// all events while the tabs fit, are left alone.
private struct TabRowScrolling: NSViewRepresentable {
    final class Watcher: NSView {
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.scroll(with: event) else { return event }
                return nil
            }
        }

        private func scroll(with event: NSEvent) -> Bool {
            guard event.window === window, let scrollView = enclosingScrollView,
                  let document = scrollView.documentView else { return false }
            let clip = scrollView.contentView
            let overflow = document.frame.width - clip.bounds.width
            guard overflow > 0.5 else { return false }
            let point = scrollView.convert(event.locationInWindow, from: nil)
            guard scrollView.bounds.contains(point) else { return false }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            var delta = abs(dx) >= abs(dy) ? dx : dy
            if !event.hasPreciseScrollingDeltas { delta *= 12 }
            guard delta != 0 else { return true }
            let x = min(max(clip.bounds.origin.x - delta, 0), overflow)
            clip.setBoundsOrigin(NSPoint(x: x, y: clip.bounds.origin.y))
            scrollView.reflectScrolledClipView(clip)
            return true
        }

        override func removeFromSuperview() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            super.removeFromSuperview()
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}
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
