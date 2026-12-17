import AppKit
import MeiConnectCore
import SwiftUI
import Quartz
import UniformTypeIdentifiers

/// A files tab: this Mac on the left, the server on the right, and the copies between them.
struct FilesTabView: View {
    let session: FileSession
    let local: LocalFiles
    let onReconnect: () -> Void
    @State private var localSelection: Set<String> = []
    @State private var remoteSelection: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                FilePaneView(pane: local, selection: $localSelection, isRemote: false,
                             copyAcross: { upload($0) }, copyHelp: "Upload the selected items to \(session.isReady ? session.path : "the server")",
                             tableActions: localActions)
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                FilePaneView(pane: session, selection: $remoteSelection, isRemote: true,
                             copyAcross: { download($0) }, copyHelp: "Download the selected items to \(local.path)",
                             tableActions: remoteActions) {
                    remoteState
                }
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            if !session.transfers.isEmpty {
                Divider()
                TransferList(session: session)
            }
        }
        .background(WindowReader {
            session.window = $0
            local.window = $0
        })
    }

    /// While the server side is not connected, it shows this instead of its list.
    @ViewBuilder
    private var remoteState: some View {
        switch session.state {
        case .connecting:
            VStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(session.title)…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: 12) {
                Image(systemName: "externaldrive.badge.xmark")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
                Text(session.title).font(.title3.weight(.semibold))
                ScrollView {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: 520)
                }
                .frame(maxHeight: 200)
                .fixedSize(horizontal: false, vertical: true)
                Button("Reconnect") { onReconnect() }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .connected:
            EmptyView()
        }
    }

    // MARK: - Copying between the sides

    private func upload(_ entries: [SFTPEntry], into folder: String? = nil) {
        guard session.isReady, !entries.isEmpty else { return }
        session.upload(entries.map { URL(fileURLWithPath: $0.path) }, to: folder)
    }

    private func download(_ entries: [SFTPEntry], into folder: String? = nil) {
        guard !entries.isEmpty else { return }
        let target = folder ?? local.path
        session.download(entries, to: URL(fileURLWithPath: target, isDirectory: true)) { [local] _ in
            if local.path == target { local.refresh() }
        }
    }

    private var localActions: FileTable.Actions {
        FileTable.Actions(
            open: { entry in entry.isDirectory ? local.open(entry.path) : local.openFile(entry) },
            copyAcross: { upload($0) },
            copyAcrossTitle: { $0 == 1 ? "Upload to the Server" : "Upload \($0) Items to the Server" },
            canCopyAcross: session.isReady,
            downloadTo: nil,
            showInFinder: { local.showInFinder($0) },
            dropFiles: nil,
            dropRemote: { paths, folder in
                download(session.visibleEntries.filter { paths.contains($0.path) }, into: folder)
            },
            promise: nil)
    }

    private var remoteActions: FileTable.Actions {
        FileTable.Actions(
            open: { entry in entry.isDirectory ? session.open(entry.path) : download([entry]) },
            copyAcross: { download($0) },
            copyAcrossTitle: { $0 == 1 ? "Download to This Mac" : "Download \($0) Items to This Mac" },
            canCopyAcross: true,
            downloadTo: { chooseDownloadFolder(for: $0) },
            showInFinder: nil,
            dropFiles: { urls, folder in session.upload(urls, to: folder) },
            dropRemote: nil,
            promise: { entry, folder, done in session.download([entry], to: folder, finished: done) })
    }

    private func chooseDownloadFolder(for entries: [SFTPEntry]) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        panel.directoryURL = local.url
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url { download(entries, into: url.path) }
        }
        if let window = session.window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }
}

/// One side: its header, buttons, path, list and counts.
struct FilePaneView<Placeholder: View>: View {
    let pane: any FilePane
    @Binding var selection: Set<String>
    let isRemote: Bool
    let copyAcross: ([SFTPEntry]) -> Void
    let copyHelp: String
    let tableActions: FileTable.Actions
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var typedPath = ""
    /// A folder just made: its name is edited as soon as it is listed, like in Finder.
    @State private var renameNext: String?
    @FocusState private var editsPath: Bool

