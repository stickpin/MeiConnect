import MeiConnectCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var peeking = false
    @State private var hideTask: Task<Void, Never>?

    private let sidebarWidth: CGFloat = 290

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
                    .padding(.vertical, 10)
                    .padding(.leading, 2)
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
        .background(WindowChrome(showToolbar: model.showToolbar))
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

    /// An invisible strip on the left edge that opens the panel when the pointer touches it.
    private var edgeStrip: some View {
        Color.clear
            .frame(width: 5)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside {
                    cancelHide()
                    peeking = true
                }
            }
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
