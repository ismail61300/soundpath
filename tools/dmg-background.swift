// Renders the DMG window background: tools/dmg/background.png (680x420), background@2x.png (1360x840)
// and the multi-resolution background.tiff (tiffutil -cathidpicheck) that Finder shows sharp on Retina.
//   swift tools/dmg-background.swift
// LAYOUT below is the single source of truth: tools/release.sh reads it back (`--layout`) for the Finder
// window bounds and icon positions, so the drawn glow/arrow and the real icons always line up.
import AppKit

// Window content size and icon centres, in points from the content's top-left.
let W: CGFloat = 680, H: CGFloat = 420, iconSize: CGFloat = 128
let appX: CGFloat = 170, appsX: CGFloat = 510, iconY: CGFloat = 250

if CommandLine.arguments.contains("--layout") {   // `W H iconSize appX appsX iconY`, for release.sh
    print(Int(W), Int(H), iconSize, Int(appX), Int(appsX), Int(iconY)); exit(0)
}
let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("dmg")
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let cream = color(0xF3EEE6), ink = color(0x16181C), grey = color(0xA8A8AE), blue = color(0x4C8DFF), orange = color(0xFF6B3D)  // blue glow = app icon, orange path

// Finder draws the 13 pt icon labels in black; these cream pills sit under them (centre y = iconY + iconSize/2 + 12, measured in a mounted DMG at icon size 128).
let pillW: CGFloat = 120, pillH: CGFloat = 22, pillCY = iconY + iconSize / 2 + 12

func drawArt() {
    let cg = NSGraphicsContext.current!.cgContext
    let cs = CGColorSpaceCreateDeviceRGB()
    // Onboarding backdrop: charcoal vertical gradient (flipped context: y 0 = top) + faint dot grid.
    let bg = CGGradient(colorsSpace: cs, colors: [color(0x2B2E36).cgColor, color(0x1B1C20).cgColor] as CFArray, locations: [0, 1])!
    cg.drawLinearGradient(bg, start: .zero, end: CGPoint(x: 0, y: H), options: [])
    color(0xFFFFFF, 0.07).setFill()
    for gx in stride(from: CGFloat(20), to: W, by: 40) { for gy in stride(from: CGFloat(20), to: H, by: 40) {
        NSBezierPath(ovalIn: NSRect(x: gx - 1.3, y: gy - 1.3, width: 2.6, height: 2.6)).fill() } }

    // Soft blue glow behind the app icon.
    let glow = CGGradient(colorsSpace: cs, colors: [blue.withAlphaComponent(0.26).cgColor, blue.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
    cg.drawRadialGradient(glow, startCenter: CGPoint(x: appX, y: iconY), startRadius: 0,
                          endCenter: CGPoint(x: appX, y: iconY), endRadius: iconSize * 1.35, options: [])

    func centered(_ s: String, font: NSFont, color: NSColor, y: CGFloat) {
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        a.draw(at: NSPoint(x: (W - a.size().width) / 2, y: y))
    }
    centered("Install SoundPath", font: .systemFont(ofSize: 32, weight: .bold), color: cream, y: 46)
    centered("Drag to Applications", font: .systemFont(ofSize: 15), color: grey, y: 94)

    // The sound path: S-curve ending in a ring node, dark outline under, orange glow around.
    let start = CGPoint(x: appX + iconSize / 2 + 18, y: iconY + 22), end = CGPoint(x: appsX - iconSize / 2 - 20, y: iconY - 22)
    let wire = NSBezierPath()
    wire.move(to: start)
    wire.curve(to: end, controlPoint1: CGPoint(x: start.x + 90, y: start.y), controlPoint2: CGPoint(x: end.x - 90, y: end.y))
    func stroke(_ c: NSColor, _ w: CGFloat) { c.setStroke(); wire.lineWidth = w; wire.lineCapStyle = .round; wire.stroke() }
    cg.saveGState()
    cg.setShadow(offset: .zero, blur: 18, color: orange.withAlphaComponent(0.7).cgColor)
    stroke(ink, 15)
    cg.restoreGState()
    stroke(ink, 15); stroke(orange, 7)
    cg.saveGState()
    cg.setShadow(offset: .zero, blur: 12, color: orange.withAlphaComponent(0.6).cgColor)
    ink.setFill(); NSBezierPath(ovalIn: NSRect(x: end.x - 15, y: end.y - 15, width: 30, height: 30)).fill()
    cg.restoreGState()
    orange.setFill(); NSBezierPath(ovalIn: NSRect(x: end.x - 11, y: end.y - 11, width: 22, height: 22)).fill()
    ink.setFill(); NSBezierPath(ovalIn: NSRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10)).fill()

    // Label pills.
    for x in [appX, appsX] {
        cream.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - pillW / 2, y: pillCY - pillH / 2, width: pillW, height: pillH),
                     xRadius: pillH / 2, yRadius: pillH / 2).fill()
    }
}

func draw(scale: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W) * scale, pixelsHigh: Int(H) * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)   // points; pixels = size * scale => 72*scale dpi
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // Flipped image: top-left origin, like Finder's icon positions.
    NSImage(size: NSSize(width: W, height: H), flipped: true) { _ in drawArt(); return true }
        .draw(in: NSRect(x: 0, y: 0, width: W, height: H))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try draw(scale: 1).write(to: dir.appendingPathComponent("background.png"))
try draw(scale: 2).write(to: dir.appendingPathComponent("background@2x.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
p.arguments = ["-cathidpicheck", dir.appendingPathComponent("background.png").path,
               dir.appendingPathComponent("background@2x.png").path, "-out", dir.appendingPathComponent("background.tiff").path]
try p.run(); p.waitUntilExit()
exit(p.terminationStatus)
