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
        privacySolidColor: RGBAColor = .darkInk,
        mosaicScale: CGFloat = 14.0,
        blurRadius: CGFloat = 14.0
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
            switch item.tool {
            case .mosaic:
                if isBrush { mosaicPaths.append((item.points, max(12, item.lineWidth * 4.5))) }
                else { mosaicRects.append(item.normalizedRect) }
            case .blur:
                if isBrush { blurPaths.append((item.points, max(12, item.lineWidth * 4.5))) }
                else { blurRects.append(item.normalizedRect) }
            case .solidMask:
                if isBrush { solidPaths.append((item.points, max(12, item.lineWidth * 4.5), item.color)) }
                else { solidRects.append((item.normalizedRect, item.color)) }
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

        // 2. Render solid masks + all vector annotations in a single flipped (top-left) CoreGraphics pass.
        let cs = CGColorSpaceCreateDeviceRGB()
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
        for s in solidRects {
            ctx.setFillColor(s.color.cgColor)
            let path = CGPath(roundedRect: s.rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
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

        // Vector annotations
        for item in annotations where !item.tool.isRedactionTool {
            drawVectorAnnotation(item, in: ctx)
        }

        return ctx.makeImage() ?? workingImage
    }

    private static func drawVectorAnnotation(_ item: AnnotationItem, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item.tool {
        case .rectangle:
            let r = item.normalizedRect
            guard r.width >= 1, r.height >= 1 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.stroke(r)

        case .ellipse:
            let r = item.normalizedRect
            guard r.width >= 1, r.height >= 1 else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: r)

        case .arrow:
            drawTaperedArrow(from: item.startPoint, to: item.endPoint, width: item.lineWidth, color: item.color, in: ctx)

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
            var hlColor = item.color
            hlColor.a = 0.36
            ctx.setStrokeColor(hlColor.cgColor)
            ctx.setLineWidth(max(14, item.lineWidth * 4.0))
            ctx.setLineCap(.butt)
            ctx.beginPath()
            ctx.move(to: item.points[0])
            for pt in item.points.dropFirst() { ctx.addLine(to: pt) }
            ctx.strokePath()

        case .counter:
            let radius = max(14, item.lineWidth * 3.8)
            let center = item.startPoint
            let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(item.color.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: circle)
            drawText(
                "\(item.counterNumber)",
                at: center,
                fontSize: radius * 1.15,
                color: .pureWhite,
                centered: true,
                in: ctx
            )

        case .text:
            guard !item.text.isEmpty else { return }
            let fontSize = max(18, item.lineWidth * 5.5)
            drawText(item.text, at: item.startPoint, fontSize: fontSize, color: item.color, centered: false, in: ctx)

        default:
            break
        }
    }

    /// Draws a crisp WeChat-style tapered filled arrow.
    private static func drawTaperedArrow(from start: CGPoint, to end: CGPoint, width: CGFloat, color: RGBAColor, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 4 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLen = min(length * 0.45, max(16, width * 4.2))
        let headHalfW = headLen * 0.42
        let tailHalfW = max(1.2, width * 0.35)
        let neckHalfW = max(2.2, width * 0.72)

        let neck = CGPoint(x: end.x - ux * headLen, y: end.y - uy * headLen)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start.x + px * tailHalfW, y: start.y + py * tailHalfW))
        path.addLine(to: CGPoint(x: neck.x + px * neckHalfW, y: neck.y + py * neckHalfW))
        path.addLine(to: CGPoint(x: neck.x + px * headHalfW, y: neck.y + py * headHalfW))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: neck.x - px * headHalfW, y: neck.y - py * headHalfW))
        path.addLine(to: CGPoint(x: neck.x - px * neckHalfW, y: neck.y - py * neckHalfW))
        path.addLine(to: CGPoint(x: start.x - px * tailHalfW, y: start.y - py * tailHalfW))
        path.closeSubpath()

        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private static func drawText(_ text: String, at point: CGPoint, fontSize: CGFloat, color: RGBAColor, centered: Bool, in ctx: CGContext) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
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
