import Foundation
import CoreGraphics
import AppKit

public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case none
    case rectangle
    case ellipse
    case arrow
    case pen
    case highlighter
    case text
    case counter
    case mosaic
    case blur
    case solidMask

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .none: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .mosaic: return "checkerboard.rectangle"
        case .blur: return "drop.halffull"
        case .solidMask: return "square.fill"
        }
    }

    public var title: String {
        switch self {
        case .none: return L10n.tr("tool.none")
        case .rectangle: return L10n.tr("tool.rectangle")
        case .ellipse: return L10n.tr("tool.ellipse")
        case .arrow: return L10n.tr("tool.arrow")
        case .pen: return L10n.tr("tool.pen")
        case .highlighter: return L10n.tr("tool.highlighter")
        case .text: return L10n.tr("tool.text")
        case .counter: return L10n.tr("tool.counter")
        case .mosaic: return L10n.tr("tool.mosaic")
        case .blur: return L10n.tr("tool.blur")
        case .solidMask: return L10n.tr("tool.solid_mask")
        }
    }

    public var isShapeTool: Bool {
        self == .rectangle || self == .ellipse
    }

    public var isRedactionTool: Bool {
        self == .mosaic || self == .blur || self == .solidMask
    }

    public var redactionStyle: RedactionStyle? {
        switch self {
        case .mosaic: return .mosaic
        case .blur: return .blur
        case .solidMask: return .solid
        default: return nil
        }
    }
}

public enum AnnotationSizeTier: Int, CaseIterable, Identifiable, Sendable {
    case thin = 0
    case medium = 1
    case thick = 2

    public var id: Int { rawValue }

    /// Point size (before multiplying by `display.scaleFactor`) for the given tool.
    public func pointWidth(for tool: AnnotationTool) -> CGFloat {
        switch tool {
        case .highlighter:
            switch self {
            case .thin: return 14
            case .medium: return 21
            case .thick: return 28
            }
        case .text:
            switch self {
            case .thin: return 15
            case .medium: return 20
            case .thick: return 25
            }
        case .counter:
            switch self {
            case .thin: return 22
            case .medium: return 28
            case .thick: return 34
            }
        default:
            switch self {
            case .thin: return 2.5
            case .medium: return 4.5
            case .thick: return 7.5
            }
        }
    }

    /// Digit font size in points for counter badges.
    public var counterFontPointSize: CGFloat {
        switch self {
        case .thin: return 12
        case .medium: return 15
        case .thick: return 18
        }
    }

    public func label(for tool: AnnotationTool) -> String {
        if tool == .text || tool == .counter {
            switch self {
            case .thin: return L10n.tr("size.text_small")
            case .medium: return L10n.tr("size.text_medium")
            case .thick: return L10n.tr("size.text_large")
            }
        } else {
            switch self {
            case .thin: return L10n.tr("size.thin")
            case .medium: return L10n.tr("size.medium")
            case .thick: return L10n.tr("size.thick")
            }
        }
    }

    public var dotDiameter: CGFloat {
        switch self {
        case .thin: return 5
        case .medium: return 9
        case .thick: return 13
        }
    }

    /// Infers the closest size tier from a pixel `lineWidth` and `scaleFactor`.
    public static func closest(pixelWidth: CGFloat, tool: AnnotationTool, scaleFactor: CGFloat) -> AnnotationSizeTier {
        let pt = pixelWidth / max(1, scaleFactor)
        return allCases.min(by: { abs($0.pointWidth(for: tool) - pt) < abs($1.pointWidth(for: tool) - pt) }) ?? .medium
    }
}

public enum RedactionStyle: String, CaseIterable, Identifiable, Sendable {
    case mosaic
    case blur
    case solid

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .mosaic: return L10n.tr("redaction.mosaic")
        case .blur: return L10n.tr("redaction.blur")
        case .solid: return L10n.tr("redaction.solid")
        }
    }

    public var annotationTool: AnnotationTool {
        switch self {
        case .mosaic: return .mosaic
        case .blur: return .blur
        case .solid: return .solidMask
        }
    }
}

