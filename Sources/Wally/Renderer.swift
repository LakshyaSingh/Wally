import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum Renderer {
    static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    /// sRGB for ordinary pictures, Display P3 for ones with richer colors, so those aren't flattened.
    static func colorSpace(wide: Bool) -> CGColorSpace {
        CGColorSpace(name: wide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }

    /// Loads an image honoring EXIF orientation, downsampled so its longest side is at most `maxPixel`.
    static func loadImage(_ url: URL, maxPixel: CGFloat, frame: Int = 0) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(maxPixel)),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, frame, opts as CFDictionary)
    }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// A small, heavily blurred copy used to continue the edges in Extend mode.
    static func blurred(_ img: CGImage, wide: Bool = false) -> CGImage? {
        let maxSide: CGFloat = 320
        let s = min(1, maxSide / CGFloat(max(img.width, img.height)))
        let w = max(1, Int(CGFloat(img.width) * s)), h = max(1, Int(CGFloat(img.height) * s))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace(wide: wide), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        let ci = CIImage(cgImage: small)
        let out = ci.clampedToExtent()
            .applyingGaussianBlur(sigma: 14)
            .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.06, kCIInputSaturationKey: 1.1])
            .cropped(to: ci.extent)
        return wide ? ciContext.createCGImage(out, from: ci.extent, format: .RGBA8, colorSpace: colorSpace(wide: true))
                    : ciContext.createCGImage(out, from: ci.extent)
    }

    static func resolve(_ setting: FitSetting, defaultMode: FitMode, imageSize: CGSize, canvas: CGSize) -> ResolvedFit {
        var mode = setting.mode == .auto ? defaultMode : setting.mode
        if mode == .auto {
            let r = (imageSize.width / max(imageSize.height, 1)) / (canvas.width / max(canvas.height, 1))
            mode = (0.75...1.34).contains(r) ? .fill : .extend
        }
        return mode == .fill ? .fill(CGPoint(x: setting.focalX, y: setting.focalY)) : .extend
    }

    /// Renders `region` (in canvas points, bottom-left origin) of an image laid out on `canvas`.
    static func render(_ img: CGImage, blur: CGImage?, canvas: CGSize, region: CGRect,
                       outPixels: CGSize, fit: ResolvedFit, wide: Bool = false) -> CGImage? {
        let pw = max(1, Int(outPixels.width.rounded())), ph = max(1, Int(outPixels.height.rounded()))
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace(wide: wide), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.scaleBy(x: CGFloat(pw) / region.width, y: CGFloat(ph) / region.height)
        ctx.translateBy(x: -region.minX, y: -region.minY)

        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        switch fit {
        case .fill(let f):
            let s = max(canvas.width / iw, canvas.height / ih)
            let dw = iw * s, dh = ih * s
            let x = (canvas.width - dw) * f.x
            let y = (canvas.height - dh) * (1 - f.y)
            ctx.draw(img, in: CGRect(x: x, y: y, width: dw, height: dh))
        case .extend:
            if let b = blur {
                let bw = CGFloat(b.width), bh = CGFloat(b.height)
                let s = max(canvas.width / bw, canvas.height / bh) * 1.1
                let dw = bw * s, dh = bh * s
                ctx.draw(b, in: CGRect(x: (canvas.width - dw) / 2, y: (canvas.height - dh) / 2, width: dw, height: dh))
            }
            let s = min(canvas.width / iw, canvas.height / ih)
            let dw = iw * s, dh = ih * s
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 60, color: CGColor(gray: 0, alpha: 0.35))
            ctx.draw(img, in: CGRect(x: (canvas.width - dw) / 2, y: (canvas.height - dh) / 2, width: dw, height: dh))
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    @discardableResult
    static func writeJPEG(_ img: CGImage, to url: URL, quality: Double = 0.92) -> Bool {
        // Write to a temporary name, then rename: renders are reused by name, so a half-written
        // file must never appear under the final one.
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { try? FileManager.default.removeItem(at: tmp); return false }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }
}
