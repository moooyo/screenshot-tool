import Foundation
import CoreGraphics
import AppKit

// MARK: - Capture Toolbar & Property Strip Layout (02-capture.md)

public enum ToolbarPlacement: Equatable, Sendable {
    case below
    case above
    case inside
}

public struct ToolbarLayoutResult: Equatable, Sendable {
    public let placement: ToolbarPlacement
    public let toolbarOrigin: CGPoint
    public let toolbarWidth: CGFloat
    public let stripY: CGFloat

    public func stripX(stripWidth: CGFloat, alignRight: Bool, screenWidth: CGFloat) -> CGFloat {
        let rawX = alignRight
            ? (toolbarOrigin.x + toolbarWidth - stripWidth)
            : (toolbarOrigin.x + 86)
        let maxX = max(12, screenWidth - stripWidth - 12)
        return min(max(rawX, 12), maxX)
    }

    public var isSizeBadgeInside: Bool {
        placement == .above
    }
}

public enum CaptureToolbarLayout {
    public static let toolbarWidth: CGFloat = 632
    public static let toolbarHeight: CGFloat = 42
    public static let stripHeight: CGFloat = 38

    public static func compute(
        selection: CGRect,
        screenSize: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        width: CGFloat = toolbarWidth
    ) -> ToolbarLayoutResult {
        let effectiveSafeBottom = max(10, safeBottom)
        let maxX = max(12, screenSize.width - width - 12)
        let x = min(max(selection.maxX - width, 12), maxX)

        let belowY = selection.maxY + 14
        if belowY + 88 <= screenSize.height - effectiveSafeBottom {
            return ToolbarLayoutResult(
                placement: .below,
                toolbarOrigin: CGPoint(x: x, y: belowY),
                toolbarWidth: width,
                stripY: belowY + 50
            )
        }

        if selection.minY - 102 > safeTop {
            let aboveY = selection.minY - 56
            return ToolbarLayoutResult(
                placement: .above,
                toolbarOrigin: CGPoint(x: x, y: aboveY),
                toolbarWidth: width,
                stripY: aboveY - 46
            )
        }

        let insideY = min(screenSize.height - effectiveSafeBottom - 86, selection.maxY - 92)
        return ToolbarLayoutResult(
            placement: .inside,
            toolbarOrigin: CGPoint(x: x, y: insideY),
            toolbarWidth: width,
            stripY: insideY - 46
        )
    }

    /// Computes top-left origin for the 26pt-high size badge.
    public static func sizeBadgeOrigin(
        selection: CGRect,
        toolbarPlacement: ToolbarPlacement?
    ) -> CGPoint {
        if selection.minY < 66 || toolbarPlacement == .above {
            return CGPoint(x: selection.minX + 10, y: selection.minY + 10)
        }
        return CGPoint(x: max(8, selection.minX), y: selection.minY - 36)
    }
}

// MARK: - History Equal-Height Justified Grid Layout (05-menubar-history.md)

public struct HistoryLayoutItem: Equatable, Sendable {
    public let id: UUID
    public let aspectRatio: CGFloat

    public init(id: UUID, aspectRatio: CGFloat) {
        self.id = id
        self.aspectRatio = aspectRatio
    }

    public init(historyItem: CaptureHistoryItem) {
        self.id = historyItem.id
        if historyItem.kind == .longScreenshot {
            self.aspectRatio = 0.74
        } else if historyItem.height > 0 {
            self.aspectRatio = CGFloat(historyItem.width) / CGFloat(historyItem.height)
        } else {
            self.aspectRatio = 1.0
        }
    }
}

public struct HistoryLaidOutCell: Equatable, Sendable {
    public let id: UUID
    public let width: CGFloat
    public let height: CGFloat
}

public struct HistoryLaidOutRow: Equatable, Sendable {
    public let cells: [HistoryLaidOutCell]
    public let height: CGFloat
    public let isFullRow: Bool
}

public enum HistoryGridLayout {
    public static let defaultGap: CGFloat = 16
    public static let defaultMaxRowHeight: CGFloat = 172
    public static let minAspect: CGFloat = 0.5
    public static let maxAspect: CGFloat = 4.0

    public static func clampedAspect(_ ratio: CGFloat) -> CGFloat {
        min(max(ratio, minAspect), maxAspect)
    }

