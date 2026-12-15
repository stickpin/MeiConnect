import AppKit
import MeiConnectCore
import SwiftUI
import UniformTypeIdentifiers

/// A row of the connections list with the rows inside it.
struct ListRow: Equatable {
    enum Content: Equatable {
        case document(name: String, isLocked: Bool, isEdited: Bool)
        case item(Item, viaSSM: Bool, isConnected: Bool)
        /// The header of a file that is locked or could not be read, and the row below it.
        case closed(ClosedDocument)
        case closedDetail(ClosedDocument)
    }

    /// The same for as long as the row stands for the same thing.
    var key: String
    var ref: NodeRef?
    var content: Content
    var isExpanded = false
    var children: [ListRow] = []

    var item: Item? { if case .item(let item, _, _) = content { item } else { nil } }
    var isFolder: Bool { item?.type == .folder }
    var isHeader: Bool {
        switch content {
        case .document, .closed: true
        case .item, .closedDetail: false
        }
    }
}

struct DropSpot: Equatable {
    var documentID: String
    var place: DropPlace
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, isEnabled: Bool = true, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        self.isEnabled = isEnabled
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

/// The connections list: AppKit's outline view, with its own selection, menus and dragging.
/// SwiftUI's list has no reliable way to move rows between folders, and what it selects and what it
/// shows as selected can differ after a move. The rows themselves are drawn by SwiftUI.
struct ConnectionList: NSViewRepresentable {
    let rows: [ListRow]
    let selectedTag: String?
    /// Off while searching: results have no order to change.
    let allowsDragging: Bool
    let cell: (_ row: ListRow, _ isSelected: Bool) -> AnyView
    /// The menu of a row, or of the empty space when nil.
    let menu: (ListRow?) -> [NSMenuItem]
    /// Where the list was scrolled to the last time it was shown.
    let scrollOffset: CGFloat
    let onScroll: (CGFloat) -> Void
    let onSelect: (String?) -> Void
    let onExpand: (_ itemID: String, _ isExpanded: Bool) -> Void
    let onOpen: (NodeRef) -> Void
    let onDisconnect: (_ itemID: String) -> Void
    let canDrop: (NodeRef, DropSpot) -> Bool
    let onDrop: (NodeRef, DropSpot) -> Void

    func makeCoordinator() -> ListController { ListController(self) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }
}

@MainActor
final class ListController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    /// What the outline view holds on to for a row.
    private final class Node: NSObject {
        var row: ListRow
        weak var parent: Node?
        var children: [Node] = []
        init(_ row: ListRow) { self.row = row }
    }

    private static let dragType = NSPasteboard.PasteboardType(UTType.meiconnectItem.identifier)

    let scroll = ListScrollView()
    private let outline = ListOutlineView()
    private var list: ConnectionList
    private var roots: [Node] = []
    private var nodes: [String: Node] = [:]
    /// Changes of the outline view that come from the model, not from the user.
    private var isUpdating = false
    /// Until the list is back where it was, its scrolling is not reported.
    private var isRestoring = true

    init(_ list: ConnectionList) {
        self.list = list
        super.init()
        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .custom
        outline.rowHeight = 32
        outline.intercellSpacing = NSSize(width: 3, height: 0)
        outline.indentationPerLevel = 12
        outline.floatsGroupRows = false
        outline.backgroundColor = .clear
        outline.focusRingType = .none
        outline.allowsMultipleSelection = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onReturn = { [weak self] in self?.open(row: self?.outline.selectedRow ?? -1) }
        outline.menu = NSMenu()
        outline.menu?.autoenablesItems = false
        // Otherwise macOS adds its Services at the end, or only a line when there are none.
        outline.menu?.allowsContextMenuPlugIns = false
        outline.menu?.delegate = self
        outline.registerForDraggedTypes([Self.dragType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
    }

    @objc private func scrolled() {
        guard !isRestoring else { return }
        list.onScroll(scroll.contentView.bounds.origin.y)
    }

    /// Back to where the list was, once its rows have their size.
    private func restoreScrolling() {
        guard isRestoring else { return }
        DispatchQueue.main.async { [self] in
            scroll.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let top = -clip.contentInsets.top
            let bottom = max(top, outline.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(list.scrollOffset, top), bottom)))
            scroll.reflectScrolledClipView(clip)
            isRestoring = false
        }
    }

    // MARK: - Contents

    func update(_ list: ConnectionList) {
        self.list = list
        isUpdating = true
        defer { isUpdating = false }
        let known = nodes
        nodes = [:]
        func node(_ row: ListRow, in parent: Node?) -> Node {
            let node = (nodes[row.key] == nil ? known[row.key] : nil) ?? Node(row)
            nodes[row.key] = node
            node.row = row
            node.parent = parent
            return node
        }
        var isSame = true
        func build(_ rows: [ListRow], in parent: Node?, _ old: [Node]) -> [Node] {
            let new = rows.map { node($0, in: parent) }
            if !new.elementsEqual(old, by: ===) { isSame = false }
            for item in new { item.children = build(item.row.children, in: item, item.children) }
            return new
        }
        roots = build(list.rows, in: nil, roots)
        if !isSame { outline.reloadData() }
        expand(roots)
        let selected = list.selectedTag.flatMap { tag in nodes.values.first { $0.row.ref?.tag == tag && $0.row.item != nil } }
        let row = selected.map(outline.row(forItem:)) ?? -1
        if row != outline.selectedRow {
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
        }
        refresh()
        scroll.tile()
        restoreScrolling()
    }

