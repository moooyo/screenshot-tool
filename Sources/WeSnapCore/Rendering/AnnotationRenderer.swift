import Foundation
import CoreGraphics
import CoreImage
import AppKit

/// Composites privacy redactions, manual mosaic/blur/solid masks, and vector annotations
/// onto a base `CGImage` using top-left pixel coordinates.
public enum AnnotationRenderer {
    public static func render(
        baseImage: CGImage,
        annotations: [AnnotationItem],
        privacyRegions: [PrivacyRegion] = [],
        privacyStyle: RedactionStyle = .mosaic,
        privacySolidColor: RGBAColor = .inkBlack,
        mosaicScale: CGFloat = 14.0,
        blurRadius: CGFloat = 14.0,
        scaleFactor: CGFloat = 1.0
    ) -> CGImage {
        let w = baseImage.width
        let h = baseImage.height
        guard w > 0, h > 0 else { return baseImage }

        // 1. Apply pixel-level redactions (privacy auto-masks + manual mosaic/blur/solid items).
        var workingImage = baseImage
        let enabledPrivacy = privacyRegions.filter(\.enabled)

        var mosaicRects: [CGRect] = []
        var mosaicPaths: [(points: [CGPoint], width: CGFloat)] = []
        var blurRects: [CGRect] = []
        var blurPaths: [(points: [CGPoint], width: CGFloat)] = []
        var solidRects: [(rect: CGRect, color: RGBAColor)] = []
        var solidPaths: [(points: [CGPoint], width: CGFloat, color: RGBAColor)] = []

        for reg in enabledPrivacy {
            switch privacyStyle {
            case .mosaic: mosaicRects.append(reg.rect)
            case .blur:   blurRects.append(reg.rect)
            case .solid:  solidRects.append((reg.rect, privacySolidColor))
            }
        }

        for item in annotations where item.tool.isRedactionTool {
            let isBrush = item.points.count >= 2
            let brushW = max(12, item.lineWidth * 4.5)
            switch item.tool {
            case .mosaic:
                if isBrush { mosaicPaths.append((item.points, brushW)) }
                else { mosaicRects.append(item.normalizedRect) }
            case .blur:
                if isBrush { blurPaths.append((item.points, brushW)) }
                else { blurRects.append(item.normalizedRect) }
            case .solidMask:
                // Solid mask always uses #1C1C1E regardless of ink color (02-capture.md).
                if isBrush { solidPaths.append((item.points, brushW, .inkBlack)) }
                else { solidRects.append((item.normalizedRect, .inkBlack)) }
            default:
                break
            }
        }

        let ciContext = CIContext()
        if !mosaicRects.isEmpty || !mosaicPaths.isEmpty {
            workingImage = applyFilteredMask(
                to: workingImage,
                filterName: "CIPixellate",
                paramKey: kCIInputScaleKey,
                paramValue: mosaicScale,
                rects: mosaicRects,
                paths: mosaicPaths,
                ciContext: ciContext
            ) ?? workingImage
        }
        if !blurRects.isEmpty || !blurPaths.isEmpty {
            workingImage = applyFilteredMask(
                to: workingImage,
                filterName: "CIGaussianBlur",
                paramKey: kCIInputRadiusKey,
                paramValue: blurRadius,
                rects: blurRects,
                paths: blurPaths,
                ciContext: ciContext
            ) ?? workingImage
        }

        // 2. Render solid masks + highlighters + remaining vector annotations in top-left CG pass.
        let cs = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return workingImage
        }