    init(pane: any FilePane, selection: Binding<Set<String>>, isRemote: Bool, copyAcross: @escaping ([SFTPEntry]) -> Void,
         copyHelp: String, tableActions: FileTable.Actions, @ViewBuilder placeholder: @escaping () -> Placeholder = { EmptyView() }) {
        self.pane = pane
        _selection = selection
        self.isRemote = isRemote
        self.copyAcross = copyAcross
        self.copyHelp = copyHelp
        self.tableActions = tableActions
        self.placeholder = placeholder
    }

    private var selected: [SFTPEntry] { pane.visibleEntries.filter { selection.contains($0.path) } }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            Divider()
            if pane.isReady {
                if let error = pane.listError {
                    VStack(spacing: 8) {
                        Text("Could not open \(pane.path)").font(.headline)
                        Text(error).foregroundStyle(.secondary)
                        Button("Home Folder") { pane.goHome() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    FileTable(pane: pane, isRemote: isRemote, entries: pane.visibleEntries, selection: $selection,
                              actions: tableActions, newFolder: newFolder, rename: rename(_:), delete: confirmDelete(_:),
                              renameNext: $renameNext, focusPath: { editsPath = true })
                }
            } else {
                placeholder()
            }
            Divider()
            statusBar
        }
        .onChange(of: pane.path) { _, path in
            typedPath = path
            selection = []
        }
        .onAppear { typedPath = pane.path }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Image(systemName: isRemote ? "server.rack" : "laptopcomputer")
                .foregroundStyle(.secondary)
                .help(pane.title)
            Group {
                Button { pane.goBack() } label: { Image(systemName: "chevron.left") }
                    .help("Back").disabled(!pane.canGoBack)
                Button { pane.goForward() } label: { Image(systemName: "chevron.right") }
                    .help("Forward").disabled(!pane.canGoForward)
                Button { pane.goUp() } label: { Image(systemName: "arrow.up") }
                    .help("Enclosing folder").disabled(pane.path == "/" || pane.path.isEmpty)
                Button { pane.goHome() } label: { Image(systemName: "house") }
                    .help("Home folder")
            }
            TextField("Path", text: $typedPath)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .focused($editsPath)
                .onSubmit { pane.open(typed: typedPath) }
                .onChange(of: editsPath) { _, editing in if !editing { typedPath = pane.path } }
            Button { pane.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .help("Refresh")
            Toggle(isOn: Binding(get: { pane.showsHidden }, set: { pane.showsHidden = $0 })) {
                Image(systemName: pane.showsHidden ? "eye" : "eye.slash")
            }
            .toggleStyle(.button)
            .help(pane.showsHidden ? "Hide hidden files" : "Show hidden files")
            Button { newFolder() } label: { Image(systemName: "folder.badge.plus") }
                .help("New folder")
            Button { copyAcross(selected) } label: { Image(systemName: isRemote ? "arrow.left.circle" : "arrow.right.circle") }
                .help(copyHelp)
                .disabled(selected.isEmpty || !tableActions.canCopyAcross)
        }
        .disabled(!pane.isReady)
        .buttonStyle(.borderless)
        .imageScale(.large)
    }

