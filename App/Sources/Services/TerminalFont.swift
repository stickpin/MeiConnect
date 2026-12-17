import AppKit
import SwiftTerm

/// Font of the built-in terminal. Defaults to what RoyalTSX uses: Monaco 11.
struct TerminalFont: Equatable {
    /// Stands for the system's monospaced font (SF Mono), which has no public family name.
    static let systemFamily = "System Monospaced"
    static let standard = TerminalFont(family: "Monaco", size: 11)
    static let sizes: ClosedRange<Double> = 8...32

    var family: String
    var size: Double

    var nsFont: NSFont {
        let size = CGFloat(size)
        let named = family == Self.systemFamily ? nil
            : NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        let font = named ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        // Whole-point character width, like RoyalTSX (Monaco 11: 6.67 becomes 7).
        let width = font.advancement(forGlyph: font.glyph(withName: "W")).width.rounded()
        let descriptor = font.fontDescriptor.addingAttributes([.fixedAdvance: width])
        return NSFont(descriptor: descriptor, size: size) ?? font
    }

    /// Installed fixed-width font families.
    static let families: [String] = {
        let manager = NSFontManager.shared
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 11)?.familyName })
            .filter { !$0.hasPrefix(".") && $0 != "Apple Color Emoji" && $0 != "Apple Braille" }
        return [systemFamily] + families.union([standard.family]).sorted()
    }()

    private static let familyKey = "terminalFontFamily"
    private static let sizeKey = "terminalFontSize"

    static func load(from defaults: UserDefaults = .standard) -> TerminalFont {
        let size = defaults.double(forKey: sizeKey)
        return TerminalFont(family: defaults.string(forKey: familyKey) ?? standard.family,
                            size: sizes.contains(size) ? size : standard.size)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(family, forKey: Self.familyKey)
        defaults.set(size, forKey: Self.sizeKey)
    }
}

/// The built-in terminal, with a cursor that never blinks. Programs may still change its
/// shape; many reset it to the blinking default when they exit, so that is made steady too.
final class SessionTerminalView: LocalProcessTerminalView {
    /// Settings: which Option key sends Meta (Esc + key) instead of typing characters such as @ or € .
    static let optionKeyDefault = "terminalOptionAsMeta"

    enum OptionAsMeta: String, CaseIterable {
        case off, left, both

        var title: String {
            switch self {
            case .off: return "Off"
            case .left: return "Left Option only"
            case .both: return "Both Option keys"
            }
        }

        static var current: OptionAsMeta {
            UserDefaults.standard.string(forKey: optionKeyDefault).flatMap(OptionAsMeta.init) ?? .off
        }
    }

    /// SwiftTerm's keyDown can't be overridden, so a key monitor sets the Option behaviour for each key first.
    @MainActor static let optionMonitor: Any? = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard let view = event.window?.firstResponder as? SessionTerminalView else { return event }
        return view.prepare(event) ? event : nil
    }

    /// Set while the session has ended: Return starts it again.
    var onReconnect: (() -> Void)?

    /// Sets Meta for this key; returns false when the key was handled here.
    private func prepare(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let onReconnect, flags.isEmpty, event.keyCode == 36 || event.keyCode == 76 {
            onReconnect()
            return false
        }
        guard flags.contains(.option), !flags.contains(.command) else { return true }
        // Device bits of the left and right Option keys.
        let isLeft = event.modifierFlags.rawValue & 0x20 != 0
        let meta: Bool
        switch OptionAsMeta.current {
        case .off: meta = false
        case .left: meta = isLeft
        case .both: meta = true
        }
        optionAsMetaKey = meta
        if !meta, flags == .option, let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
            // Word moves and word delete, as in Terminal: these keys type no character anyway.
            switch key {
            case NSLeftArrowFunctionKey: send(txt: "\u{1b}b"); return false
            case NSRightArrowFunctionKey: send(txt: "\u{1b}f"); return false
            case 127: send(txt: "\u{1b}\u{7f}"); return false
            default: break
            }
        }
        return true
    }

    override func cursorStyleChanged(source: Terminal, newStyle: CursorStyle) {
        let steady: CursorStyle
        switch newStyle {
        case .blinkBlock, .steadyBlock: steady = .steadyBlock
        case .blinkUnderline, .steadyUnderline: steady = .steadyUnderline
        case .blinkBar, .steadyBar: steady = .steadyBar
        }
        super.cursorStyleChanged(source: source, newStyle: steady)
    }
}
