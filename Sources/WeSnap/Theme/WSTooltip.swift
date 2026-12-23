import AppKit
import Observation
import SwiftUI

enum WSTooltipDirection {
    case up
    case down
}

enum WSTooltipEdge {
    case leading
    case center
    case trailing
}

/// Shared tooltip arming state for a single toolbar or strip (01-foundation.md):
/// - First hover waits 0.35s before appearing.
/// - Moving to another button inside the same bar switches immediately.
/// - Leaving the bar resets the 0.35s timer after 0.15s.
/// - Pressing any button hides the tooltip immediately.
@MainActor
@Observable
final class WSTooltipBarState {
    var activeID: String?
    private var isArmed: Bool = false
    private var armTask: Task<Void, Never>?
    private var disarmTask: Task<Void, Never>?

    func hoverEntered(id: String) {
        disarmTask?.cancel()
        disarmTask = nil
        if isArmed {
            armTask?.cancel()
            activeID = id
        } else {
            armTask?.cancel()
            armTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self else { return }
                self.isArmed = true
                self.activeID = id
            }
        }
    }

    func hoverExited(id: String) {
        armTask?.cancel()
        armTask = nil
        if activeID == id {
            activeID = nil
        }
        disarmTask?.cancel()
        disarmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.activeID == nil {
                self.isArmed = false
            }
        }
    }

    func focusChanged(id: String, focused: Bool) {
        if focused {
            disarmTask?.cancel()
            armTask?.cancel()
            activeID = id
        } else if activeID == id {
            activeID = nil
        }
    }

    func hideImmediately() {
        armTask?.cancel()
        armTask = nil
        disarmTask?.cancel()
        disarmTask = nil
        activeID = nil
        isArmed = false
    }
}

/// Transparent `NSTrackingArea` view with `.activeAlways` so hover detection works reliably
/// on high-level non-key floating panels (capture, long screenshot, pins).
struct WSHoverTracker: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> WSHoverTrackingNSView {
        let view = WSHoverTrackingNSView()
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: WSHoverTrackingNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
    }
}

final class WSHoverTrackingNSView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingAreaRef: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Never intercept clicks; tracking areas still deliver mouseEntered/mouseExited.
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

struct WSTooltipBubble: View {
    let title: String
    let shortcut: String?

    var body: some View {
        HStack(spacing: 7) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.white)
            if let shortcut, !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.66))
            }
        }
        .fixedSize()
        .padding(.vertical, 5)
        .padding(.horizontal, 10)
        .background(
            Capsule()
                .fill(Color(red: 24 / 255.0, green: 26 / 255.0, blue: 30 / 255.0).opacity(0.88))
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.20), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.22), radius: 5, y: 3)
        .allowsHitTesting(false)
    }
}

extension View {
    /// Attaches a custom floating tooltip positioned outside the view.
    func wsTooltip(
        id: String,
        title: String,
        shortcut: String? = nil,
        barState: WSTooltipBarState,
        direction: WSTooltipDirection = .up,
        edge: WSTooltipEdge = .center,
        verticalOffset: CGFloat = 37,
        isHoveredBinding: Binding<Bool>? = nil
    ) -> some View {
        modifier(
            WSTooltipModifier(
                id: id,
                title: title,
                shortcut: shortcut,
                barState: barState,
                direction: direction,
                edge: edge,
                verticalOffset: verticalOffset,
                isHoveredBinding: isHoveredBinding
            )
        )
    }
}

private struct WSTooltipModifier: ViewModifier {
    let id: String
    let title: String
    let shortcut: String?
    var barState: WSTooltipBarState
    let direction: WSTooltipDirection
    let edge: WSTooltipEdge
    let verticalOffset: CGFloat
    let isHoveredBinding: Binding<Bool>?

    private var horizontalAlignment: HorizontalAlignment {
        switch edge {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private var anchorAlignment: Alignment {
        switch (direction, edge) {
        case (.up, .leading): return .topLeading
        case (.up, .center): return .top
        case (.up, .trailing): return .topTrailing
        case (.down, .leading): return .bottomLeading
        case (.down, .center): return .bottom
        case (.down, .trailing): return .bottomTrailing
        }
    }

    func body(content: Content) -> some View {
        let visible = (barState.activeID == id)
        content
            .accessibilityLabel(Text(title))
            .overlay {
                WSHoverTracker { hovered in
                    isHoveredBinding?.wrappedValue = hovered
                    if hovered {
                        barState.hoverEntered(id: id)
                    } else {
                        barState.hoverExited(id: id)
                    }
                }
            }
            .overlay(alignment: anchorAlignment) {
                if visible {
                    WSTooltipBubble(title: title, shortcut: shortcut)
                        .fixedSize()
                        .offset(y: direction == .up ? -verticalOffset : verticalOffset)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                        .zIndex(50)
                }
            }
            .animation(.easeOut(duration: 0.12), value: visible)
    }
}