    private var statusBar: some View {
        HStack(spacing: 6) {
            if pane.isLoading { ProgressView().controlSize(.mini) }
            Text(pane.title).fontWeight(.semibold)
            Text(statusText)
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private var statusText: String {
        guard pane.isReady else { return "" }
        let count = pane.visibleEntries.count
        var text = count == 1 ? "1 item" : "\(count) items"
        if !selection.isEmpty { text += ", \(selection.count) selected" }
        let hidden = pane.entries.count - count
        if hidden > 0 { text += " (\(hidden) hidden)" }
        return text
    }

    // MARK: - Questions

    /// Like Finder: "untitled folder" right away, with its name ready to type over.
    private func newFolder() {
        let taken = Set(pane.entries.map(\.name))
        let name = keepBothName("untitled folder") { taken.contains($0) }
        renameNext = name
        pane.makeFolder(named: name)
    }

    private func rename(_ entry: SFTPEntry) {
        askName(title: "Rename “\(entry.name)”", text: "New name:", initial: entry.name, button: "Rename") {
            pane.rename(entry, to: $0)
        }
    }

    private func confirmDelete(_ entries: [SFTPEntry]) {
        guard !entries.isEmpty else { return }
        let alert = NSAlert()
        if isRemote {
            alert.messageText = entries.count == 1 ? "Delete “\(entries[0].name)”?" : "Delete \(entries.count) items?"
            alert.informativeText = entries.contains(where: { $0.isDirectory && !$0.isLink })
                ? "This deletes them on the server, folders with everything in them. It cannot be undone."
                : "This deletes them on the server. It cannot be undone."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        } else {
            alert.messageText = entries.count == 1 ? "Move “\(entries[0].name)” to the Trash?" : "Move \(entries.count) items to the Trash?"
            alert.addButton(withTitle: "Move to Trash")
        }
        alert.addButton(withTitle: "Cancel")
        run(alert) { if $0 == .alertFirstButtonReturn { pane.delete(entries) } }
    }

    private func askName(title: String, text: String, initial: String, button: String, then use: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        run(alert) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { use(name) }
        }
        // Select the name without its extension, like Finder.
        DispatchQueue.main.async {
            let stem = (initial as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem.isEmpty ? initial : stem).utf16.count)
        }
    }

    private func run(_ alert: NSAlert, then handle: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }
}

/// The copies of one file browser, newest at the bottom.
private struct TransferList: View {
    let session: FileSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transfers").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Clear") { session.clearFinishedTransfers() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(!session.transfers.contains(where: \.isFinished))
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(session.transfers) { TransferRow(transfer: $0).id($0.id) }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .onChange(of: session.transfers.count) { _, _ in
                    if let last = session.transfers.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .frame(height: min(CGFloat(session.transfers.count) * 40 + 10, 150))
        }
    }
}

private struct TransferRow: View {
    let transfer: FileTransfer

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: transfer.direction == .upload ? "arrow.up.circle" : "arrow.down.circle")
                .foregroundStyle(.secondary)
                .imageScale(.large)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(transfer.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        Text(detail).font(.caption).foregroundStyle(detailColor).monospacedDigit()
                    }
                }
                if transfer.state == .running {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        if transfer.total > 0 {
                            ProgressView(value: Double(min(transfer.progress.done, transfer.total)), total: Double(transfer.total))
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    .controlSize(.small)
                } else {
                    Text((transfer.direction == .upload ? "to " : "into ") + transfer.destination)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            if transfer.isFinished, !transfer.problems.isEmpty {
                Button("Show") { showProblems() }
                    .controlSize(.small)
                    .help("Which items could not be copied, and why")
            }
            if !transfer.isFinished {
                Button { transfer.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Stop")
            }
        }
    }

    private var detail: String {
        let done = ByteCountFormatter.string(fromByteCount: transfer.progress.done, countStyle: .file)
        switch transfer.state {
        case .waiting: return "Waiting"
        case .running:
            let amount = transfer.total > 0 ? "\(done) of \(ByteCountFormatter.string(fromByteCount: transfer.total, countStyle: .file))" : done
            return transfer.started.map { "\(amount) · started \(Self.time($0))" } ?? amount
        case .done: return "Done \(finishedAt), \(done)\(duration)"
        case .skipped: return "Skipped \(finishedAt)"
        case .cancelled: return "Stopped \(finishedAt)"
        case .failed(let message): return "\(message) (\(finishedAt))"
        }
    }

    /// Lists what could not be copied: each path with the server's or the Mac's reason.
    private func showProblems() {
        let alert = NSAlert()
        let count = transfer.problems.count
        alert.messageText = count == 1 ? "1 item in “\(transfer.name)” could not be copied"
                                       : "\(count) items in “\(transfer.name)” could not be copied"
        alert.informativeText = "\(transfer.copiedFiles) other files were copied."
        let lines = transfer.problems.map { "\($0.path)\n    \($0.message)" }.joined(separator: "\n")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 200))
        text.string = lines
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView(frame: text.frame)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy List")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lines, forType: .string)
        }
    }

    private var finishedAt: String { transfer.finished.map(Self.time) ?? "" }

    /// How long it took, when it took a second or more.
    private var duration: String {
        guard let start = transfer.started, let end = transfer.finished, end.timeIntervalSince(start) >= 1 else { return "" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: end.timeIntervalSince(start)).map { " in \($0)" } ?? ""
    }

    /// The time with seconds, as the Mac shows it (12 or 24 hours); with the date when it was not today.
    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .standard)
                                             : date.formatted(date: .abbreviated, time: .standard)
    }

    private var detailColor: Color {
        if case .failed = transfer.state { return .red }
        return .secondary
    }
}