    private func expand(_ nodes: [Node]) {
        for node in nodes where node.row.isFolder {
            if node.row.isExpanded != outline.isItemExpanded(node) {
                if node.row.isExpanded { outline.expandItem(node) } else { outline.collapseItem(node) }
            }
            if node.row.isExpanded { expand(node.children) }
        }
    }

    /// Draws the rows in view again.
    private func refresh() {
        outline.enumerateAvailableRowViews { _, row in
            if let node = self.outline.item(atRow: row) as? Node,
               let cell = self.outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? ListCell {
                self.fill(cell, node, isSelected: row == self.outline.selectedRow)
            }
        }
    }

    private func fill(_ cell: ListCell, _ node: Node, isSelected: Bool) {
        var disconnect: (() -> Void)?
        if case .item(let item, _, true) = node.row.content {
            disconnect = { [weak self] in self?.list.onDisconnect(item.id) }
        }
        let takesClicks = if case .closedDetail = node.row.content { true } else { false }
        cell.show(node.row, isSelected: isSelected, takesClicks: takesClicks, onDisconnect: disconnect) { list.cell(node.row, isSelected) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? (item == nil ? roots.count : 0)
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? Node)?.row.isFolder == true }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { (item as? Node)?.row.isHeader == true }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let row = (item as? Node)?.row else { return 32 }
        if row.isHeader { return 19 }
        if case .closedDetail(let closed) = row.content, case .unreadable(let reason) = closed.reason {
            let size = NSSize(width: max(100, outlineView.bounds.width - 46), height: .greatestFiniteMagnitude)
            let text = (reason as NSString).boundingRect(with: size, options: .usesLineFragmentOrigin,
                                                         attributes: [.font: NSFont.systemFont(ofSize: 10)])
            return min(4 * 13, ceil(text.height)) + 42
        }
        return 32
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ListRowView() }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: nil) as? ListCell ?? ListCell()
        cell.identifier = identifier
        fill(cell, node, isSelected: outlineView.row(forItem: node) == outlineView.selectedRow && outlineView.selectedRow >= 0)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? Node)?.row.item?.name
    }

    // MARK: - Selecting and opening

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node)?.row.item != nil }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, !isCollapsing else { return }
        refresh()
        list.onSelect((outline.item(atRow: outline.selectedRow) as? Node)?.row.ref?.tag)
    }

    func outlineViewItemDidExpand(_ notification: Notification) { expansionChanged(notification, true) }

    /// The selected item stays selected when its folder closes.
    func outlineViewItemWillCollapse(_ notification: Notification) { isCollapsing = true }

    private var isCollapsing = false

    func outlineViewItemDidCollapse(_ notification: Notification) {
        isCollapsing = false
        expansionChanged(notification, false)
    }

    private func expansionChanged(_ notification: Notification, _ isExpanded: Bool) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? Node, let id = node.row.item?.id,
              node.row.isExpanded != isExpanded else { return }
        list.onExpand(id, isExpanded)
    }

    @objc private func doubleClicked() { open(row: outline.clickedRow) }

    private func open(row: Int) {
        guard let row = (outline.item(atRow: row) as? Node)?.row, row.item != nil, let ref = row.ref else { return }
        list.onOpen(ref)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = list.menu((outline.item(atRow: outline.clickedRow) as? Node)?.row)
    }

    /// No line without anything below it.
    func menuWillOpen(_ menu: NSMenu) {
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    // MARK: - Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard list.allowsDragging, let row = (item as? Node)?.row, row.item != nil, let ref = row.ref else { return nil }
        let content = NSPasteboardItem()
        content.setString(ref.tag, forType: Self.dragType)
        return content
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let (_, _, parent, childIndex) = drop(info, item as? Node, index) else { return [] }
        outline.setDropItem(parent, dropChildIndex: childIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let (dragged, spot, _, _) = drop(info, item as? Node, index) else { return false }
        list.onDrop(dragged, spot)
        return true
    }

    /// What a drop does, and where the outline view shows it: on a folder (index -1), or as a line before a child.
    private func drop(_ info: NSDraggingInfo, _ node: Node?, _ index: Int) -> (NodeRef, DropSpot, Node?, Int)? {
        guard list.allowsDragging, info.draggingSource as? NSOutlineView === outline,
              let dragged = info.draggingPasteboard.string(forType: Self.dragType).flatMap(NodeRef.init(tag:)) else { return nil }
        var parent = node
        var index = index
        if let target = node, !target.row.isFolder, let siblings = siblings(of: target), let position = siblings.firstIndex(of: target) {
            // On a connection: next to it. On the name of a document: its first item.
            let rect = outline.rect(ofRow: outline.row(forItem: target))
            let isBelow = target.row.isHeader || outline.convert(info.draggingLocation, from: nil).y > rect.midY
            parent = target.parent
            index = position + (isBelow ? 1 : 0)
        }
        if parent == nil, index < 0 {
            // Below all rows: the end of the document that the item is in.
            index = (roots.lastIndex { $0.row.ref?.documentID == dragged.documentID } ?? -1) + 1
        }
        guard let (spot, line) = Self.spot(in: parent?.row, parent?.row.children ?? roots.map(\.row), index),
              list.canDrop(dragged, spot) else { return nil }
        return (dragged, spot, parent, line)
    }

    private func siblings(of node: Node) -> [Node]? { node.parent?.children ?? roots }

    /// The place before child `index` of a folder, or of the list itself, where documents and their items
    /// follow each other. -1 is the folder itself. The second value is the index where the line belongs.
    static func spot(in folder: ListRow?, _ children: [ListRow], _ index: Int) -> (DropSpot, Int)? {
        if let folder, index < 0 || children.isEmpty {
            return folder.ref.flatMap { ref in ref.itemID.map { (DropSpot(documentID: ref.documentID, place: .into($0)), -1) } }
        }
        if children.indices.contains(index), let ref = children[index].ref, let id = children[index].item?.id {
            return (DropSpot(documentID: ref.documentID, place: .before(id)), index)
        }
        // After the last item before this place, skipping files that are closed.
        guard let last = children.prefix(max(0, index)).lastIndex(where: { $0.ref != nil }), let ref = children[last].ref else { return nil }
        let place = children[last].item.map { DropPlace.after($0.id) } ?? .top
        return (DropSpot(documentID: ref.documentID, place: place), last + 1)
    }
}