    public static func layoutRows(
        items: [HistoryLayoutItem],
        availableWidth: CGFloat,
        gap: CGFloat = defaultGap,
        maxRowHeight: CGFloat = defaultMaxRowHeight
    ) -> [HistoryLaidOutRow] {
        guard !items.isEmpty, availableWidth > 1 else { return [] }

        var rows: [HistoryLaidOutRow] = []
        var current: [(id: UUID, ratio: CGFloat)] = []
        var ratioSum: CGFloat = 0

        for item in items {
            let r = clampedAspect(item.aspectRatio)
            current.append((item.id, r))
            ratioSum += r
            let gaps = gap * CGFloat(current.count - 1)
            let h = (availableWidth - gaps) / ratioSum
            if h <= maxRowHeight {
                let rowH = max(1, h)
                let cells = current.map { entry in
                    HistoryLaidOutCell(id: entry.id, width: entry.ratio * rowH, height: rowH)
                }
                rows.append(HistoryLaidOutRow(cells: cells, height: rowH, isFullRow: true))
                current.removeAll(keepingCapacity: true)
                ratioSum = 0
            }
        }

        if !current.isEmpty {
            let rowH = maxRowHeight
            let cells = current.map { entry in
                HistoryLaidOutCell(id: entry.id, width: entry.ratio * rowH, height: rowH)
            }
            rows.append(HistoryLaidOutRow(cells: cells, height: rowH, isFullRow: false))
        }

        return rows
    }
}

// MARK: - OCR Text Joining (02-capture.md)

public enum OCRTextFormatter {
    public static func format(lines: [OCRLine], byParagraph: Bool) -> String {
        guard !lines.isEmpty else { return "" }
        if !byParagraph {
            return lines.map(\.text).joined(separator: "\n")
        }

        var paragraphs: [[String]] = []
        var lastPara: Int?
        for line in lines {
            if let lp = lastPara, lp == line.paragraphIndex, !paragraphs.isEmpty {
                paragraphs[paragraphs.count - 1].append(line.text)
            } else {
                paragraphs.append([line.text])
                lastPara = line.paragraphIndex
            }
        }

        return paragraphs.map { joinParagraphLines($0) }.joined(separator: "\n\n")
    }

    public static func joinParagraphLines(_ lines: [String]) -> String {
        guard var result = lines.first else { return "" }
        for next in lines.dropFirst() {
            guard !next.isEmpty else { continue }
            if result.isEmpty {
                result = next
                continue
            }
            if let left = result.last, let right = next.first,
               isCJKOrFullWidth(left) && isCJKOrFullWidth(right) {
                result += next
            } else {
                result += " " + next
            }
        }
        return result
    }

    public static func isCJKOrFullWidth(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)       // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)       // CJK Extension A
            || (0x20000...0x2A6DF).contains(v)     // CJK Extension B
            || (0x3000...0x303F).contains(v)       // CJK Symbols and Punctuation
            || (0x3040...0x309F).contains(v)       // Hiragana
            || (0x30A0...0x30FF).contains(v)       // Katakana
            || (0xAC00...0xD7AF).contains(v)       // Hangul Syllables
            || (0xFF00...0xFFEF).contains(v)       // Halfwidth and Fullwidth Forms
            || (0xFE30...0xFE4F).contains(v)       // CJK Compatibility Forms
            || (0x2018...0x201F).contains(v)       // Smart quotes ‘ ’ “ ”
            || v == 0x2014 || v == 0x2026          // — …
    }
}

// MARK: - Privacy Sensitivity Slider Mapping (06-settings-welcome.md)

public enum PrivacySensitivity {
    public static let levelCount = 12
    public static let maxLevel = 11

    /// `threshold = 0.80 - 0.05 * level`, rounded to 2 decimal places. Level 5 -> 0.55.
    public static func threshold(forLevel level: Int) -> Double {
        let clamped = min(max(level, 0), maxLevel)
        let raw = 0.80 - 0.05 * Double(clamped)
        return (raw * 100.0).rounded() / 100.0
    }

    public static func level(forThreshold threshold: Double) -> Int {
        let rounded = (threshold * 100.0).rounded() / 100.0
        let rawLevel = Int(((0.80 - rounded) / 0.05).rounded())
        return min(max(rawLevel, 0), maxLevel)
    }
}

// MARK: - Selection Shift Translation (02-capture.md)

public enum AnnotationCoordinateShift {
    /// Translates annotation items and privacy regions when the selection top-left moves by `deltaPoints`.
    public static func translate(
        annotations: [AnnotationItem],
        privacyRegions: [PrivacyRegion],
        selectionOriginDeltaPoints delta: CGPoint,
        scaleFactor: CGFloat
    ) -> (annotations: [AnnotationItem], privacyRegions: [PrivacyRegion]) {
        let pixelDelta = CGPoint(x: -delta.x * scaleFactor, y: -delta.y * scaleFactor)
        let shiftedAnnotations = annotations.map { $0.translated(by: pixelDelta) }
        let shiftedPrivacy = privacyRegions.map { reg -> PrivacyRegion in
            var copy = reg
            copy.rect = reg.rect.offsetBy(dx: pixelDelta.x, dy: pixelDelta.y)
            return copy
        }
        return (shiftedAnnotations, shiftedPrivacy)
    }
}

