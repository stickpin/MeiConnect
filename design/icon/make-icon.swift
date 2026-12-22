// Renders the MeiConnect app icons into the asset catalog.
// Usage, from the repo root: swift design/icon/make-icon.swift [Assets.xcassets]
//
// Mei icon language: tile-dark.png and tile-light.png are the tiles MeiSound's dark and light
// icons use (same shape, edge and gradient, without "MEI"). This draws MeiConnect's symbol, a
// prompt in a tunnel, onto each in the blue-to-red gradient, large like MeiSound's speaker.
// The dark icon is the app icon (AppIcon); the light one is AppIconLight, which the app shows
// in the Dock when Settings > General > App icon asks for it.
import AppKit

let args = CommandLine.arguments
let assets = URL(fileURLWithPath: args.count > 1 ? args[1] : "App/Resources/Assets.xcassets")
let here = URL(fileURLWithPath: args[0]).deletingLastPathComponent()
func tile(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOf: here.appendingPathComponent(name)) else { fatalError("\(name) not found next to make-icon.swift") }
    return image
}
let darkTile = tile("tile-dark.png"), lightTile = tile("tile-light.png")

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

/// The symbol laid out in the 1024 px tile (y up), in the box x 258…765, y 325…744; `grow` then
/// scales it up around the tile's centre.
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

let grow: CGFloat = 1.2
let place = CGAffineTransform(translationX: 512, y: 512).scaledBy(x: grow, y: grow).translatedBy(x: -511.5, y: -534.5)

func render(_ px: Int, light: Bool) -> Data {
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
    (light ? lightTile : darkTile).draw(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    var t = place
    NSBezierPath(cgPath: symbol(small: px <= 32).copy(using: &t)!).addClip()
    NSGradient(colorsAndLocations: (srgb(0x5794F7), 0), (srgb(0xAF75B0), 0.5), (srgb(0xF9585F), 1))!
        .draw(from: NSPoint(x: 284, y: 0).applying(place), to: NSPoint(x: 740, y: 0).applying(place),
              options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func writeContents(_ images: [[String: String]], to folder: URL) throws {
    let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("Contents.json"))
}

// The app icon: the dark version, at every size.
let appIcon = assets.appendingPathComponent("AppIcon.appiconset")
try FileManager.default.createDirectory(at: appIcon, withIntermediateDirectories: true)
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(size * scale, light: false).write(to: appIcon.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
try writeContents(images, to: appIcon)

// The light version, for the Dock.
let lightIcon = assets.appendingPathComponent("AppIconLight.imageset")
try FileManager.default.createDirectory(at: lightIcon, withIntermediateDirectories: true)
try render(512, light: true).write(to: lightIcon.appendingPathComponent("light_512.png"))
try render(1024, light: true).write(to: lightIcon.appendingPathComponent("light_1024.png"))
try writeContents([["idiom": "universal", "scale": "1x", "filename": "light_512.png"],
                   ["idiom": "universal", "scale": "2x", "filename": "light_1024.png"]], to: lightIcon)
print("Wrote \(appIcon.path) and \(lightIcon.path)")
