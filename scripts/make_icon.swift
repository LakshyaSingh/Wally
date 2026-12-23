// Renders Wally's app icon and builds Resources/AppIcon.icns.
// Usage: swift scripts/make_icon.swift   (run from the project root)
//
// Style: Apple's current (Liquid Glass era) icon language: one bold, centred idea built from a few
// layered translucent "glass" pieces, with a bright top rim, soft sheen, frosted blur of whatever sits
// behind each piece, and gentle shadows between layers, on a single rich background colour.
// Concept: two stacked wallpaper cards. A warm sunset card behind; a frosted glass card in front that
// carries a glass sun and hill, with the warm card glowing through the frost.
//
// Grid: Apple's macOS template, a 1024×1024 canvas with an 824×824 rounded-square body (100 px margin).

import AppKit
import CoreImage

let S: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let space = CGColorSpace(name: CGColorSpace.displayP3)!
let ci = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space])

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

func newContext() -> CGContext {
    CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 16, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue)
        ?? CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Rounded rectangle in Apple's icon proportions (corner radius ≈ 22.5% of the side for the body).
func continuousRect(_ r: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// A card: centred at `c`, rotated by `deg` degrees.
struct Card {
    let center: CGPoint, size: CGSize, radius: CGFloat, deg: CGFloat
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y).rotated(by: deg * .pi / 180)
    }
    var localRect: CGRect { CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height) }
    var path: CGPath {
        var t = transform
        return continuousRect(localRect, radius: radius).copy(using: &t)!
    }
}

/// Bright glass rim: a thin stroke lit from the top-left, fading toward the bottom-right.
func rim(_ ctx: CGContext, _ path: CGPath, width: CGFloat, strength: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
    ctx.clip()
    let b = path.boundingBox
    ctx.drawLinearGradient(gradient([(0, rgb(1, 1, 1, 0.95 * strength)), (0.45, rgb(1, 1, 1, 0.30 * strength)),
                                     (1, rgb(1, 1, 1, 0.08 * strength))]),
                           start: CGPoint(x: b.minX, y: b.maxY), end: CGPoint(x: b.maxX, y: b.minY), options: [])
    ctx.restoreGState()
}

func blurred(_ img: CGImage, radius: Double) -> CGImage {
    let input = CIImage(cgImage: img)
    let out = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
    return ci.createCGImage(out, from: input.extent, format: .RGBAh, colorSpace: space)!
}

