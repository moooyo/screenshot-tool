import Foundation
import CoreGraphics
import CoreImage
import AppKit
import UniformTypeIdentifiers

public enum ImageUtils {
    /// Renders `cgImage` top-left aligned into a square `dstSize x dstSize` RGB buffer (4 bytes/pixel RGBA, alpha ignored).
    public static func letterboxTopLeftRGBA(
        cgImage: CGImage,
        dstSize: Int,
        fillGray: UInt8 = 0
    ) -> (rgba: [UInt8], newW: Int, newH: Int, scaleX: Float, scaleY: Float)? {
        let origW = cgImage.width
        let origH = cgImage.height
        guard origW > 0, origH > 0 else { return nil }

        let scale = min(Double(dstSize) / Double(origW), Double(dstSize) / Double(origH))
        let newW = max(1, Int((Double(origW) * scale).rounded()))
        let newH = max(1, Int((Double(origH) * scale).rounded()))

        var rgba = [UInt8](repeating: fillGray, count: dstSize * dstSize * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: dstSize,
            height: dstSize,
            bitsPerComponent: 8,
            bytesPerRow: dstSize * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        // CGContext origin is bottom-left; place image at top-left (y = dstSize - newH).
        ctx.draw(cgImage, in: CGRect(x: 0, y: dstSize - newH, width: newW, height: newH))

        return (rgba, newW, newH, Float(origW) / Float(newW), Float(origH) / Float(newH))
    }

    /// Renders `cgImage` into an exact `width x height` RGBA buffer (top-to-bottom row order).
    public static func renderRGBA(cgImage: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return rgba
    }

    /// Renders `cgImage` into an exact `width x height` 8-bit grayscale buffer (top-to-bottom row order).
    public static func renderGray(cgImage: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        var gray = [UInt8](repeating: 0, count: width * height)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return gray
    }

    /// Creates a grayscale `CGImage` from an 8-bit buffer.
    public static func makeGrayCGImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard bytes.count >= width * height, width > 0, height > 0 else { return nil }
        let data = Data(bytes.prefix(width * height))
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Crops `cgImage` using top-left pixel coordinates clamped to image bounds.
    public static func cropTopLeft(_ cgImage: CGImage, rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let clamped = rect.integral.intersection(bounds)
        guard clamped.width >= 1, clamped.height >= 1 else { return nil }
        return cgImage.cropping(to: clamped)
    }

    /// Rotates a `CGImage` clockwise by multiples of 90 degrees (`0`, `90`, `180`, `270`).
    public static func rotateClockwise(_ cgImage: CGImage, degrees: Int) -> CGImage {
        let norm = ((degrees % 360) + 360) % 360
        guard norm != 0 else { return cgImage }
        let ci = CIImage(cgImage: cgImage)
        let oriented: CIImage
        switch norm {
        case 90:  oriented = ci.oriented(.right)
        case 180: oriented = ci.oriented(.down)
        case 270: oriented = ci.oriented(.left)
        default:  oriented = ci
        }
        let ctx = CIContext()
        return ctx.createCGImage(oriented, from: oriented.extent) ?? cgImage
    }

    /// Encodes a `CGImage` to PNG data.
    public static func pngData(from cgImage: CGImage) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    /// Encodes a `CGImage` to JPEG data.
    public static func jpegData(from cgImage: CGImage, quality: Double = 0.92) -> Data? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    /// Copies a `CGImage` onto the general macOS pasteboard as PNG + TIFF.
    @MainActor
    public static func copyToPasteboard(_ cgImage: CGImage) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        pb.writeObjects([nsImage])
        if let png = pngData(from: cgImage) {
            pb.setData(png, forType: .png)
        }
    }

    /// Copies plain text onto the general macOS pasteboard.
    @MainActor
    public static func copyTextToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Saves a `CGImage` to disk (format inferred from path extension, defaults to PNG).
    public static func save(_ cgImage: CGImage, to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        let data: Data?
        if ext == "jpg" || ext == "jpeg" {
            data = jpegData(from: cgImage)
        } else {
            data = pngData(from: cgImage)
        }
        guard let out = data else {
            throw NSError(domain: "WeSnap.ImageUtils", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode image"])
        }
        try out.write(to: url, options: .atomic)
    }
}
