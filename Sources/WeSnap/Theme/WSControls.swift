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
    var accentWhenSelected: Bool = false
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
            .foregroundStyle(
                isDisabled
                    ? Color.primary.opacity(0.34)
                    : ((isSelected && accentWhenSelected) ? WSTheme.accentText : Color.primary)
            )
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

/// Prominent 42 × 42 translucent emerald Liquid Glass checkmark Done button.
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
                verticalOffset: 33,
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
                    .frame(width: WSTheme.doneButtonWidth, height: WSTheme.groupHeight)
                    .background(
                        isHovered ? Color(red: 0.24, green: 0.88, blue: 0.48).opacity(0.20) : Color.clear,
                        in: Circle()
                    )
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
            .buttonStyle(WSProminentCapsuleButtonStyle(width: WSTheme.doneButtonWidth, height: WSTheme.groupHeight))
            .focusEffectDisabled()
        }
    }
}

/// Prominent translucent emerald Liquid Glass capsule button for dark overlays (e.g. Start Long Capture, Copy Text),
/// matching `WSGlassGroup`'s 42pt height, glass physics, and hover/press responsiveness.
struct WSPrimaryGlassCapsuleButton<Label: View>: View {
    var isDisabled: Bool = false
    var horizontalPadding: CGFloat = 16
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovered = false

    var body: some View {
        if #available(macOS 26, *) {
            Button(action: action) {
                label()
                    .foregroundStyle(isDisabled ? Color.white.opacity(0.45) : Color.white)
                    .padding(.horizontal, horizontalPadding)
                    .frame(height: WSTheme.groupHeight)
                    .background(
                        (isHovered && !isDisabled)
                            ? Color(red: 0.24, green: 0.88, blue: 0.48).opacity(0.20)
                            : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(WSScalePressButtonStyle())
            .glassEffect(.regular.tint(WSGlassConfig.doneOverlayTint).interactive(), in: Capsule())
            .materialActiveAppearance(.active)
            .focusEffectDisabled()
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.55 : 1.0)
            .overlay {
                WSHoverTracker { isHovered = $0 }
            }
            .animation(WSTheme.hoverAnimation, value: isHovered)
        } else {
            Button(action: action) {
                label()
            }
            .buttonStyle(WSProminentCapsuleButtonStyle(height: WSTheme.groupHeight, horizontalPadding: horizontalPadding))
            .focusEffectDisabled()
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.55 : 1.0)
        }
    }
}

/// Glass capsule group wrapping a row of buttons (height 42, padding 4, spacing 2).
/// Pass `isCircle: true` for single-icon buttons (`[×]`, `<`) so the glass renders as an exact concentric 42 × 42 circle.
struct WSGlassGroup<Content: View>: View {
    var spacing: CGFloat = WSTheme.groupItemSpacing
    var isDarkOverlay: Bool = true
    var isCircle: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isCircle {
            content()
                .padding(WSTheme.groupPadding)
                .frame(width: WSTheme.groupHeight, height: WSTheme.groupHeight)
                .wsGlass(in: Circle(), interactive: true, isDarkOverlay: isDarkOverlay)
        } else {
            HStack(spacing: spacing) {
                content()
            }
            .padding(WSTheme.groupPadding)
            .frame(height: WSTheme.groupHeight)
            .wsGlass(in: Capsule(), interactive: true, isDarkOverlay: isDarkOverlay)
        }
    }
}

/// Interactive icon+title segment button inside a floating glass mode bar.
struct WSModeSegmentButton: View {
    let id: String
    let icon: String
    let title: String
    let tooltipTitle: String
    var shortcut: String? = nil
    let isActive: Bool
    var tooltipState: WSTooltipBarState
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            tooltipState.hideImmediately()
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .font(.system(size: 13, weight: isActive ? .semibold : .regular))
            }
            .foregroundStyle(.white)
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(height: WSTheme.iconButtonSize)
            .background(
                isActive ? WSTheme.controlFillActive : (isHovered ? WSTheme.controlFill : .clear),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .wsTooltip(
            id: id,
            title: tooltipTitle,
            shortcut: shortcut,
            barState: tooltipState,
            direction: .up,
            isHoveredBinding: $isHovered
        )
        .animation(WSTheme.hoverAnimation, value: isHovered)
        .animation(WSTheme.hoverAnimation, value: isActive)
    }
}