// MARK: - Settings Auto-Redact Preview Asset Loader (06-settings-welcome.md)

public struct RedactionPreviewRegion: Codable, Sendable {
    public let category: String
    public let score: Double
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let cornerRadius: Double

    public var privacyCategory: PrivacyCategory? {
        switch category {
        case "avatar": return .avatar
        case "nickname": return .nickname
        case "face": return .face
        case "code_id", "codeOrID": return .codeOrID
        case "text", "chatText": return .chatText
        default: return nil
        }
    }
}

public struct RedactionPreviewSpec: Codable, Sendable {
    public let image: String
    public let regions: [RedactionPreviewRegion]

    public static func load(language: AppLanguage = WeSnapSettings.shared.appLanguage) -> (image: CGImage, spec: RedactionPreviewSpec)? {
        if L10n.effectiveLanguageCode(for: language) == "en" {
            return makeEnglishPreview()
        }
        return loadBundledChinesePreview()
    }

    private static func loadBundledChinesePreview() -> (image: CGImage, spec: RedactionPreviewSpec)? {
        let jsonURL = Bundle.main.url(forResource: "redaction-preview", withExtension: "json")
            ?? Bundle.module.url(forResource: "redaction-preview", withExtension: "json")
        let imgURL = Bundle.main.url(forResource: "redaction-preview@2x", withExtension: "png")
            ?? Bundle.module.url(forResource: "redaction-preview@2x", withExtension: "png")
            ?? Bundle.main.url(forResource: "redaction-preview", withExtension: "png")
            ?? Bundle.module.url(forResource: "redaction-preview", withExtension: "png")

        guard let jsonURL, let imgURL,
              let data = try? Data(contentsOf: jsonURL),
              let spec = try? JSONDecoder().decode(RedactionPreviewSpec.self, from: data),
              let nsImg = NSImage(contentsOf: imgURL),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return (cg, spec)
    }

    /// Programmatically renders a crisp @2x English chat preview matching the Chinese handoff asset's
    /// exact palette, typography, aspect ratio (1272 × 412 px / 636 × 206 pt), and sensitivity scores.
    private static func makeEnglishPreview() -> (image: CGImage, spec: RedactionPreviewSpec)? {
        let ptW: CGFloat = 636
        let ptH: CGFloat = 206
        let scale: CGFloat = 2
        let pxW = Int(ptW * scale)
        let pxH = Int(ptH * scale)

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return loadBundledChinesePreview()
        }

