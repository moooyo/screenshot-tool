import AppKit
import SwiftUI

enum WSTheme {
    // MARK: - Adaptive Semantic Colors (01-foundation.md)

    static let accentFillNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x14 / 255.0, green: 0x8F / 255.0, blue: 0x4C / 255.0, alpha: 1)
            : NSColor(srgbRed: 0x0E / 255.0, green: 0x8F / 255.0, blue: 0x4C / 255.0, alpha: 1)
    }

    static let accentTextNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x34 / 255.0, green: 0xD2 / 255.0, blue: 0x6B / 255.0, alpha: 1)
            : NSColor(srgbRed: 0x0A / 255.0, green: 0x82 / 255.0, blue: 0x44 / 255.0, alpha: 1)
    }

    static let warningNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0xFF / 255.0, green: 0xB3 / 255.0, blue: 0x40 / 255.0, alpha: 1)
            : NSColor(srgbRed: 0xA8 / 255.0, green: 0x4E / 255.0, blue: 0x00 / 255.0, alpha: 1)
    }

    static let dangerNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0xFF / 255.0, green: 0x69 / 255.0, blue: 0x61 / 255.0, alpha: 1)
            : NSColor(srgbRed: 0xC8 / 255.0, green: 0x26 / 255.0, blue: 0x1C / 255.0, alpha: 1)
    }

    static let contentBackgroundNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x19 / 255.0, green: 0x1B / 255.0, blue: 0x1D / 255.0, alpha: 1)
            : NSColor.white
    }

    static let controlFillNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.09)
            : NSColor.black.withAlphaComponent(0.06)
    }

    static let controlFillActiveNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.22)
            : NSColor.black.withAlphaComponent(0.10)
    }

    static let accentFill = Color(nsColor: accentFillNS)
    static let accentText = Color(nsColor: accentTextNS)
    static let warning = Color(nsColor: warningNS)
    static let danger = Color(nsColor: dangerNS)
    static let contentBackground = Color(nsColor: contentBackgroundNS)
    static let controlFill = Color(nsColor: controlFillNS)
    static let controlFillActive = Color(nsColor: controlFillActiveNS)

    // MARK: - Appearance-Invariant Colors

    static let selectionGreenNS = NSColor(srgbRed: 0x34 / 255.0, green: 0xD2 / 255.0, blue: 0x6B / 255.0, alpha: 1)
    static let selectionGreen = Color(nsColor: selectionGreenNS)
    static let longWarningOrangeNS = NSColor(srgbRed: 0xFF / 255.0, green: 0x9F / 255.0, blue: 0x0A / 255.0, alpha: 1)
    static let longWarningOrange = Color(nsColor: longWarningOrangeNS)
    static let accessibilityBlue = Color(red: 0x0A / 255.0, green: 0x62 / 255.0, blue: 0xD0 / 255.0)
    static let qrYellowNS = NSColor(srgbRed: 1.0, green: 0xD6 / 255.0, blue: 0x0A / 255.0, alpha: 1)

    static let captureScrimNS = NSColor(srgbRed: 9 / 255.0, green: 12 / 255.0, blue: 16 / 255.0, alpha: 0.35)
    static let longScrimNS = NSColor(srgbRed: 9 / 255.0, green: 12 / 255.0, blue: 16 / 255.0, alpha: 0.22)

    static let reducedTransparencyDark = Color(red: 0x26 / 255.0, green: 0x29 / 255.0, blue: 0x2D / 255.0)
    static let reducedTransparencyLight = Color(red: 0xF4 / 255.0, green: 0xF5 / 255.0, blue: 0xF6 / 255.0)

    static let menuBarSuccessGreen = NSColor(srgbRed: 0x14 / 255.0, green: 0x8F / 255.0, blue: 0x4C / 255.0, alpha: 1)

    // MARK: - Metrics (01-foundation.md)

    static let iconButtonSize: CGFloat = 34
    static let groupHeight: CGFloat = 42
    static let groupPadding: CGFloat = 4
    static let groupItemSpacing: CGFloat = 2
    static let groupSpacing: CGFloat = 8
    static let doneButtonWidth: CGFloat = 58
    static let stripHeight: CGFloat = 38
    static let swatchButtonSize: CGFloat = 26
    static let swatchDiameter: CGFloat = 16
    static let segmentOuterHeight: CGFloat = 30
    static let segmentInnerHeight: CGFloat = 26
    static let pillButtonHeight: CGFloat = 28

    // MARK: - Animations

    @MainActor
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @MainActor
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    @MainActor
    static var springAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.26, bounce: 0.2)
    }

    @MainActor
    static var hoverAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.14) : .easeOut(duration: 0.16)
    }

    @MainActor
    static var popTransition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.14))
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.94)),
            removal: .opacity
        )
    }
}
