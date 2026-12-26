// Draws the installer window's background (Resources/dmg/background.tiff, normal and Retina).
// Run from the project folder: swift scripts/make_dmg_background.swift
//
// Finder draws the icon names itself, in black (in Dark mode too), so the background has to be light.
// Everything here is neutral: the two icons are the only color in the window.
import AppKit

let size = NSSize(width: 640, height: 420)

func draw() {
    func c(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    NSGradient(starting: c(0xF1F1F4), ending: c(0xFDFDFE))!.draw(in: NSRect(origin: .zero, size: size), angle: 90)

    func text(_ s: String, _ font: NSFont, _ color: NSColor, kern: CGFloat = 0, top: CGFloat) {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineSpacing = 3
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p, .kern: kern])
        let h = a.boundingRect(with: NSSize(width: 560, height: 200), options: .usesLineFragmentOrigin).height
        a.draw(with: NSRect(x: 40, y: size.height - top - h, width: 560, height: h), options: .usesLineFragmentOrigin)
    }
    text("Drag Wally to Applications", .systemFont(ofSize: 22, weight: .semibold), c(0x1D1D1F), kern: -0.3, top: 44)
    text("macOS will block Wally the first time you open it.\nTo allow it, go to System Settings › Privacy & Security and click Open Anyway.",
         .systemFont(ofSize: 12), c(0x6E6E73), top: 344)

    // Arrow between the two icons (centered at 170 and 470, 190 from the top).
    let y = size.height - 190, path = NSBezierPath()
    path.move(to: NSPoint(x: 294, y: y)); path.line(to: NSPoint(x: 346, y: y))
    path.move(to: NSPoint(x: 334, y: y + 12)); path.line(to: NSPoint(x: 346, y: y)); path.line(to: NSPoint(x: 334, y: y - 12))
    path.lineWidth = 2.5; path.lineCapStyle = .round; path.lineJoinStyle = .round
    c(0xAEAEB2).setStroke(); path.stroke()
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
