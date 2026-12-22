// Draws MeiConnect's app icon, in the same way as MeiSound's and MeiMemo's.
// Usage, from the repo root: swift design/icon/make-icon.swift
//
// Writes:
// - App/Resources/AppIcon.icon: an Icon Composer document with a light and a dark background and
//   the symbol on top. While MeiConnect is closed, macOS picks the background to match Light or
//   Dark Mode (Dock, Finder, Launchpad); the build compiles it with actool, which also makes
//   AppIcon.icns for older macOS.
// - AppIconLight and AppIconDark in App/Resources/Assets.xcassets: the finished icons, for the
//   "App icon" setting, which shows one of them in the Dock, the app switcher and About while
//   MeiConnect runs.
// - DockTile/Resources/AppIconLight.png and AppIconDark.png: the same, for the Dock tile plug-in
//   that shows the chosen icon in the Dock while MeiConnect is closed.
// - design/icon/icon-light.png and icon-dark.png: 256 px copies for the README.
//
// Mei icon language, as in MeiSound: no text, the symbol (a prompt in a tunnel) large and
// centred, blue → purple → red gradient (#5794F7, #AF75B0, #F9585F) across it, MeiSound's tiles.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let doc = root.appendingPathComponent("App/Resources/AppIcon.icon")
let layers = doc.appendingPathComponent("Assets")
let catalog = root.appendingPathComponent("App/Resources/Assets.xcassets")
try FileManager.default.createDirectory(at: layers, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: root.appendingPathComponent("DockTile/Resources"), withIntermediateDirectories: true)

func srgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Draws into a px × px sRGB bitmap whose drawing space is 1024 × 1024, y up.
func png(_ px: Int, to url: URL, _ draw: () -> Void) throws {
    let cg = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    cg.interpolationQuality = .high
    cg.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try NSBitmapImageRep(cgImage: cg.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
}

func stroked(_ path: CGPath, _ width: CGFloat) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

func line(_ points: [CGPoint], _ width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return stroked(path, width)
}

/// The tunnel and prompt as one filled shape, laid out for a 1024 px icon whose tile is
/// x/y 100…924 (y up).
func symbol() -> CGPath {
    let arch = CGMutablePath()
    arch.move(to: CGPoint(x: 285, y: 351))
    arch.addLine(to: CGPoint(x: 285, y: 491))
    arch.addArc(center: CGPoint(x: 512, y: 491), radius: 227, startAngle: .pi, endAngle: 0, clockwise: true)
    arch.addLine(to: CGPoint(x: 739, y: 351))
    let shape = stroked(arch, 52)
        .union(line([CGPoint(x: 405, y: 540), CGPoint(x: 492, y: 456), CGPoint(x: 405, y: 372)], 46))
        .union(line([CGPoint(x: 540, y: 372), CGPoint(x: 622, y: 372)], 46))
    // 1.2 times as large, centred in the tile: about the footprint of MeiSound's speaker.
    var grow = CGAffineTransform(translationX: 512, y: 512).scaledBy(x: 1.2, y: 1.2).translatedBy(x: -511.5, y: -534.5)
    return shape.copy(using: &grow)!
}

/// Draws the symbol for a tile at `tile` (the icon's tile is 100…924; an Icon Composer layer
/// stands for the whole tile, 0…1024).
func drawSymbol(in tile: CGRect) {
    let s = tile.width / 824
    var fit = CGAffineTransform(translationX: tile.minX, y: tile.minY).scaledBy(x: s, y: s).translatedBy(x: -100, y: -100)
    let path = NSBezierPath(cgPath: symbol().copy(using: &fit)!)
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(colors: [srgb(0x5794F7), srgb(0xAF75B0), srgb(0xF9585F)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
        .draw(from: NSPoint(x: path.bounds.minX, y: 0), to: NSPoint(x: path.bounds.maxX, y: 0),
              options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    NSGraphicsContext.restoreGraphicsState()
}

let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)
func gradient(_ top: UInt32, _ bottom: UInt32) -> NSGradient {
    NSGradient(colors: [srgb(top), srgb(bottom)], atLocations: [0, 1], colorSpace: .sRGB)!
}

// Icon Composer layers (MeiSound's backgrounds, top → bottom), as in MeiMemo.
try png(1024, to: layers.appendingPathComponent("bg-light.png")) { gradient(0xFBFBFC, 0xE4E4E9).draw(in: full, angle: -90) }
try png(1024, to: layers.appendingPathComponent("bg-dark.png")) { gradient(0x383942, 0x1B1B21).draw(in: full, angle: -90) }
try png(1024, to: layers.appendingPathComponent("symbol.png")) { drawSymbol(in: full) }
let json = """
{
  "groups" : [
    {
      "layers" : [
        { "glass" : false, "image-name" : "symbol.png", "name" : "symbol" },
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "bg-light.png" },
            { "appearance" : "dark", "value" : "bg-dark.png" }
          ],
          "name" : "background"
        }
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
      "translucency" : { "enabled" : false, "value" : 0 }
    }
  ],
  "supported-platforms" : { "squares" : [ "macOS" ] }
}

"""
try json.write(to: doc.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)

// Finished icons as macOS shows them: the tile at 824 px in the 1024 canvas. The tile colours
// are the ones macOS renders from the layers above (it darkens the dark one a little).
func finished(_ px: Int, light: Bool, to url: URL) throws {
    try png(px, to: url) {
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        (light ? gradient(0xFBFBFC, 0xE4E4E9) : gradient(0x2B2B33, 0x141418)).draw(in: tile, angle: -90)
        drawSymbol(in: tile)
        NSGraphicsContext.restoreGraphicsState()
        (light ? NSColor(white: 0, alpha: 0.10) : NSColor(white: 1, alpha: 0.14)).setStroke()
        shape.lineWidth = 2
        shape.stroke()
    }
}

for light in [true, false] {
    let name = light ? "Light" : "Dark"
    let set = catalog.appendingPathComponent("AppIcon\(name).imageset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    let small = "\(name.lowercased())_512.png", large = "\(name.lowercased())_1024.png"
    try finished(512, light: light, to: set.appendingPathComponent(small))
    try finished(1024, light: light, to: set.appendingPathComponent(large))
    let contents: [String: Any] = ["images": [["idiom": "universal", "scale": "1x", "filename": small],
                                              ["idiom": "universal", "scale": "2x", "filename": large]],
                                   "info": ["author": "xcode", "version": 1]]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        .write(to: set.appendingPathComponent("Contents.json"))
    try finished(256, light: light, to: root.appendingPathComponent("design/icon/icon-\(name.lowercased()).png"))
    try finished(512, light: light, to: root.appendingPathComponent("DockTile/Resources/AppIcon\(name).png"))
}
print("Wrote \(doc.path), the finished icons and the README pictures")
