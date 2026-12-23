import SwiftUI
import WeSnapCore

/// Circular 34 × 34 icon button inside a glass group capsule (01-foundation.md).
struct WSIconButton: View {
    let id: String
    let systemImage: String
    let title: String
    var shortcut: String? = nil
    var isSelected: Bool = false
    var isDisabled: Bool = false
    var isLoading: Bool = false
    var size: CGFloat = WSTheme.iconButtonSize
    var iconSize: CGFloat = 16
    var tooltipState: WSTooltipBarState
    var tooltipDirection: WSTooltipDirection = .up
    var tooltipEdge: WSTooltipEdge = .center
    var showTooltipOnFocus: Bool = true
    let action: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button {
            tooltipState.hideImmediately()
            action()
        } label: {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .medium))
                        .environment(\.locale, Locale(identifier: "en"))
                }
            }
            .foregroundStyle(isDisabled ? Color.primary.opacity(0.34) : Color.primary)
            .frame(width: size, height: size)
            .background(fillColor, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .focusEffectDisabled()
        .disabled(isDisabled || isLoading)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in
            if showTooltipOnFocus {
                tooltipState.focusChanged(id: id, focused: focused)
            }
        }
        .wsTooltip(
            id: id,
            title: title,
            shortcut: shortcut,
            barState: tooltipState,
            direction: tooltipDirection,
            edge: tooltipEdge,
            isHoveredBinding: $isHovered
        )
        .animation(WSTheme.hoverAnimation, value: isHovered)
        .animation(WSTheme.hoverAnimation, value: isSelected)
    }

    private var fillColor: Color {
        if isDisabled { return .clear }
        if isSelected { return WSTheme.controlFillActive }
        if isHovered { return WSTheme.controlFill }
        return .clear
    }
}

/// Prominent 40 × 40 translucent emerald Liquid Glass checkmark Done button
/// (1pt optical inset relative to 42pt dark glass groups so its higher-contrast rim reads identically sized).
struct WSDoneButton: View {
    let id: String
    let title: String
    var shortcut: String? = "↩"
    var tooltipState: WSTooltipBarState
    var tooltipDirection: WSTooltipDirection = .up
    var tooltipEdge: WSTooltipEdge = .trailing
    let action: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        prominentButton
            .focused($isFocused)
            .onChange(of: isFocused) { _, focused in
                tooltipState.focusChanged(id: id, focused: focused)
            }
            .wsTooltip(
                id: id,
                title: title,
                shortcut: shortcut,
                barState: tooltipState,
                direction: tooltipDirection,
                edge: tooltipEdge,
                isHoveredBinding: $isHovered
            )
            .animation(WSTheme.hoverAnimation, value: isHovered)
    }

    @ViewBuilder
    private var prominentButton: some View {
        if #available(macOS 26, *) {
            Button {
                tooltipState.hideImmediately()
                action()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: WSTheme.doneButtonWidth, height: WSTheme.doneButtonWidth)
                    .background(isHovered ? Color.white.opacity(0.14) : Color.clear, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(WSScalePressButtonStyle())
            .glassEffect(.regular.tint(WSGlassConfig.doneOverlayTint).interactive(), in: Circle())
            .materialActiveAppearance(.active)
            .focusEffectDisabled()
        } else {
            Button {
                tooltipState.hideImmediately()
                action()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(WSProminentCapsuleButtonStyle(width: WSTheme.doneButtonWidth, height: WSTheme.doneButtonWidth))
            .focusEffectDisabled()
        }
    }
}

/// Glass capsule group wrapping a row of buttons (height 42, padding 4, spacing 2).
struct WSGlassGroup<Content: View>: View {
    var spacing: CGFloat = WSTheme.groupItemSpacing
    var isDarkOverlay: Bool = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: spacing) {
            content()
        }
        .padding(WSTheme.groupPadding)
        .frame(height: WSTheme.groupHeight)
        .wsGlass(in: Capsule(), interactive: true, isDarkOverlay: isDarkOverlay)
    }
}

