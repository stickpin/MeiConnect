import MeiConnectCore
import SwiftUI

/// The small icon of an item. Outlined normally; `filled` (solid tile, glyph in
/// `glyphColor`) while the item is connected. The rest uses the current foreground style.
struct ItemGlyph: View {
    let type: ItemType
    var filled = false
    var glyphColor = Color.white

    var body: some View {
        if type == .folder {
            Image(systemName: "folder")
                .font(.system(size: 13))
                .frame(width: 18, height: 14)
        } else {
            tile.frame(width: 18, height: 14)
        }
    }

    @ViewBuilder
    private var tile: some View {
        if filled {
            ZStack {
                shape.fill()
                symbol.foregroundStyle(glyphColor)
            }
        } else {
            ZStack {
                shape.strokeBorder(lineWidth: 1.2)
                symbol
            }
        }
    }

    private var shape: AnyInsettableShape {
        type == .rdp ? AnyInsettableShape(Circle()) : AnyInsettableShape(RoundedRectangle(cornerRadius: 2.5))
    }

    @ViewBuilder
    private var symbol: some View {
        switch type {
        case .ssh:
            HStack(spacing: 1) {
                Text(verbatim: "$").font(.system(size: 8, weight: .bold, design: .monospaced))
                Rectangle().frame(width: 2.5, height: 6)
            }
            .offset(x: -2.5, y: -0.5)
        case .rdp:
            HStack(spacing: 0) {
                Image(systemName: "chevron.right").offset(y: 1)
                Image(systemName: "chevron.left").offset(y: -1)
            }
            .font(.system(size: 5.5, weight: .heavy))
        case .sftp:
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 7.5, weight: .bold))
        case .tunnel:
            Image(systemName: "arrow.left.and.right").font(.system(size: 8, weight: .bold))
        case .folder:
            EmptyView()
        }
    }
}

struct AnyInsettableShape: InsettableShape {
    private let makePath: @Sendable (CGRect) -> Path
    private var inset: CGFloat = 0

    init<S: InsettableShape>(_ shape: S) {
        makePath = { shape.path(in: $0) }
    }

    func path(in rect: CGRect) -> Path { makePath(rect.insetBy(dx: inset, dy: inset)) }

    func inset(by amount: CGFloat) -> AnyInsettableShape {
        var copy = self
        copy.inset += amount
        return copy
    }
}

/// Outline of the floating navigation panel: a rounded rectangle with a small pointer
/// towards the screen edge it came from.
struct PanelShape: InsettableShape {
    static let pointerWidth: CGFloat = 8
    private var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let body = CGRect(x: rect.minX + Self.pointerWidth, y: rect.minY,
                          width: rect.width - Self.pointerWidth, height: rect.height).insetBy(dx: inset, dy: inset)
        var pointer = Path()
        pointer.move(to: CGPoint(x: body.minX + 0.5, y: body.midY - 11))
        pointer.addQuadCurve(to: CGPoint(x: body.minX - Self.pointerWidth + inset, y: body.midY),
                             control: CGPoint(x: body.minX, y: body.midY - 5))
        pointer.addQuadCurve(to: CGPoint(x: body.minX + 0.5, y: body.midY + 11),
                             control: CGPoint(x: body.minX, y: body.midY + 5))
        pointer.closeSubpath()
        return Path(roundedRect: body, cornerRadius: 14, style: .continuous).union(pointer)
    }

    func inset(by amount: CGFloat) -> PanelShape {
        var copy = self
        copy.inset += amount
        return copy
    }
}
