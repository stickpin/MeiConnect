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
        // Whole-point character width, like RoyalTSX and iTerm2 (Monaco 11: 6.67 becomes 7).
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
