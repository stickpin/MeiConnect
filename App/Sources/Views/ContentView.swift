import MeiConnectCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var peeking = false
    @State private var openTask: Task<Void, Never>?
    @AppStorage(PanelDelay.key) private var panelDelay = PanelDelay.short

    private let sidebarWidth: CGFloat = 340

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            switch model.navigationMode {
            case .shown:
                SidebarView()
                    .frame(width: sidebarWidth)
                Divider()
            case .autoHide, .hidden:
                EmptyView()
            }
            SessionAreaView()
        }
        .overlay(alignment: .leading) {
            if model.navigationMode == .autoHide { edgeStrip }
        }
        .overlay(alignment: .leading) {
            if model.navigationMode == .autoHide, peeking {
                SidebarView()
                    .frame(width: sidebarWidth)
                    .padding(.leading, PanelShape.pointerWidth)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.75), in: PanelShape())
                    .background(.ultraThickMaterial, in: PanelShape())
                    .clipShape(PanelShape())
                    .overlay(PanelShape().strokeBorder(Color.primary.opacity(0.22)))
                    .shadow(color: .black.opacity(0.4), radius: 16, x: 4)
                    .background(ClicksOutside { peeking = false })
                    .padding(.vertical, 10)
                    .padding(.leading, 2)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: peeking)
        .animation(.easeOut(duration: 0.18), value: model.navigationMode)
        .inspector(isPresented: $model.showInspector) {
            InspectorView()
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .toolbar { toolbarContent }
        .background(WindowChrome(showToolbar: model.showToolbar, isEdited: model.documents.contains(where: \.isEdited)))
        .sheet(item: $model.editor, onDismiss: model.askForNextUnlock) { request in
            EditorSheet(request: request)
                .environment(model)
        }
        .alert("MeiConnect", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .onChange(of: model.navigationMode) { _, _ in
            openTask?.cancel()
            peeking = false
        }
        // Like in RoyalTSX, the panel stays open until a connection or an editor opens, or a click beside it.
        .onChange(of: model.connectCount) { _, _ in peeking = false }
        .onChange(of: model.editor != nil) { _, isEditing in if isEditing { peeking = false } }
        .onAppear { model.askForNextUnlock() }
    }

    /// An invisible strip on the left edge that opens the panel once the pointer has rested on it.
    private var edgeStrip: some View {
        Color.clear
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover(perform: pointerAtEdge)
    }

    /// Opens the panel once the pointer has rested on the edge for the chosen time.
    private func pointerAtEdge(_ inside: Bool) {
        openTask?.cancel()
        if inside {
            openTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(panelDelay.rawValue))
                if !Task.isCancelled { peeking = true }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.connect(model.selection) } label: {
                Label("Connect", systemImage: "play.fill")
            }
            .disabled(model.selectedItem == nil)
            .help("Connect (⌘↩)")

            Menu {
                NewItemMenu(ref: nil)
            } label: {
                Label("New", systemImage: "plus")
            }
            .help("New connection or folder")

            Button { model.showInspector.toggle() } label: {
                Label("Properties", systemImage: "sidebar.right")
            }
            .help("Show properties (⌥⌘P)")
        }
    }
}

/// Reports clicks in the same window beside the view it is the background of. They still do what they always do.
private struct ClicksOutside: NSViewRepresentable {
    let action: () -> Void

    final class Watcher: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                if let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                   !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    DispatchQueue.main.async { self.action() }
                }
                return event
            }
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }

    func updateNSView(_ view: Watcher, context: Context) { view.action = action }
}

/// Menu items that create a new connection or folder near `ref`.
struct NewItemMenu: View {
    @Environment(AppModel.self) private var model
    let ref: NodeRef?

    var body: some View {
        Button("SSH Connection") { model.beginNewItem(.ssh, near: ref) }
        Button("RDP Connection") { model.beginNewItem(.rdp, near: ref) }
        Button("SFTP Connection") { model.beginNewItem(.sftp, near: ref) }
        Button("Tunnel") { model.beginNewItem(.tunnel, near: ref) }
        Divider()
        Button("Folder") { model.beginNewItem(.folder, near: ref) }
    }
}