func render() -> CGImage {
    let ctx = newContext()
    ctx.interpolationQuality = .high
    let shape = continuousRect(body, radius: 185)

    // 1. Body drop shadow (Apple template: black, 28 px blur, 12 px down).
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.42))
    ctx.addPath(shape); ctx.setFillColor(rgb(0.15, 0.13, 0.45)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    // 2. Background: deep indigo with light falling from the top-left.
    ctx.drawLinearGradient(gradient([(0, rgb(0.38, 0.42, 1.00)), (0.55, rgb(0.24, 0.22, 0.78)), (1, rgb(0.12, 0.09, 0.42))]),
                           start: CGPoint(x: 260, y: 924), end: CGPoint(x: 760, y: 100),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.drawRadialGradient(gradient([(0, rgb(0.75, 0.80, 1, 0.35)), (1, rgb(0.75, 0.80, 1, 0))]),
                           startCenter: CGPoint(x: 280, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 280, y: 860), endRadius: 560, options: [])

    // 3. Back card: warm sunset glass.
    let back = Card(center: CGPoint(x: 460, y: 600), size: CGSize(width: 520, height: 410), radius: 80, deg: 9)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 46, color: rgb(0.05, 0.02, 0.2, 0.45))
    ctx.addPath(back.path); ctx.setFillColor(rgb(1, 0.5, 0.45)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(back.path); ctx.clip()
    ctx.concatenate(back.transform)
    let br = back.localRect
    ctx.drawLinearGradient(gradient([(0, rgb(1.0, 0.78, 0.42)), (0.5, rgb(1.0, 0.52, 0.42)), (1, rgb(0.93, 0.30, 0.56))]),
                           start: CGPoint(x: br.minX, y: br.maxY), end: CGPoint(x: br.maxX * 0.6, y: br.minY), options: [])
    ctx.drawLinearGradient(gradient([(0, rgb(1, 1, 1, 0.38)), (1, rgb(1, 1, 1, 0))]),
                           start: CGPoint(x: 0, y: br.maxY), end: CGPoint(x: 0, y: br.midY + 20), options: [])
    ctx.restoreGState()
    rim(ctx, back.path, width: 7, strength: 0.8)

    // 4. Front card: frosted glass. Shadow first, then a blur of everything behind it.
    let front = Card(center: CGPoint(x: 560, y: 440), size: CGSize(width: 566, height: 446), radius: 86, deg: -5)
    ctx.restoreGState()                                  // leave the body clip to snapshot cleanly
    let behind = blurred(ctx.makeImage()!, radius: 26)
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 54, color: rgb(0.04, 0.02, 0.18, 0.55))
    ctx.addPath(front.path); ctx.setFillColor(rgb(0.4, 0.4, 0.8)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(front.path); ctx.clip()
    ctx.draw(behind, in: CGRect(x: 0, y: 0, width: S, height: S))        // frost
    ctx.setFillColor(rgb(1, 1, 1, 0.20)); ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))   // milky tint

    ctx.concatenate(front.transform)
    let fr = front.localRect
    // Glass sun.
    let sunC = CGPoint(x: fr.maxX - 162, y: fr.maxY - 138), sunR: CGFloat = 80
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: sunR * 2, height: sunR * 2)); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(1.0, 0.93, 0.55)), (1, rgb(1.0, 0.68, 0.28))]),
                           start: CGPoint(x: sunC.x - sunR, y: sunC.y + sunR), end: CGPoint(x: sunC.x + sunR, y: sunC.y - sunR), options: [])
    ctx.restoreGState()
    rim(ctx, CGPath(ellipseIn: CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: sunR * 2, height: sunR * 2), transform: nil),
        width: 5, strength: 0.9)

    // Glass hills: a far, paler one and a near one; overlaps with the sun mix softly.
    func hill(_ pts: [CGPoint]) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: fr.minX - 20, y: fr.minY - 20))
        p.addLine(to: pts[0])
        for i in stride(from: 1, to: pts.count - 1, by: 2) { p.addQuadCurve(to: pts[i + 1], control: pts[i]) }
        p.addLine(to: CGPoint(x: fr.maxX + 20, y: fr.minY - 20))
        p.closeSubpath()
        return p
    }
    let far = hill([CGPoint(x: fr.minX - 20, y: fr.minY + 150), CGPoint(x: fr.minX + 120, y: fr.minY + 250),
                    CGPoint(x: fr.midX - 10, y: fr.minY + 170), CGPoint(x: fr.maxX - 120, y: fr.minY + 90),
                    CGPoint(x: fr.maxX + 20, y: fr.minY + 175)])
    ctx.saveGState(); ctx.addPath(far); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0.72, 0.98, 0.95, 0.70)), (1, rgb(0.40, 0.80, 0.92, 0.55))]),
                           start: CGPoint(x: 0, y: fr.minY + 250), end: CGPoint(x: 0, y: fr.minY), options: [])
    ctx.restoreGState()

    let near = hill([CGPoint(x: fr.minX - 20, y: fr.minY + 80), CGPoint(x: fr.minX + 170, y: fr.minY + 40),
                     CGPoint(x: fr.midX + 30, y: fr.minY + 120), CGPoint(x: fr.maxX - 90, y: fr.minY + 205),
                     CGPoint(x: fr.maxX + 20, y: fr.minY + 130)])
    ctx.saveGState(); ctx.addPath(near); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0.30, 0.86, 0.80, 0.92)), (1, rgb(0.10, 0.55, 0.78, 0.92))]),
                           start: CGPoint(x: 0, y: fr.minY + 210), end: CGPoint(x: 0, y: fr.minY), options: [])
    ctx.restoreGState()
    rim(ctx, near, width: 4, strength: 0.55)

    // Specular sheen across the top of the glass.
    ctx.drawLinearGradient(gradient([(0, rgb(1, 1, 1, 0.42)), (0.55, rgb(1, 1, 1, 0.06)), (1, rgb(1, 1, 1, 0))]),
                           start: CGPoint(x: 0, y: fr.maxY), end: CGPoint(x: 0, y: fr.midY - 10), options: [])
    ctx.restoreGState()
    rim(ctx, front.path, width: 8, strength: 1.0)

    // 5. Body sheen and fine lit edge.
    ctx.drawLinearGradient(gradient([(0, rgb(1, 1, 1, 0.10)), (1, rgb(1, 1, 1, 0))]),
                           start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 600), options: [])
    ctx.restoreGState()
    rim(ctx, shape, width: 5, strength: 0.45)

    return ctx.makeImage()!
}

func to8bit(_ img: CGImage, _ px: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: url)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resources = root.appendingPathComponent("Resources")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try! FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

let master = render()
writePNG(to8bit(master, 1024), resources.appendingPathComponent("AppIcon-1024.png"))
for base in [16, 32, 128, 256, 512] {
    writePNG(to8bit(master, base), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(to8bit(master, base * 2), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
