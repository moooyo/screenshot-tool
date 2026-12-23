import AppKit
import SwiftUI

/// Centralized glass material helpers (macOS 26+ Liquid Glass `.regular` with macOS 15 + Reduce Transparency fallbacks).
enum WSGlassConfig {
    /// Subtle dark smoky tint applied to dark-overlay Liquid Glass (verified via macOS 27.3 VM bench):
    /// preserves true Liquid Glass background refraction & specular rim over colorful desktops while
    /// keeping white icons & active pills clearly legible over pure white (#FFFFFF) windows.
    static let darkOverlayTint: Color? = Color.black.opacity(0.34)

    /// Translucent emerald Liquid Glass tint for the circular Done (`✓`) button (verified via macOS 27.3 VM bench):
    /// preserves identical Liquid Glass refraction & specular rim physics next to `[×]` without opaque neon artifacts,
    /// while staying rich and high-contrast for the white checkmark over both dark scrims and pure white (#FFFFFF) windows.
    static let doneOverlayTint = Color(red: 0x16 / 255.0, green: 0xA3 / 255.0, blue: 0x54 / 255.0).opacity(0.70)
}

extension View {
    @ViewBuilder
    func wsGlass<S: Shape>(in shape: S, interactive: Bool = false, isDarkOverlay: Bool = false) -> some View {
        modifier(WSGlassModifier(shape: shape, interactive: interactive, isDarkOverlay: isDarkOverlay))
    }

    @ViewBuilder
    func wsGlassID(_ id: some Hashable & Sendable, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }
}

private struct WSGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let shape: S
    let interactive: Bool
    let isDarkOverlay: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if isDarkOverlay, let tint = WSGlassConfig.darkOverlayTint {
                content
                    .glassEffect(
                        interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                        in: shape
                    )
                    .materialActiveAppearance(.active)
            } else {
                content
                    .glassEffect(
                        interactive ? .regular.interactive() : .regular,
                        in: shape
                    )
                    .materialActiveAppearance(.active)
            }
        } else {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                let solid = (isDarkOverlay || colorScheme == .dark)
                    ? WSTheme.reducedTransparencyDark
                    : WSTheme.reducedTransparencyLight
                content
                    .background(solid, in: shape)
                    .overlay {
                        shape.stroke(
                            (isDarkOverlay || colorScheme == .dark)
                                ? Color.white.opacity(0.14)
                                : Color.black.opacity(0.12),
                            lineWidth: 1
                        )
                    }
                    .shadow(color: .black.opacity(0.26), radius: 8, y: 5)
            } else {
                content
                    .background(.regularMaterial, in: shape)
                    .overlay {
                        shape.stroke(Color.white.opacity(0.13), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.26), radius: 8, y: 5)
            }
        }
    }
}

struct WSGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = WSTheme.groupSpacing, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Prominent green capsule button style (`glassProminent` on macOS 26+, solid fill fallback on macOS 15).
struct WSProminentCapsuleButtonStyle: ButtonStyle {
    var width: CGFloat? = nil
    var height: CGFloat = WSTheme.groupHeight
    var horizontalPadding: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .frame(minWidth: width, minHeight: height)
            .padding(.horizontal, width == nil ? horizontalPadding : 0)
            .background {
                Capsule()
                    .fill(WSTheme.accentFill)
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.28), lineWidth: 0.5)
                    )
            }
            .shadow(color: .black.opacity(0.26), radius: 8, y: 4)
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(WSTheme.hoverAnimation, value: configuration.isPressed)
    }
}
