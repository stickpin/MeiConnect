import AppKit
import Carbon.HIToolbox

/// Draws the remote desktop and sends it the mouse and keyboard.
final class RDPView: NSView {
    weak var session: RDPSession?
    var client: MeiRDPClient? {
        didSet {
            pressedKeys.removeAll()
            desktopCursor = .arrow
            needsDisplay = true
        }
    }
    /// Desktop pixels per point: 2 with the Retina setting.
    var pixelScale: CGFloat = 1
    /// Hidden tabs skip drawing; the picture is fetched again when the tab returns.
    var isActive = false {
        didSet { if isActive, !oldValue { needsDisplay = true } }
    }
    var desktopCursor = NSCursor.arrow {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    private var picture: CGImage?
    private var pressedKeys = Set<UInt16>()
    private var commandWasUsed = false
    private var wheelRest = CGPoint.zero
    private var resizeTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .scaleProportionallyToFit
        layer?.backgroundColor = .black
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.releaseKeys()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { client != nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Picture

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard client == nil || isActive else { return }
        picture = client?.copyFrame()
        layer?.contents = picture
    }

    /// Where the desktop is drawn; smaller than the view when the server kept another size.
    private var pictureRect: CGRect {
        guard let picture, picture.width > 0, picture.height > 0 else { return bounds }
        let scale = min(bounds.width / CGFloat(picture.width), bounds.height / CGFloat(picture.height))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    var backingScale: CGFloat { window?.backingScaleFactor ?? 1 }

    /// The view's size as a desktop size; RDP wants an even width.
    var desktopSize: (width: UInt32, height: UInt32) {
        let width = UInt32(min(8192, max(640, bounds.width * pixelScale)))
        let height = UInt32(min(8192, max(480, bounds.height * pixelScale)))
        return (width & ~1, height)
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        super.setFrameSize(size)
        guard changed, client != nil else { return }
        // Once the size settles; every change makes the server redraw everything.
        resizeTimer?.invalidate()
        resizeTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.sendDesktopSize() }
    }

    func sendDesktopSize() {
        let size = desktopSize
        client?.resize(width: size.width, height: size.height)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: client == nil ? .arrow : desktopCursor)
    }

    // MARK: - Keyboard

    var hasKeyboard: Bool { window?.firstResponder === self && window?.isKeyWindow == true && NSApp.isActive }