/// Custom pill segmented control used inside floating glass strips (outer 30, segment 26, padH 12, font 12.5).
struct WSSegmentedControl<Option: Identifiable & Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    var showTrack: Bool = true
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredOption: Option?

    var body: some View {
        HStack(spacing: showTrack ? 0 : 2) {
            ForEach(options) { opt in
                let active = (selection == opt)
                let hovered = (hoveredOption == opt)
                Button {
                    selection = opt
                } label: {
                    Text(label(opt))
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.primary : Color.primary.opacity(hovered ? 0.96 : 0.84))
                        .padding(.horizontal, 12)
                        .frame(height: showTrack ? WSTheme.segmentInnerHeight : WSTheme.segmentOuterHeight)
                        .background(segmentBackground(active: active, hovered: hovered))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .overlay {
                    WSHoverTracker { isOver in
                        if isOver {
                            hoveredOption = opt
                        } else if hoveredOption == opt {
                            hoveredOption = nil
                        }
                    }
                }
            }
        }
        .padding(showTrack ? 2 : 0)
        .frame(height: WSTheme.segmentOuterHeight)
        .background(showTrack ? WSTheme.controlFill : Color.clear, in: Capsule())
        .animation(WSTheme.hoverAnimation, value: selection)
        .animation(WSTheme.hoverAnimation, value: hoveredOption)
    }

    @ViewBuilder
    private func segmentBackground(active: Bool, hovered: Bool) -> some View {
        if active {
            if colorScheme == .light {
                Capsule()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
            } else {
                Capsule()
                    .fill(WSTheme.controlFillActive)
            }
        } else if hovered {
            Capsule()
                .fill(WSTheme.controlFill)
        }
    }
}

/// Toggle chip button inside property strips (dark overlay) and Settings forms (adaptive light/dark).
struct WSChipButton: View {
    let title: String
    var count: Int? = nil
    var showCheckmark: Bool = false
    var isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if showCheckmark && isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(WSTheme.accentText)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .opacity(0.84)
                }
            }
            .foregroundStyle(chipForeground)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(chipBackground, in: Capsule())
            .overlay {
                if showCheckmark {
                    Capsule()
                        .stroke(chipBorder, lineWidth: 0.75)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .overlay {
            WSHoverTracker { isHovered = $0 }
        }
        .animation(WSTheme.hoverAnimation, value: isHovered)
        .animation(WSTheme.hoverAnimation, value: isSelected)
    }

    private var chipForeground: Color {
        if showCheckmark {
            if isSelected { return Color.primary }
            return isHovered ? Color.primary : Color.secondary
        }
        return isSelected ? Color.primary : Color.primary.opacity(isHovered ? 0.98 : 0.88)
    }

    private var chipBackground: Color {
        if showCheckmark {
            if isSelected {
                let base = colorScheme == .dark ? 0.28 : 0.14
                return WSTheme.accentFill.opacity(isHovered ? base + 0.08 : base)
            }
            return isHovered ? WSTheme.controlFillActive : WSTheme.controlFill
        }
        if isSelected {
            return isHovered ? Color.white.opacity(0.28) : WSTheme.controlFillActive
        }
        return isHovered ? Color.white.opacity(0.18) : Color.white.opacity(0.11)
    }

    private var chipBorder: Color {
        if isSelected {
            return WSTheme.accentFill.opacity(colorScheme == .dark ? 0.65 : 0.45)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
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

    @State private var isHovered = false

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
                                .stroke(Color.white.opacity(isHovered ? 0.65 : 0.34), lineWidth: 1)
                        }
                    }
                    .scaleEffect((!isSelected && isHovered) ? 1.12 : 1.0)
            }
            .frame(width: WSTheme.swatchButtonSize, height: WSTheme.swatchButtonSize)
            .contentShape(Circle())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .wsTooltip(
            id: id,
            title: color.localizedName,
            barState: tooltipState,
            direction: tooltipDirection,
            isHoveredBinding: $isHovered
        )
        .animation(WSTheme.hoverAnimation, value: isHovered)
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
                .brightness((isPrimary && isHovered && !isDisabled) ? 0.08 : 0)
                .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .disabled(isDisabled)
        .overlay {
            WSHoverTracker { isHovered = $0 }
        }
        .animation(WSTheme.hoverAnimation, value: isHovered)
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