/// The scroll bar always keeps its space when it takes up any, as with a mouse, so that the rows stay
/// where they are. It is only visible when there is something to scroll.
final class ListScrollView: NSScrollView {
    override func tile() {
        let keepsSpace = scrollerStyle == .legacy
        if autohidesScrollers == keepsSpace { autohidesScrollers = !keepsSpace }
        if let bar = verticalScroller, bar.controlSize != .small { bar.controlSize = .small }
        super.tile()
        showBar()
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        showBar()
    }

    private func showBar() {
        guard scrollerStyle == .legacy, let bar = verticalScroller, let content = documentView else { return }
        let alpha: CGFloat = content.frame.height > contentView.bounds.height + 0.5 ? 1 : 0
        if bar.alphaValue != alpha { bar.alphaValue = alpha }
    }
}

private final class ListOutlineView: NSOutlineView {
    var onReturn: () -> Void = {}

    /// The first click already counts when another app is in front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn() } else { super.keyDown(with: event) }
    }
}

/// The selected row is always solid blue, also while a terminal has the keyboard.
private final class ListRowView: NSTableRowView {
    private var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: 6, yRadius: 6) }

    override var isEmphasized: Bool { get { true } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        shape.fill()
    }

    /// A frame around the folder that the dragged item would go into.
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 11, dy: 1), xRadius: 5, yRadius: 5)
        frame.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        frame.stroke()
    }
}

/// Shows a row drawn by SwiftUI. Clicks go to the list, except for the ⏏ button.
private final class ListCell: NSTableCellView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let eject = NSButton()
    private var shown: (row: ListRow, isSelected: Bool)?
    private var takesClicks = false
    private var onDisconnect: (() -> Void)?

    init() {
        super.init(frame: .zero)
        host.sizingOptions = []
        addSubview(host)
        eject.isTransparent = true
        eject.isBordered = false
        eject.title = ""
        eject.toolTip = "Disconnect"
        eject.setAccessibilityLabel("Disconnect")
        eject.target = self
        eject.action = #selector(disconnect)
        addSubview(eject)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ row: ListRow, isSelected: Bool, takesClicks: Bool, onDisconnect: (() -> Void)?, _ content: () -> AnyView) {
        self.takesClicks = takesClicks
        self.onDisconnect = onDisconnect
        eject.isHidden = onDisconnect == nil
        var plain = row
        plain.children = []
        guard shown?.row != plain || shown?.isSelected != isSelected else { return }
        shown = (plain, isSelected)
        host.rootView = content()
    }

    override func layout() {
        super.layout()
        host.frame = bounds
        eject.frame = NSRect(x: bounds.maxX - 18, y: 0, width: 22, height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // A right-click is for the menu, also on a button.
        let opensMenu = NSApp.currentEvent?.type == .rightMouseDown
        return !opensMenu && (takesClicks || hit === eject) ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func disconnect() { onDisconnect?() }

    /// The picture under the pointer while dragging.
    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return [] }
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        let component = NSDraggingImageComponent(key: .icon)
        component.contents = image
        component.frame = bounds
        return [component]
    }
}