/// Hands over the window a view is in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { found(view.window) }
    }
}


// MARK: - The list

/// A side's folder contents as a native table, with dragging to the other side and to and from Finder.
struct FileTable: NSViewRepresentable {
    struct Actions {
        var open: (SFTPEntry) -> Void
        /// To the folder shown on the other side.
        var copyAcross: ([SFTPEntry]) -> Void
        var copyAcrossTitle: (Int) -> String
        var canCopyAcross: Bool
        /// Server side: asks for a folder on this Mac.
        var downloadTo: (([SFTPEntry]) -> Void)?
        /// Mac side.
        var showInFinder: (([SFTPEntry]) -> Void)?
        /// Server side: files dropped from Finder or the Mac side, into a folder path or the one shown.
        var dropFiles: (([URL], String?) -> Void)?
        /// Mac side: server items dropped from the other side, into a folder path or the one shown.
        var dropRemote: (([String], String?) -> Void)?
        /// Server side: copies an item into a Mac folder that Finder chose, then reports.
        var promise: ((SFTPEntry, URL, @escaping (Error?) -> Void) -> Void)?
    }

    let pane: any FilePane
    let isRemote: Bool
    let entries: [SFTPEntry]
    @Binding var selection: Set<String>
    let actions: Actions
    let newFolder: () -> Void
    let rename: (SFTPEntry) -> Void
    let delete: ([SFTPEntry]) -> Void
    @Binding var renameNext: String?
    let focusPath: () -> Void

    func makeCoordinator() -> FileTableController { FileTableController() }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        controller.table = controller.makeTable(isRemote: isRemote)
        let scroll = NSScrollView()
        scroll.documentView = controller.table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        controller.update(self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
        // A tab behind the one on show is only transparent; AppKit would still drop files into its
        // list, and so onto another server. Hidden, it takes no drops, clicks or keys.
        scroll.isHidden = !context.environment.isActiveTab
    }
}

/// Server items being dragged: a file promise for Finder, and their paths for the Mac side.
final class RemoteItemPromise: NSFilePromiseProvider {
    static let pathType = NSPasteboard.PasteboardType("app.meiconnect.remote-path")

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [Self.pathType]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == Self.pathType ? (userInfo as? SFTPEntry)?.path : super.pasteboardPropertyList(forType: type)
    }
}

final class FileTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                                 NSFilePromiseProviderDelegate, NSTextFieldDelegate {
    var table: FileTableView!
    private var list: FileTable?
    private var rows: [SFTPEntry] = []
    private var isUpdating = false
    private var isRemote = false
    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private enum Column: String, CaseIterable {
        case name, modified, size, permissions

        var title: String {
            switch self {
            case .name: return "Name"
            case .modified: return "Date Modified"
            case .size: return "Size"
            case .permissions: return "Permissions"
            }
        }
    }

