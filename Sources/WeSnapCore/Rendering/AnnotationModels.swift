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

    public var isRedactionTool: Bool {
        self == .mosaic || self == .blur || self == .solidMask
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
}

public struct RGBAColor: Equatable, Hashable, Sendable {
    public var r: CGFloat
    public var g: CGFloat
    public var b: CGFloat
    public var a: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    public static let wechatRed    = RGBAColor(r: 0.96, g: 0.25, b: 0.22)
    public static let wechatOrange = RGBAColor(r: 0.98, g: 0.58, b: 0.12)
    public static let wechatYellow = RGBAColor(r: 0.99, g: 0.82, b: 0.15)
    public static let wechatGreen  = RGBAColor(r: 0.03, g: 0.76, b: 0.38)
    public static let wechatBlue   = RGBAColor(r: 0.16, g: 0.55, b: 0.98)
    public static let wechatPurple = RGBAColor(r: 0.62, g: 0.38, b: 0.96)
    public static let darkInk      = RGBAColor(r: 0.12, g: 0.13, b: 0.16)
    public static let pureWhite    = RGBAColor(r: 1.0, g: 1.0, b: 1.0)

    public static let palette: [RGBAColor] = [
        .wechatRed, .wechatOrange, .wechatYellow, .wechatGreen, .wechatBlue, .wechatPurple, .darkInk, .pureWhite
    ]
}

/// All coordinates are stored in **top-left pixel coordinates** relative to the cropped selection image.
public struct AnnotationItem: Identifiable, Sendable {
    public let id: UUID
    public var tool: AnnotationTool
    public var color: RGBAColor
    public var lineWidth: CGFloat
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var counterNumber: Int

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: RGBAColor = .wechatRed,
        lineWidth: CGFloat = 4.0,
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
}
