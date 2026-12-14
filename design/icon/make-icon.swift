// Renders the MeiConnect app icon into the asset catalog.
// Usage, from the repo root: swift design/icon/make-icon.swift [output.appiconset]
//
// Mei icon language: icon-base.png is the tile MeiRadio and MeiSound share (background and
// "MEI" text). This draws MeiConnect's symbol, a prompt in a tunnel, onto it in the same
// box, stroke width and blue-to-red gradient.
import AppKit

let args = CommandLine.arguments
let out = URL(fileURLWithPath: args.count > 1 ? args[1] : "App/Resources/Assets.xcassets/AppIcon.appiconset")
let here = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
guard let base = NSImage(contentsOf: here.appendingPathComponent("icon-base.png")) else {
    fatalError("icon-base.png not found next to make-icon.swift")
}

func srgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func stroked(_ path: CGPath, _ width: CGFloat) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func line(_ points: [CGPoint], _ width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return stroked(path, width)
}

/// The symbol in the 1024 px tile (y up), inside the box x 258…765, y 325…744.
/// Up to 32 px, the prompt is larger and heavier so it stays readable.
func symbol(small: Bool) -> CGPath {
    let arch = CGMutablePath()
    arch.move(to: CGPoint(x: 285, y: 351))
    arch.addLine(to: CGPoint(x: 285, y: 491))
    arch.addArc(center: CGPoint(x: 512, y: 491), radius: 227, startAngle: .pi, endAngle: 0, clockwise: true)
    arch.addLine(to: CGPoint(x: 739, y: 351))
    let tunnel = stroked(arch, 52)
    if small {
        return tunnel
            .union(line([CGPoint(x: 408, y: 580), CGPoint(x: 516, y: 474), CGPoint(x: 408, y: 368)], 64))
            .union(line([CGPoint(x: 566, y: 368), CGPoint(x: 630, y: 368)], 64))
    }
    return tunnel
        .union(line([CGPoint(x: 405, y: 540), CGPoint(x: 492, y: 456), CGPoint(x: 405, y: 372)], 46))
        .union(line([CGPoint(x: 540, y: 372), CGPoint(x: 622, y: 372)], 46))
}

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .retagging(with: .sRGB)!
    rep.size = NSSize(width: px, height: px)
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    base.draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    NSBezierPath(cgPath: symbol(small: px <= 32)).addClip()
    NSGradient(colorsAndLocations: (srgb(0x5794F7), 0), (srgb(0xAF75B0), 0.5), (srgb(0xF9585F), 1))!
        .draw(from: NSPoint(x: 284, y: 0), to: NSPoint(x: 740, y: 0),
              options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(size * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
print("Wrote \(out.path)")
