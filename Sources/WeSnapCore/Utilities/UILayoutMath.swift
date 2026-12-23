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

    public static func load() -> (image: CGImage, spec: RedactionPreviewSpec)? {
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
}