        // Flip to top-left point coordinates (636 × 206 pt)
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scale, y: -scale)

        func hexColor(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        }

        // Chat canvas background (#F3F5F6)
        ctx.setFillColor(hexColor(0xF3F5F6).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: ptW, height: ptH))

        let nameFont = NSFont.systemFont(ofSize: 12, weight: .regular)
        let bodyFont = NSFont.systemFont(ofSize: 14.5, weight: .regular)
        let avatarFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let nameColor = hexColor(0x5B6468)
        let bodyColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.87)

        func drawText(_ str: String, at origin: CGPoint, font: NSFont, color: NSColor) -> CGSize {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let ns = str as NSString
            let sz = ns.size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            ns.draw(at: origin, withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
            return sz
        }

        func drawAvatar(_ initial: String, rect: CGRect, bgHex: UInt32) {
            ctx.setFillColor(hexColor(bgHex).cgColor)
            ctx.fillEllipse(in: rect)
            let attrs: [NSAttributedString.Key: Any] = [.font: avatarFont, .foregroundColor: NSColor.white]
            let sz = (initial as NSString).size(withAttributes: attrs)
            _ = drawText(
                initial,
                at: CGPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2),
                font: avatarFont,
                color: .white
            )
        }

        func drawBubble(rect: CGRect, bgHex: UInt32) {
            ctx.setFillColor(hexColor(bgHex).cgColor)
            let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }

        func region(cat: String, score: Double, rect: CGRect, cornerRadius: Double) -> RedactionPreviewRegion {
            RedactionPreviewRegion(
                category: cat,
                score: score,
                x: Double(rect.minX / ptW),
                y: Double(rect.minY / ptH),
                width: Double(rect.width / ptW),
                height: Double(rect.height / ptH),
                cornerRadius: cornerRadius
            )
        }

        var regions: [RedactionPreviewRegion] = []

        // Message 1 (left)
        let av1 = CGRect(x: 22, y: 12, width: 36, height: 36)
        drawAvatar("A", rect: av1, bgHex: 0x2E7E8C)
        regions.append(region(cat: "avatar", score: 0.93, rect: av1.insetBy(dx: -2, dy: -2), cornerRadius: 18))

        let name1Pos = CGPoint(x: 70, y: 9)
        let name1Sz = drawText("Alex Lin", at: name1Pos, font: nameFont, color: nameColor)
        regions.append(region(
            cat: "nickname",
            score: 0.74,
            rect: CGRect(x: name1Pos.x - 2, y: name1Pos.y - 1, width: name1Sz.width + 4, height: name1Sz.height + 2),
            cornerRadius: 3.5
        ))

        let msg1Text = "Site photos are in the shared drive. Please check by Thursday."
        let msg1Sz = (msg1Text as NSString).size(withAttributes: [.font: bodyFont])
        drawBubble(rect: CGRect(x: 70, y: 27, width: msg1Sz.width + 24, height: 34), bgHex: 0xFFFFFF)
        _ = drawText(msg1Text, at: CGPoint(x: 82, y: 35), font: bodyFont, color: bodyColor)

        // Message 2 (left, 2-line bubble)
        let av2 = CGRect(x: 22, y: 76, width: 36, height: 36)
        drawAvatar("M", rect: av2, bgHex: 0xC2703D)
        regions.append(region(cat: "avatar", score: 0.90, rect: av2.insetBy(dx: -2, dy: -2), cornerRadius: 18))

        let name2Pos = CGPoint(x: 70, y: 73)
        let name2Sz = drawText("Maya Gu", at: name2Pos, font: nameFont, color: nameColor)
        regions.append(region(
            cat: "nickname",
            score: 0.63,
            rect: CGRect(x: name2Pos.x - 2, y: name2Pos.y - 1, width: name2Sz.width + 4, height: name2Sz.height + 2),
            cornerRadius: 3.5
        ))

        let msg2Line1 = "Raise the deck railing height to 1.2 m,"
        let msg2Line2 = "the crew arrives tomorrow at 9 AM."
        let m2s1 = (msg2Line1 as NSString).size(withAttributes: [.font: bodyFont])
        let m2s2 = (msg2Line2 as NSString).size(withAttributes: [.font: bodyFont])
        let bub2W = max(m2s1.width, m2s2.width) + 24
        drawBubble(rect: CGRect(x: 70, y: 91, width: bub2W, height: 54), bgHex: 0xFFFFFF)
        let m2p1 = CGPoint(x: 82, y: 98)
        let m2p2 = CGPoint(x: 82, y: 119)
        _ = drawText(msg2Line1, at: m2p1, font: bodyFont, color: bodyColor)
        _ = drawText(msg2Line2, at: m2p2, font: bodyFont, color: bodyColor)

        // Low-score body lines intentionally misclassified as nickname at aggressive thresholds (matching redaction-preview.json)
        regions.append(region(
            cat: "nickname",
            score: 0.41,
            rect: CGRect(x: m2p2.x - 2, y: m2p2.y - 1, width: m2s2.width + 4, height: m2s2.height + 2),
            cornerRadius: 3.5
        ))
        regions.append(region(
            cat: "nickname",
            score: 0.33,
            rect: CGRect(x: m2p1.x - 2, y: m2p1.y - 1, width: m2s1.width + 4, height: m2s1.height + 2),
            cornerRadius: 3.5
        ))

        // Message 3 (right, self) — fits cleanly above bottom edge with breathing room
        let av3 = CGRect(x: ptW - 22 - 36, y: 158, width: 36, height: 36)
        drawAvatar("E", rect: av3, bgHex: 0x47515C)
        regions.append(region(cat: "avatar", score: 0.88, rect: av3.insetBy(dx: -2, dy: -2), cornerRadius: 18))

        let msg3Text = "Got it, I’ll send a revised draft this afternoon."
        let m3s = (msg3Text as NSString).size(withAttributes: [.font: bodyFont])
        let bub3W = m3s.width + 24
        let bub3X = av3.minX - 12 - bub3W
        drawBubble(rect: CGRect(x: bub3X, y: 159, width: bub3W, height: 34), bgHex: 0xCFE6EA)
        let m3p = CGPoint(x: bub3X + 12, y: 167)
        _ = drawText(msg3Text, at: m3p, font: bodyFont, color: bodyColor)
        regions.append(region(
            cat: "nickname",
            score: 0.27,
            rect: CGRect(x: m3p.x - 2, y: m3p.y - 1, width: m3s.width + 4, height: m3s.height + 2),
            cornerRadius: 3.5
        ))

        guard let cg = ctx.makeImage() else {
            return loadBundledChinesePreview()
        }
        return (cg, RedactionPreviewSpec(image: "generated-en", regions: regions))
    }
}