    func makeTable(isRemote: Bool) -> FileTableView {
        self.isRemote = isRemote
        let table = FileTableView()
        table.controller = self
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 22
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            switch column {
            case .name: tableColumn.width = 220; tableColumn.minWidth = 120
            case .modified: tableColumn.width = 150; tableColumn.minWidth = 90
            case .size: tableColumn.width = 70; tableColumn.minWidth = 55
            case .permissions: tableColumn.width = 90; tableColumn.minWidth = 75
            }
            if column == .size { tableColumn.headerCell.alignment = .right }
            table.addTableColumn(tableColumn)
        }
        table.sortDescriptors = [Self.storedSort]
        table.headerView?.menu = NSMenu()
        table.headerView?.menu?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.registerForDraggedTypes(isRemote ? [.fileURL] : [RemoteItemPromise.pathType])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.draggingDestinationFeedbackStyle = .regular
        return table
    }

    func update(_ list: FileTable) {
        self.list = list
        let sorted = sort(list.entries)
        if sorted != rows {
            rows = sorted
            isUpdating = true
            table.reloadData()
            isUpdating = false
        }
        if let name = list.renameNext, let row = rows.firstIndex(where: { $0.name == name }) {
            DispatchQueue.main.async { [weak self] in
                list.renameNext = nil
                self?.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                self?.table.scrollRowToVisible(row)
                self?.beginRename()
            }
        }
        let wanted = IndexSet(rows.indices.filter { list.selection.contains(rows[$0].path) })
        if wanted != table.selectedRowIndexes {
            isUpdating = true
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            isUpdating = false
        }
    }

    // MARK: Sort order: one for every list, kept until it is changed

    private static let sortColumnKey = "filesSortColumn"
    private static let sortAscendingKey = "filesSortAscending"
    static let foldersOnTopKey = "filesFoldersOnTop"

    private static var storedSort: NSSortDescriptor {
        let defaults = UserDefaults.standard
        let column = Column(rawValue: defaults.string(forKey: sortColumnKey) ?? "") ?? .name
        return NSSortDescriptor(key: column.rawValue, ascending: defaults.object(forKey: sortAscendingKey) as? Bool ?? true)
    }

    /// Like Finder: folders on top, only when sorting by name.
    static var foldersOnTop: Bool { UserDefaults.standard.object(forKey: foldersOnTopKey) as? Bool ?? true }

    private var appliedFoldersOnTop = FileTableController.foldersOnTop

    /// Another list or Settings changed the order: follow it.
    @objc private func defaultsChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let table = self.table, let list = self.list else { return }
            let stored = Self.storedSort
            let current = table.sortDescriptors.first
            guard current?.key != stored.key || current?.ascending != stored.ascending || self.appliedFoldersOnTop != Self.foldersOnTop
            else { return }
            self.appliedFoldersOnTop = Self.foldersOnTop
            if current?.key != stored.key || current?.ascending != stored.ascending { table.sortDescriptors = [stored] }
            self.rows = []
            self.update(list)
        }
    }

    /// By the chosen column; folders first only by name, when that is on.
    private func sort(_ entries: [SFTPEntry]) -> [SFTPEntry] {
        let descriptor = table.sortDescriptors.first
        let ascending = descriptor?.ascending ?? true
        let column = Column(rawValue: descriptor?.key ?? "") ?? .name
        let foldersFirst = column == .name && Self.foldersOnTop
        return entries.sorted { a, b in
            if foldersFirst, a.isDirectory != b.isDirectory { return a.isDirectory }
            let order: ComparisonResult
            switch column {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .modified: order = (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
            case .size: order = (a.size ?? 0) == (b.size ?? 0) ? .orderedSame : ((a.size ?? 0) < (b.size ?? 0) ? .orderedAscending : .orderedDescending)
            case .permissions: order = a.permissionsText.compare(b.permissionsText)
            }
            if order == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    // MARK: Data

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let list else { return }
        if let descriptor = tableView.sortDescriptors.first, let key = descriptor.key {
            UserDefaults.standard.set(key, forKey: Self.sortColumnKey)
            UserDefaults.standard.set(descriptor.ascending, forKey: Self.sortAscendingKey)
        }
        rows = []
        update(list)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let entry = rows[row]
        let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NSTableCellView ?? makeCell(column)
        switch column {
        case .name:
            cell.textField?.stringValue = entry.name
            cell.imageView?.image = isRemote ? Self.icon(for: entry) : NSWorkspace.shared.icon(forFile: entry.path)
            cell.imageView?.image?.size = NSSize(width: 16, height: 16)
            cell.textField?.textColor = entry.isHidden ? .secondaryLabelColor : .labelColor
        case .modified:
            cell.textField?.stringValue = entry.modified?.formatted(date: .abbreviated, time: .shortened) ?? ""
        case .size:
            cell.textField?.stringValue = entry.isDirectory ? "--" : ByteCountFormatter.string(fromByteCount: Int64(entry.size ?? 0), countStyle: .file)
        case .permissions:
            cell.textField?.stringValue = entry.permissionsText
        }
        return cell
    }

    private func makeCell(_ column: Column) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier(column.rawValue)
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        text.textColor = column == .name ? .labelColor : .secondaryLabelColor
        if column == .permissions { text.font = .monospacedSystemFont(ofSize: 11, weight: .regular) }
        if column == .size { text.alignment = .right }
        cell.addSubview(text)
        cell.textField = text
        var constraints = [text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                           text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2)]
        if column == .name {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            constraints += [image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                            image.widthAnchor.constraint(equalToConstant: 16), image.heightAnchor.constraint(equalToConstant: 16),
                            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6)]
        } else {
            constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    private static func icon(for entry: SFTPEntry) -> NSImage {
        let type: UTType = entry.isDirectory ? .folder : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
        return NSWorkspace.shared.icon(for: type)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, let list else { return }
        let paths = Set(table.selectedRowIndexes.map { rows[$0].path })
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared()?.isVisible == true { QLPreviewPanel.shared()?.reloadData() }
        DispatchQueue.main.async { list.selection = paths }
    }

    // MARK: Actions

    @objc private func doubleClicked() {
        let row = table.clickedRow
        guard row >= 0, row < rows.count else { return }
        list?.actions.open(rows[row])
    }

    private var selectedEntries: [SFTPEntry] { table.selectedRowIndexes.filter { $0 < rows.count }.map { rows[$0] } }

    /// ⌘↓ and ⌘O: a folder opens in the list; files open (on the server: download).
    func openSelection() {
        let chosen = selectedEntries
        if chosen.count == 1 { list?.actions.open(chosen[0]) } else { chosen.filter { !$0.isDirectory }.forEach { list?.actions.open($0) } }
    }

    var pane: (any FilePane)? { list?.pane }

    func focusPath() { list?.focusPath() }

    func newFolder() { list?.newFolder() }

    // MARK: Renaming in place, like Finder

    private var renaming: (field: NSTextField, entry: SFTPEntry, cancelled: Bool)?

    func beginRename() {
        guard renaming == nil, table.selectedRowIndexes.count == 1, let row = table.selectedRowIndexes.first, row < rows.count,
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        let entry = rows[row]
        renaming = (field, entry, false)
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .labelColor
        field.delegate = self
        table.window?.makeFirstResponder(field)
        let stem = entry.isDirectory ? entry.name : (entry.name as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem.isEmpty ? entry.name : stem).utf16.count)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let renaming, control === renaming.field else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            self.renaming?.cancelled = true
            renaming.field.stringValue = renaming.entry.name
            table.window?.makeFirstResponder(table)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let renaming, notification.object as? NSTextField === renaming.field else { return }
        self.renaming = nil
        let field = renaming.field
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.textColor = renaming.entry.isHidden ? .secondaryLabelColor : .labelColor
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if renaming.cancelled || name.isEmpty || name == renaming.entry.name || name.contains("/") {
            field.stringValue = renaming.entry.name
        } else {
            pane?.rename(renaming.entry, to: name)
        }
        if table.window?.firstResponder !== table { table.window?.makeFirstResponder(table) }
    }

    // MARK: Copy and paste, also with Finder

    /// ⌘C: Mac files as file URLs (Finder can paste them), server items as their paths.
    func copySelection() {
        let chosen = selectedEntries
        guard !chosen.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if isRemote {
            pasteboard.writeObjects(chosen.map { entry in
                let item = NSPasteboardItem()
                item.setString(entry.path, forType: RemoteItemPromise.pathType)
                return item
            })
        } else {
            pasteboard.writeObjects(chosen.map { URL(fileURLWithPath: $0.path) as NSURL })
        }
    }

    /// ⌘V: copies what the other side (or Finder) copied into the folder shown here.
    func paste() {
        let pasteboard = NSPasteboard.general
        guard let actions = list?.actions else { return }
        if isRemote {
            guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  !urls.isEmpty else { return NSSound.beep() }
            actions.dropFiles?(urls, nil)
        } else {
            let paths = pasteboard.pasteboardItems?.compactMap { $0.string(forType: RemoteItemPromise.pathType) } ?? []
            guard !paths.isEmpty, let dropRemote = actions.dropRemote else { return NSSound.beep() }
            dropRemote(paths, nil)
        }
    }

    // MARK: Quick Look (this Mac)

    var previewURLs: [URL] { isRemote ? [] : selectedEntries.map { URL(fileURLWithPath: $0.path) } }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == Column.name.rawValue && row < rows.count ? rows[row].name : nil
    }

    func deleteSelection() {
        if !selectedEntries.isEmpty { list?.delete(selectedEntries) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.headerView?.menu {
            let item = ActionMenuItem("Keep Folders on Top When Sorting by Name") {
                UserDefaults.standard.set(!Self.foldersOnTop, forKey: Self.foldersOnTopKey)
            }
            item.state = Self.foldersOnTop ? .on : .off
            menu.addItem(item)
            return
        }
        let row = table.clickedRow
        if row >= 0, row < rows.count, !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        let chosen = row >= 0 ? selectedEntries : []
        guard let list else { return }
        func add(_ title: String, isEnabled: Bool = true, _ action: @escaping () -> Void) {
            menu.addItem(ActionMenuItem(title, isEnabled: isEnabled, action))
        }
        let actions = list.actions
        if chosen.count == 1, chosen[0].isDirectory { add("Open") { actions.open(chosen[0]) } }
        if !chosen.isEmpty {
            add(actions.copyAcrossTitle(chosen.count), isEnabled: actions.canCopyAcross) { actions.copyAcross(chosen) }
            if let downloadTo = actions.downloadTo { add("Download To…") { downloadTo(chosen) } }
            if let showInFinder = actions.showInFinder { add("Show in Finder") { showInFinder(chosen) } }
            menu.addItem(.separator())
            if chosen.count == 1 { add("Rename") { [weak self] in self?.beginRename() } }
            add("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(chosen.map(\.path).joined(separator: "\n"), forType: .string)
            }
            menu.addItem(.separator())
            let count = chosen.count == 1 ? "" : " \(chosen.count) Items"
            add(isRemote ? "Delete\(count)…" : "Move\(count) to Trash") { list.delete(chosen) }
            menu.addItem(.separator())
        }
        add("New Folder") { list.newFolder() }
        if chosen.isEmpty, let showInFinder = actions.showInFinder { add("Show in Finder") { showInFinder([]) } }
        add("Refresh") { list.pane.refresh() }
    }

    // MARK: Dragging out

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let entry = rows[row]
        guard isRemote else { return URL(fileURLWithPath: entry.path) as NSURL }
        let type: UTType = entry.isDirectory ? .folder : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
        let provider = RemoteItemPromise(fileType: type.identifier, delegate: self)
        provider.userInfo = entry
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (provider.userInfo as? SFTPEntry)?.name ?? "file"
    }

    /// Finder asks for each file once it is dropped. Runs on `promiseQueue` and waits for the copy,
    /// so that Finder knows when the file is complete.
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let entry = provider.userInfo as? SFTPEntry else { return completionHandler(CocoaError(.fileWriteUnknown)) }
        let folder = url.deletingLastPathComponent()
        let done = DispatchSemaphore(value: 0)
        var result: Error?
        DispatchQueue.main.async { [weak self] in
            guard let promise = self?.list?.actions.promise else {
                result = CocoaError(.fileWriteUnknown)
                done.signal()
                return
            }
            promise(entry, folder) { error in
                result = error is CancellationError ? nil : error
                done.signal()
            }
        }
        done.wait()
        completionHandler(result)
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { promiseQueue }

    // MARK: Dropping in

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard (info.draggingSource as? NSTableView) !== table else { return [] }
        let pasteboard = info.draggingPasteboard
        let accepted = isRemote
            ? pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            : pasteboard.availableType(from: [RemoteItemPromise.pathType]) != nil
        guard accepted else { return [] }
        if dropOperation == .on, row < rows.count, rows[row].isDirectory { return .copy }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let actions = list?.actions else { return false }
        let folder = row >= 0 && row < rows.count && rows[row].isDirectory ? rows[row].path : nil
        let pasteboard = info.draggingPasteboard
        if isRemote {
            guard let dropFiles = actions.dropFiles,
                  let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  !urls.isEmpty else { return false }
            dropFiles(urls, folder)
        } else {
            let paths = pasteboard.pasteboardItems?.compactMap { $0.string(forType: RemoteItemPromise.pathType) } ?? []
            guard let dropRemote = actions.dropRemote, !paths.isEmpty else { return false }
            dropRemote(paths, folder)
        }
        return true
    }
}