public struct RGBAColor: Equatable, Hashable, Sendable {
    public var r: CGFloat
    public var g: CGFloat
    public var b: CGFloat
    public var a: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public init(hex: UInt32, alpha: CGFloat = 1.0) {
        self.r = CGFloat((hex >> 16) & 0xFF) / 255.0
        self.g = CGFloat((hex >> 8) & 0xFF) / 255.0
        self.b = CGFloat(hex & 0xFF) / 255.0
        self.a = alpha
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    // 8 fixed annotation ink colors (01-foundation.md)
    public static let inkRed    = RGBAColor(hex: 0xFF453A)
    public static let inkOrange = RGBAColor(hex: 0xFF9F0A)
    public static let inkYellow = RGBAColor(hex: 0xFFD60A)
    public static let inkGreen  = RGBAColor(hex: 0x30D158)
    public static let inkBlue   = RGBAColor(hex: 0x0A84FF)
    public static let inkPurple = RGBAColor(hex: 0xBF5AF2)
    public static let inkBlack  = RGBAColor(hex: 0x1C1C1E)
    public static let inkWhite  = RGBAColor(hex: 0xFFFFFF)

    public static let palette: [RGBAColor] = [
        .inkRed, .inkOrange, .inkYellow, .inkGreen, .inkBlue, .inkPurple, .inkBlack, .inkWhite
    ]

    public var localizationKey: String {
        switch self {
        case .inkRed: return "color.red"
        case .inkOrange: return "color.orange"
        case .inkYellow: return "color.yellow"
        case .inkGreen: return "color.green"
        case .inkBlue: return "color.blue"
        case .inkPurple: return "color.purple"
        case .inkBlack: return "color.black"
        case .inkWhite: return "color.white"
        default: return "color.red"
        }
    }

    public var localizedName: String {
        L10n.tr(localizationKey)
    }
}

/// All coordinates are stored in **top-left pixel coordinates** relative to the cropped selection image.
public struct AnnotationItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var tool: AnnotationTool
    public var color: RGBAColor
    /// Pixel width / font size / badge diameter (point value * display.scaleFactor).
    public var lineWidth: CGFloat
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var counterNumber: Int

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: RGBAColor = .inkRed,
        lineWidth: CGFloat = 4.5,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        counterNumber: Int = 1
    ) {
        self.id = id
        self.tool = tool
        self.color = color
        self.lineWidth = lineWidth
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.counterNumber = counterNumber
    }

    public var normalizedRect: CGRect {
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }

    public func translated(by delta: CGPoint) -> AnnotationItem {
        var copy = self
        copy.startPoint = CGPoint(x: startPoint.x + delta.x, y: startPoint.y + delta.y)
        copy.endPoint = CGPoint(x: endPoint.x + delta.x, y: endPoint.y + delta.y)
        if !points.isEmpty {
            copy.points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        }
        return copy
    }
}

/// Snapshot-based undo/redo stack for annotations (supports draw, move, restyle, delete).
public struct AnnotationUndoStack: Sendable {
    public private(set) var items: [AnnotationItem] = []
    private var undoSnapshots: [[AnnotationItem]] = []
    private var redoSnapshots: [[AnnotationItem]] = []

    public init(items: [AnnotationItem] = []) {
        self.items = items
    }

    public var canUndo: Bool { !undoSnapshots.isEmpty }
    public var canRedo: Bool { !redoSnapshots.isEmpty }

    /// Derived from current counter annotations count + 1.
    public var nextCounter: Int {
        items.filter { $0.tool == .counter }.count + 1
    }

    /// Commits a mutation as a single undoable step.
    public mutating func commit(_ mutation: (inout [AnnotationItem]) -> Void) {
        let before = items
        mutation(&items)
        guard items != before else { return }
        undoSnapshots.append(before)
        redoSnapshots.removeAll()
    }

    /// Records a snapshot taken prior to an interactive drag (e.g. moving an annotation)
    /// so the entire drag collapses into one undo step.
    public mutating func commit(fromSnapshot before: [AnnotationItem]) {
        guard items != before else { return }
        undoSnapshots.append(before)
        redoSnapshots.removeAll()
    }

    /// Replaces items directly without pushing to undo stack (e.g. live drag preview or selection shift).
    public mutating func replaceInPlace(_ mutation: (inout [AnnotationItem]) -> Void) {
        mutation(&items)
    }

    /// Shifts all stored snapshots and current items by `delta` when the selection origin moves.
    public mutating func translateAll(by delta: CGPoint) {
        items = items.map { $0.translated(by: delta) }
        undoSnapshots = undoSnapshots.map { snap in snap.map { $0.translated(by: delta) } }
        redoSnapshots = redoSnapshots.map { snap in snap.map { $0.translated(by: delta) } }
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let prev = undoSnapshots.popLast() else { return false }
        redoSnapshots.append(items)
        items = prev
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoSnapshots.popLast() else { return false }
        undoSnapshots.append(items)
        items = next
        return true
    }

    public mutating func removeAll() {
        items.removeAll()
        undoSnapshots.removeAll()
        redoSnapshots.removeAll()
    }
}