        ctx.draw(workingImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Flip to top-left origin so all annotation coordinates draw naturally.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Solid redaction rectangles & brush strokes
        let solidCorner = 4 * max(1, scaleFactor)
        for s in solidRects {
            ctx.setFillColor(s.color.cgColor)
            let cr = min(solidCorner, min(s.rect.width, s.rect.height) / 2)
            let path = CGPath(roundedRect: s.rect, cornerWidth: cr, cornerHeight: cr, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }
        for sp in solidPaths where sp.points.count >= 2 {
            ctx.setStrokeColor(sp.color.cgColor)
            ctx.setLineWidth(sp.width)
            ctx.beginPath()
            ctx.move(to: sp.points[0])
            for pt in sp.points.dropFirst() { ctx.addLine(to: pt) }
            ctx.strokePath()
        }

        // Drawing order (02-capture.md): redactions -> highlighters -> remaining vector annotations in order.
        for item in annotations where item.tool == .highlighter {
            drawVectorAnnotation(item, scaleFactor: scaleFactor, in: ctx)
        }
        for item in annotations where !item.tool.isRedactionTool && item.tool != .highlighter {
            drawVectorAnnotation(item, scaleFactor: scaleFactor, in: ctx)
        }

        return ctx.makeImage() ?? workingImage
    }

    /// Shared vector annotation renderer used by both live canvas draft drawing and final export.
    public static func drawVectorAnnotation(_ item: AnnotationItem, scaleFactor: CGFloat = 1.0, in ctx: CGContext) {
        let s = max(1, scaleFactor)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch item.tool {
        case .rectangle:
            let r = item.normalizedRect
            guard r.width >= 1, r.height >= 1 else { return }
            let cr = min(5 * s, min(r.width, r.height) / 2)
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()

        case .ellipse:
            let r = item.normalizedRect
            guard r.width >= 1, r.height >= 1 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: r)

        case .arrow:
            drawTaperedArrow(from: item.startPoint, to: item.endPoint, width: item.lineWidth, scale: s, color: item.color, in: ctx)

        case .pen:
            guard item.points.count >= 2 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.beginPath()
            ctx.move(to: item.points[0])
            for pt in item.points.dropFirst() { ctx.addLine(to: pt) }
            ctx.strokePath()

        case .highlighter:
            guard item.points.count >= 2 else { return }
            // Multiply blend at 78% opacity, round cap, single transparency layer so a stroke never darkens itself.
            ctx.setBlendMode(.multiply)
            ctx.setAlpha(0.78)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            var opaque = item.color
            opaque.a = 1.0
            ctx.setStrokeColor(opaque.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: item.points[0])
            for pt in item.points.dropFirst() { ctx.addLine(to: pt) }
            ctx.strokePath()
            ctx.endTransparencyLayer()

        case .counter:
            let tier = AnnotationSizeTier.closest(pixelWidth: item.lineWidth, tool: .counter, scaleFactor: s)
            let diameter = item.lineWidth
            let radius = diameter / 2
            let center = item.startPoint
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1 * s),
                blur: 3 * s,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28)
            )
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.restoreGState()

            // Outer 2pt white ring
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1.0))
            ctx.setLineWidth(2.0 * s)
            ctx.strokeEllipse(in: circle)

            let digitColor: RGBAColor = (item.color == .inkYellow || item.color == .inkWhite) ? .inkBlack : .inkWhite
            let fontSize = tier.counterFontPointSize * s
            drawPlainText(
                "\(item.counterNumber)",
                at: center,
                fontSize: fontSize,
                weight: .bold,
                color: digitColor,
                centered: true,
                in: ctx
            )

        case .text:
            guard !item.text.isEmpty else { return }
            drawShadowedText(
                item.text,
                at: item.startPoint,
                fontSize: item.lineWidth,
                textColor: item.color,
                scaleFactor: s,
                in: ctx
            )

        default:
            break
        }
    }

    /// Computes the pixel-space bounding box of an annotation item (in selection-local top-left pixels).
    public static func boundingBox(for item: AnnotationItem, scaleFactor: CGFloat = 1.0) -> CGRect {
        let s = max(1, scaleFactor)
        switch item.tool {
        case .rectangle, .ellipse:
            let half = item.lineWidth / 2
            return item.normalizedRect.insetBy(dx: -half, dy: -half)

        case .arrow:
            let pad = max(item.lineWidth, 5 * s + 1.35 * item.lineWidth + 1.6 * s)
            return item.normalizedRect.insetBy(dx: -pad, dy: -pad)

        case .pen, .highlighter:
            guard let first = item.points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in item.points.dropFirst() {
                if p.x < minX { minX = p.x }
                if p.x > maxX { maxX = p.x }
                if p.y < minY { minY = p.y }
                if p.y > maxY { maxY = p.y }
            }
            let half = item.lineWidth / 2
            return CGRect(x: minX - half, y: minY - half, width: (maxX - minX) + item.lineWidth, height: (maxY - minY) + item.lineWidth)

        case .mosaic, .blur, .solidMask:
            if item.points.count >= 2, let first = item.points.first {
                var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
                for p in item.points.dropFirst() {
                    if p.x < minX { minX = p.x }
                    if p.x > maxX { maxX = p.x }
                    if p.y < minY { minY = p.y }
                    if p.y > maxY { maxY = p.y }
                }
                let brushW = max(12, item.lineWidth * 4.5)
                let half = brushW / 2
                return CGRect(x: minX - half, y: minY - half, width: (maxX - minX) + brushW, height: (maxY - minY) + brushW)
            }
            return item.normalizedRect

        case .counter:
            let r = item.lineWidth / 2 + 2 * s
            return CGRect(x: item.startPoint.x - r, y: item.startPoint.y - r, width: r * 2, height: r * 2)

        case .text:
            let attrs = textAttributes(fontSize: item.lineWidth, color: item.color, scaleFactor: s)
            let bounds = (item.text as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            return CGRect(
                x: item.startPoint.x,
                y: item.startPoint.y,
                width: max(12 * s, ceil(bounds.width)),
                height: max(16 * s, ceil(bounds.height))
            )
            .insetBy(dx: -2 * s, dy: -2 * s)

        case .none:
            return .zero
        }
    }

    /// Applies the alpha channel of `alphaSource` onto `image`, producing a transparent-cornered image.
    /// Returns `image` unmodified if dimensions differ too much or context creation fails.
    public static func applyAlphaMask(from alphaSource: CGImage, to image: CGImage) -> CGImage {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, alphaSource.width > 0, alphaSource.height > 0 else { return image }

        // Extract alpha channel of alphaSource into an 8-bit grayscale mask image.
        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let alphaCtx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: grayCS,
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return image }

        alphaCtx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        alphaCtx.interpolationQuality = .high
        alphaCtx.draw(alphaSource, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let alphaMask = alphaCtx.makeImage() else { return image }

        let cs = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let outCtx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }

        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
        outCtx.clear(fullRect)
        outCtx.clip(to: fullRect, mask: alphaMask)
        outCtx.draw(image, in: fullRect)
        return outCtx.makeImage() ?? image
    }

    /// Draws a crisp tapered filled arrow matching `02-capture.md`:
    /// headLen = min(0.6L, 11s + 2.2w), headHalfW = 5s + 1.35w, tailHalfW = 0.3w,
    /// neckHalfW = 0.62w, wing setback = 2s behind neck, same-color 1.6s round stroke.
    private static func drawTaperedArrow(
        from start: CGPoint,
        to end: CGPoint,
        width w: CGFloat,
        scale s: CGFloat,
        color: RGBAColor,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 3 * s else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLen = min(0.6 * length, 11.0 * s + 2.2 * w)
        let headHalfW = 5.0 * s + 1.35 * w
        let tailHalfW = 0.3 * w
        let neckHalfW = 0.62 * w
        let wingSetback = 2.0 * s

        let neck = CGPoint(x: end.x - ux * headLen, y: end.y - uy * headLen)
        let wingBase = CGPoint(x: neck.x - ux * wingSetback, y: neck.y - uy * wingSetback)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + px * tailHalfW, y: start.y + py * tailHalfW))
        path.addLine(to: CGPoint(x: neck.x + px * neckHalfW, y: neck.y + py * neckHalfW))
        path.addLine(to: CGPoint(x: wingBase.x + px * headHalfW, y: wingBase.y + py * headHalfW))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: wingBase.x - px * headHalfW, y: wingBase.y - py * headHalfW))
        path.addLine(to: CGPoint(x: neck.x - px * neckHalfW, y: neck.y - py * neckHalfW))
        path.addLine(to: CGPoint(x: start.x - px * tailHalfW, y: start.y - py * tailHalfW))
        path.closeSubpath()

        ctx.setFillColor(color.cgColor)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.6 * s)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
    }

    private static func drawPlainText(
        _ text: String,
        at point: CGPoint,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        color: RGBAColor,
        centered: Bool,
        in ctx: CGContext
    ) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color.nsColor,
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)
        let origin = centered
            ? CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
            : point

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = nsCtx
        nsStr.draw(at: origin, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Shared typography attributes (Semibold + subtle adaptive drop shadow, no thick outline)
    /// used identically by both the live inline `NSTextView` and exported rendering for 0pt WYSIWYG parity.
    public static func textAttributes(
        fontSize: CGFloat,
        color: RGBAColor,
        scaleFactor: CGFloat
    ) -> [NSAttributedString.Key: Any] {
        let s = max(1, scaleFactor)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = max(1, (fontSize * 0.14).rounded())

        let shadow = NSShadow()
        if color == .inkBlack {
            shadow.shadowColor = NSColor.white.withAlphaComponent(0.32)
            shadow.shadowOffset = CGSize(width: 0, height: -0.6 * s)
            shadow.shadowBlurRadius = 2.4 * s
        } else {
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.40)
            shadow.shadowOffset = CGSize(width: 0, height: -1.2 * s)
            shadow.shadowBlurRadius = 2.2 * s
        }

        return [
            .font: font,
            .foregroundColor: color.nsColor,
            .paragraphStyle: para,
            .shadow: shadow,
        ]
    }

    private static func drawShadowedText(
        _ text: String,
        at point: CGPoint,
        fontSize: CGFloat,
        textColor: RGBAColor,
        scaleFactor: CGFloat,
        in ctx: CGContext
    ) {
        let attrs = textAttributes(fontSize: fontSize, color: textColor, scaleFactor: scaleFactor)
        let nsStr = text as NSString
        let bounds = nsStr.boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let drawRect = CGRect(
            x: point.x,
            y: point.y,
            width: ceil(bounds.width) + 4,
            height: ceil(bounds.height) + 4
        )

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = nsCtx
        nsStr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func applyFilteredMask(
        to cgImage: CGImage,
        filterName: String,
        paramKey: String,
        paramValue: CGFloat,
        rects: [CGRect],
        paths: [(points: [CGPoint], width: CGFloat)],
        ciContext: CIContext
    ) -> CGImage? {
        let orig = CIImage(cgImage: cgImage)
        let extent = orig.extent
        let h = extent.height

        guard let filter = CIFilter(name: filterName) else { return nil }
        filter.setValue(orig.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(paramValue, forKey: paramKey)
        guard let filtered = filter.outputImage?.cropped(to: extent) else { return nil }

        let cs = CGColorSpaceCreateDeviceGray()
        guard let maskCtx = CGContext(
            data: nil,
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: 8,
            bytesPerRow: cgImage.width,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        maskCtx.setFillColor(gray: 0.0, alpha: 1.0)
        maskCtx.fill(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        maskCtx.setFillColor(gray: 1.0, alpha: 1.0)
        maskCtx.setStrokeColor(gray: 1.0, alpha: 1.0)
        maskCtx.setLineCap(.round)
        maskCtx.setLineJoin(.round)

        for r in rects {
            let ciRect = CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
            maskCtx.fill(ciRect)
        }
        for p in paths where p.points.count >= 2 {
            maskCtx.setLineWidth(p.width)
            maskCtx.beginPath()
            maskCtx.move(to: CGPoint(x: p.points[0].x, y: h - p.points[0].y))
            for pt in p.points.dropFirst() {
                maskCtx.addLine(to: CGPoint(x: pt.x, y: h - pt.y))
            }
            maskCtx.strokePath()
        }

        guard let maskCG = maskCtx.makeImage(),
              let blend = CIFilter(name: "CIBlendWithMask") else {
            return nil
        }
        blend.setValue(filtered, forKey: kCIInputImageKey)
        blend.setValue(orig, forKey: kCIInputBackgroundImageKey)
        blend.setValue(CIImage(cgImage: maskCG), forKey: kCIInputMaskImageKey)
        guard let outCI = blend.outputImage else { return nil }
        return ciContext.createCGImage(outCI, from: extent)
    }
}