/// The keyboard works as in a Finder list:
/// Return renames, ⌘↓ or ⌘O opens, ⌘↑ goes up, ⌘[ and ⌘] go back and forward, ⌘⌫ deletes,
/// ⇧⌘N makes a folder, ⇧⌘G types a path, ⇧⌘. shows hidden files, ⌘C and ⌘V copy,
/// Space shows Quick Look (this Mac), ⌥↑ and ⌥↓ go to the first and last item, letters select by name.
/// Tab goes to the other side.
final class FileTableView: NSTableView, QLPreviewPanelDataSource {
    weak var controller: FileTableController?

    override func keyDown(with event: NSEvent) {
        let keys = event.charactersIgnoringModifiers ?? ""
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = keys.unicodeScalars.first.map { Int($0.value) } ?? 0
        switch (key, flags) {
        case (13, []), (3, []): // Return, Enter
            controller?.beginRename()
        case (32, []):
            togglePreview()
        case (9, []), (25, [.shift]): // Tab, Shift-Tab
            focusOtherSide()
        case (NSUpArrowFunctionKey, [.option]):
            selectRow(0)
        case (NSDownArrowFunctionKey, [.option]):
            selectRow(numberOfRows - 1)
        default:
            if !handleCommand(event) { super.keyDown(with: event) }
        }
    }