    func takeKeyboard() {
        if isActive, window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    override func becomeFirstResponder() -> Bool {
        client?.sendFocus(withCapsLock: NSEvent.modifierFlags.contains(.capsLock))
        return true
    }

    override func resignFirstResponder() -> Bool {
        releaseKeys()
        return true
    }

    /// Keys still down when the keyboard goes elsewhere would stay down on the server.
    private func releaseKeys() {
        pressedKeys.forEach { client?.sendKey($0, down: false, isRepeat: false) }
        pressedKeys.removeAll()
    }

    private func tap(_ key: Int, holding modifier: Int) {
        client?.sendKey(UInt16(modifier), down: true, isRepeat: false)
        client?.sendKey(UInt16(key), down: true, isRepeat: false)
        client?.sendKey(UInt16(key), down: false, isRepeat: false)
        client?.sendKey(UInt16(modifier), down: false, isRepeat: false)
    }

    /// ⌘ with one of these does what it does on a Mac, as Ctrl on the server.
    private static let editingKeys: Set<Int> = [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_F, kVK_ANSI_S, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z]

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard client != nil, window?.firstResponder === self, event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command, Self.editingKeys.contains(Int(event.keyCode)) {
            commandWasUsed = true
            session?.shareClipboard() // So ⌘V pastes what was copied a moment ago.
            tap(Int(event.keyCode), holding: kVK_Control)
            return true
        }
        // Ctrl and Alt shortcuts belong to the server; those with ⌘ go to the menus first.
        guard !flags.contains(.command), !flags.isDisjoint(with: [.control, .option]) else { return false }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            // Not a shortcut of MeiConnect: ⌘ is the Windows key. AppKit sends no key-up here.
            commandWasUsed = true
            if !event.isARepeat { tap(Int(event.keyCode), holding: kVK_Command) }
            return
        }
        pressedKeys.insert(event.keyCode)
        client?.sendKey(event.keyCode, down: true, isRepeat: event.isARepeat)
    }

    override func keyUp(with event: NSEvent) {
        guard pressedKeys.remove(event.keyCode) != nil else { return }
        client?.sendKey(event.keyCode, down: false, isRepeat: false)
    }

    override func flagsChanged(with event: NSEvent) {
        let key = event.keyCode
        let flag: UInt
        switch Int(key) {
        case kVK_Shift: flag = UInt(NX_DEVICELSHIFTKEYMASK)
        case kVK_RightShift: flag = UInt(NX_DEVICERSHIFTKEYMASK)
        case kVK_Control: flag = UInt(NX_DEVICELCTLKEYMASK)
        case kVK_RightControl: flag = UInt(NX_DEVICERCTLKEYMASK)
        case kVK_Option: flag = UInt(NX_DEVICELALTKEYMASK)
        case kVK_RightOption: flag = UInt(NX_DEVICERALTKEYMASK)
        case kVK_CapsLock:
            // macOS reports one change per press, so the server gets a whole press.
            client?.sendKey(key, down: true, isRepeat: false)
            client?.sendKey(key, down: false, isRepeat: false)
            return
        case kVK_Command, kVK_RightCommand:
            // Sent only when ⌘ was pressed alone; otherwise ⌘C would open the Start menu.
            if event.modifierFlags.contains(.command) {
                commandWasUsed = !event.modifierFlags.isDisjoint(with: [.control, .option, .shift])
            } else if !commandWasUsed {
                client?.sendKey(UInt16(kVK_Command), down: true, isRepeat: false)
                client?.sendKey(UInt16(kVK_Command), down: false, isRepeat: false)
            }
            return
        default: return
        }
        let isDown = event.modifierFlags.rawValue & flag != 0
        guard isDown != pressedKeys.contains(key) else { return }
        if isDown { pressedKeys.insert(key) } else { pressedKeys.remove(key) }
        client?.sendKey(key, down: isDown, isRepeat: false)
    }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func position(_ event: NSEvent) -> (x: UInt16, y: UInt16) {
        let rect = pictureRect
        let point = convert(event.locationInWindow, from: nil)
        let width = CGFloat(picture?.width ?? 1), height = CGFloat(picture?.height ?? 1)
        let x = (point.x - rect.minX) / max(1, rect.width) * width
        let y = (point.y - rect.minY) / max(1, rect.height) * height
        return (UInt16(min(max(0, x), width - 1)), UInt16(min(max(0, y), height - 1)))
    }

    private func move(_ event: NSEvent) {
        let at = position(event)
        client?.sendMouseMove(x: at.x, y: at.y)
    }

    private func button(_ button: MeiRDPMouseButton, down: Bool, _ event: NSEvent) {
        let at = position(event)
        if down { takeKeyboard() }
        client?.send(button, down: down, x: at.x, y: at.y)
    }

    private func otherButton(_ event: NSEvent) -> MeiRDPMouseButton? {
        switch event.buttonNumber {
        case 2: return .middle
        case 3: return .back
        case 4: return .forward
        default: return nil
        }
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    override func mouseDown(with event: NSEvent) { button(.left, down: true, event) }
    override func mouseUp(with event: NSEvent) { button(.left, down: false, event) }
    override func rightMouseDown(with event: NSEvent) { button(.right, down: true, event) }
    override func rightMouseUp(with event: NSEvent) { button(.right, down: false, event) }
    override func otherMouseDown(with event: NSEvent) { otherButton(event).map { button($0, down: true, event) } }
    override func otherMouseUp(with event: NSEvent) { otherButton(event).map { button($0, down: false, event) } }

    override func scrollWheel(with event: NSEvent) {
        func units(_ delta: CGFloat) -> CGFloat {
            if event.hasPreciseScrollingDeltas { return delta * 3 } // 40 points are one notch.
            return delta == 0 ? 0 : (delta > 0 ? 1 : -1) * min(600, max(40, abs(delta) * 60))
        }
        wheelRest.x -= units(event.scrollingDeltaX)
        wheelRest.y += units(event.scrollingDeltaY)
        for horizontal in [false, true] {
            let rest = horizontal ? wheelRest.x : wheelRest.y
            guard abs(rest) >= 10 else { continue }
            client?.sendWheel(Int32(rest), horizontal: horizontal)
            if horizontal { wheelRest.x = 0 } else { wheelRest.y = 0 }
        }
    }
}