/// Custom pill segmented control used inside floating glass strips (outer 30, segment 26, padH 12, font 12.5).
struct WSSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { opt in
                let active = (selection == opt)
                Button {
                    selection = opt
                } label: {
                    Text(label(opt))
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 12)
                        .frame(height: WSTheme.segmentInnerHeight)
                        .background(segmentBackground(active: active))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .frame(height: WSTheme.segmentOuterHeight)
        .background(WSTheme.controlFill, in: Capsule())
    }

    @ViewBuilder
    private func segmentBackground(active: Bool) -> some View {
        if active {
            if colorScheme == .light {
                Capsule()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
            } else {
                Capsule()
                    .fill(WSTheme.controlFillActive)
            }
        }
    }
}

/// Toggle chip button inside property strips (height 26, hPad 10, cornerRadius 13, font 12.5).
struct WSChipButton: View {
    let title: String
    var count: Int? = nil
    var showCheckmark: Bool = false
    var isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if showCheckmark && isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .opacity(0.8)
                }
            }
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(isSelected ? WSTheme.controlFillActive : WSTheme.controlFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
    }
}

/// Size tier dot button (26 × 26, dot 5 / 9 / 13).
struct WSSizeDotButton: View {
    let id: String
    let tier: AnnotationSizeTier
    let tool: AnnotationTool
    let isSelected: Bool
    var tooltipState: WSTooltipBarState
    var tooltipDirection: WSTooltipDirection = .down
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            tooltipState.hideImmediately()
            action()
        } label: {
            Circle()
                .fill(Color.white.opacity(isSelected ? 1.0 : 0.90))
                .frame(width: tier.dotDiameter, height: tier.dotDiameter)
                .frame(width: WSTheme.swatchButtonSize, height: WSTheme.swatchButtonSize)
                .background(isSelected ? WSTheme.controlFillActive : (isHovered ? WSTheme.controlFill : .clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .wsTooltip(
            id: id,
            title: tier.label(for: tool),
            barState: tooltipState,
            direction: tooltipDirection,
            isHoveredBinding: $isHovered
        )
    }
}

/// Ink color swatch button (26 × 26, swatch 16, selected ring = 2pt dark gap + 2pt white ring).
struct WSColorSwatchButton: View {
    let id: String
    let color: RGBAColor
    let isSelected: Bool
    var tooltipState: WSTooltipBarState
    var tooltipDirection: WSTooltipDirection = .down
    let action: () -> Void

    var body: some View {
        Button {
            tooltipState.hideImmediately()
            action()
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(Color(red: 40 / 255.0, green: 43 / 255.0, blue: 47 / 255.0))
                        .frame(width: 20, height: 20)
                }
                Circle()
                    .fill(Color(nsColor: color.nsColor))
                    .frame(width: WSTheme.swatchDiameter, height: WSTheme.swatchDiameter)
                    .overlay {
                        if !isSelected {
                            Circle()
                                .stroke(Color.white.opacity(0.34), lineWidth: 1)
                        }
                    }
            }
            .frame(width: WSTheme.swatchButtonSize, height: WSTheme.swatchButtonSize)
            .contentShape(Circle())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .wsTooltip(
            id: id,
            title: color.localizedName,
            barState: tooltipState,
            direction: tooltipDirection
        )
    }
}

/// Standard pill text button inside overlays/popovers (height 28, hPad 13).
struct WSPillButton: View {
    let title: String
    var isPrimary: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isPrimary ? .semibold : .regular))
                .foregroundStyle(isPrimary ? Color.white : (isDisabled ? Color.primary.opacity(0.34) : Color.primary))
                .padding(.horizontal, 13)
                .frame(height: WSTheme.pillButtonHeight)
                .background(backgroundFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .disabled(isDisabled)
        .overlay {
            WSHoverTracker { isHovered = $0 }
        }
    }

    private var backgroundFill: Color {
        if isPrimary {
            return isDisabled ? WSTheme.accentFill.opacity(0.45) : WSTheme.accentFill
        }
        return isHovered ? WSTheme.controlFillActive : WSTheme.controlFill
    }
}

/// Vertical 1 × 20 hairline separator inside property strips.
struct WSStripDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: 20)
    }
}

/// Press animation scaling down to 92% (01-foundation.md).
struct WSScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(WSTheme.hoverAnimation, value: configuration.isPressed)
    }
}