    /// Takes these keys ahead of the menu bar (⇧⌘N, ⌘O, …) while the list has the focus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        return handleCommand(event) || super.performKeyEquivalent(with: event)
    }

    private func handleCommand(_ event: NSEvent) -> Bool {
        guard let controller, let pane = controller.pane else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keys = (event.charactersIgnoringModifiers ?? "").lowercased()
        let key = keys.unicodeScalars.first.map { Int($0.value) } ?? 0
        switch (key, flags) {
        case (NSDownArrowFunctionKey, [.command]), (Int(("o" as UnicodeScalar).value), [.command]):
            controller.openSelection()
        case (NSUpArrowFunctionKey, [.command]):
            pane.goUp()
        case (Int(("[" as UnicodeScalar).value), [.command]):
            pane.goBack()
        case (Int(("]" as UnicodeScalar).value), [.command]):
            pane.goForward()
        case (127, [.command]), (NSDeleteFunctionKey, [.command]):
            controller.deleteSelection()
        case (Int(("n" as UnicodeScalar).value), [.command, .shift]):
            controller.newFolder()
        case (Int(("g" as UnicodeScalar).value), [.command, .shift]):
            controller.focusPath()
        case (Int(("." as UnicodeScalar).value), [.command, .shift]), (Int((">" as UnicodeScalar).value), [.command, .shift]):
            pane.showsHidden.toggle()
        case (Int(("c" as UnicodeScalar).value), [.command]):
            controller.copySelection()
        case (Int(("v" as UnicodeScalar).value), [.command]):
            controller.paste()
        default:
            return false
        }
        return true
    }

    private func selectRow(_ row: Int) {
        guard row >= 0, row < numberOfRows else { return }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    /// The list on the other side of the same files tab.
    private func focusOtherSide() {
        func tables(_ view: NSView) -> [FileTableView] {
            ((view as? FileTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
        }
        var ancestor = superview
        while let view = ancestor {
            let found = tables(view)
            if found.count >= 2, let other = found.first(where: { $0 !== self }) {
                window?.makeFirstResponder(other)
                if other.selectedRow < 0, other.numberOfRows > 0 { other.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
                return
            }
            ancestor = view.superview
        }
    }

    // MARK: Quick Look

    private func togglePreview() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.orderOut(nil)
        } else if !(controller?.previewURLs.isEmpty ?? true) {
            panel.makeKeyAndOrderFront(nil)
        } else {
            NSSound.beep()
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { !(controller?.previewURLs.isEmpty ?? true) }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { controller?.previewURLs.count ?? 0 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        controller?.previewURLs[index] as NSURL?
    }
}
