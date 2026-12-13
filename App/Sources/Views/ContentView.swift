import MeiConnectCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var peeking = false
    @State private var hideTask: Task<Void, Never>?
    @State private var isFullScreen = false

    private let sidebarWidth: CGFloat = 290

    private var toolbarVisible: Bool { model.showToolbar || !isFullScreen }

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            switch model.navigationMode {
            case .shown:
                SidebarView()
                    .frame(width: sidebarWidth)
                Divider()
            case .autoHide:
                edgeStrip
            case .hidden:
                EmptyView()
            }
            SessionAreaView()
        }
        .overlay(alignment: .leading) {
            if model.navigationMode == .autoHide, peeking {
                SidebarView()
                    .frame(width: sidebarWidth)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.35), radius: 18, x: 6)
                    .padding(6)
                    .onHover { inside in inside ? cancelHide() : scheduleHide() }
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
        // Like RoyalTSX, hiding the toolbar applies to full screen only; a normal window keeps it.
        .toolbar(toolbarVisible ? .visible : .hidden, for: .windowToolbar)
        // Without a toolbar, full screen gives the whole height to the tabs; macOS shows the
        // menu bar and window buttons when the pointer reaches the top edge.
        .ignoresSafeArea(.container, edges: toolbarVisible ? [] : .top)
        .background(WindowChrome(showToolbar: toolbarVisible, isFullScreen: $isFullScreen))
        .sheet(item: $model.editor) { request in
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
        .onChange(of: model.navigationMode) { _, _ in peeking = false }
    }

    /// A thin strip on the left edge that opens the panel when the pointer touches it.
    private var edgeStrip: some View {
        Rectangle()
            .fill(Color.accentColor.opacity(0.25))
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    cancelHide()
                    peeking = true
                }
            }
            .help("Show navigation")
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { peeking = false }
        }
    }

    private func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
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
