// Draws the installer window's background (Resources/dmg/background.tiff, normal and Retina).
// Run from the project folder: swift scripts/make_dmg_background.swift
//
// Finder draws the icon names itself, in black (in Dark mode too), so the blue behind them is light.
import AppKit

let size = NSSize(width: 640, height: 420)

func draw() {
    func c(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    NSGradient(colorsAndLocations: (c(0x323C96), 0), (c(0x8FA6F2), 0.30), (c(0x8FA6F2), 0.60), (c(0x3D4BB8), 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: 90)

    func text(_ s: String, _ font: NSFont, _ alpha: CGFloat, top: CGFloat) {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineSpacing = 2
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: alpha), .paragraphStyle: p])
        let h = a.boundingRect(with: NSSize(width: 560, height: 200), options: .usesLineFragmentOrigin).height
        a.draw(with: NSRect(x: 40, y: size.height - top - h, width: 560, height: h), options: .usesLineFragmentOrigin)
    }
    text("Drag Wally onto Applications", .systemFont(ofSize: 24, weight: .bold), 1, top: 36)
    text("First time opening Wally? macOS will block it once.\nGo to System Settings › Privacy & Security and click Open Anyway.",
         .systemFont(ofSize: 12.5, weight: .medium), 0.92, top: 346)

    // Arrow between the two icons (centered at 170 and 470, 190 from the top).
    let y = size.height - 190, path = NSBezierPath()
    path.move(to: NSPoint(x: 280, y: y)); path.line(to: NSPoint(x: 358, y: y))
    path.move(to: NSPoint(x: 338, y: y + 20)); path.line(to: NSPoint(x: 359, y: y)); path.line(to: NSPoint(x: 338, y: y - 20))
    path.lineWidth = 7; path.lineCapStyle = .round; path.lineJoinStyle = .round
    NSColor(white: 1, alpha: 0.9).setStroke(); path.stroke()
}

func bitmap(_ scale: Int) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    r.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return r
}

let data = NSBitmapImageRep.representationOfImageReps(in: [bitmap(1), bitmap(2)], using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!
try! data.write(to: URL(fileURLWithPath: "Resources/dmg/background.tiff"))
