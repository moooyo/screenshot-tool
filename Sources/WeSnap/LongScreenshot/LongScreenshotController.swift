import AppKit
import SwiftUI
import Observation
import CoreGraphics
import UniformTypeIdentifiers
import WeSnapCore

@MainActor
@Observable
final class LongScreenshotState {
    var frameCount: Int = 0
    var totalHeight: Int = 0
    var lastAppendedRows: Int = 0
    var lastCorrelation: Float = 1.0
    var isCapturing: Bool = true
    var autoScrollEnabled: Bool = false
    var canUndo: Bool = false
    var warningBanner: String?
    var trimTopPx: Double = 0
    var trimBottomPx: Double = 0
    var showTrimControls: Bool = false
    var previewImage: NSImage?

    var effectiveHeight: Int {
        max(0, totalHeight - Int(trimTopPx.rounded()) - Int(trimBottomPx.rounded()))
    }
}

/// Manages scrolling long-screenshot capture:
/// 1) Click-through border indicator (green while healthy, amber if scrolling too fast).
/// 2) Floating SwiftUI live-preview panel with Auto-Scroll, Undo Last Frame,
///    Top/Bottom trim sliders, Copy / Pin / Save, and keyboard shortcuts (`Space`, `Enter`, `Esc`, `⌘Z`).
@MainActor
final class LongScreenshotController {
    private let display: CapturedDisplay
    private let captureRectDisplayLocal: CGRect
    private let state = LongScreenshotState()
    private let stitcher = LongScreenshotStitcher()

    private let borderPanel: NSPanel
    private let borderView: NSView
    private let previewPanel: KeyablePanel
    private var captureTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var consecutiveIdleAutoScrollTicks = 0

    var onFinish: (() -> Void)?
    var onPinImage: ((CGImage, CGRect) -> Void)?

    init(display: CapturedDisplay, selectionRectInDisplayPoints: CGRect) {
        self.display = display
        self.captureRectDisplayLocal = selectionRectInDisplayPoints

        let sf = display.screenFrame
        let appKitRegion = CGRect(
            x: sf.minX + selectionRectInDisplayPoints.minX,
            y: sf.maxY - selectionRectInDisplayPoints.maxY,
            width: selectionRectInDisplayPoints.width,
            height: selectionRectInDisplayPoints.height
        )

        let bp = NSPanel(
            contentRect: appKitRegion.insetBy(dx: -3, dy: -3),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bp.level = .floating
        bp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bp.backgroundColor = .clear
        bp.isOpaque = false
        bp.hasShadow = false
        bp.ignoresMouseEvents = true
        let bv = NSView(frame: CGRect(origin: .zero, size: bp.frame.size))
        bv.wantsLayer = true
        bv.layer?.borderColor = NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.95).cgColor
        bv.layer?.borderWidth = 2.5
        bv.layer?.cornerRadius = 4
        bp.contentView = bv
        self.borderPanel = bp
        self.borderView = bv

        let previewW: CGFloat = 264
        let previewH: CGFloat = min(620, max(380, appKitRegion.height))
        var px = appKitRegion.maxX + 14
        if px + previewW > sf.maxX - 10 {
            px = max(sf.minX + 10, appKitRegion.minX - previewW - 14)
        }
        let py = max(sf.minY + 10, min(sf.maxY - previewH - 10, appKitRegion.maxY - previewH))

        let pp = KeyablePanel(
            contentRect: CGRect(x: px, y: py, width: previewW, height: previewH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pp.level = .floating
        pp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pp.backgroundColor = .clear
        pp.isOpaque = false
        pp.hasShadow = true
        pp.isMovableByWindowBackground = true
        self.previewPanel = pp
    }

    func start() {
        let view = LongScreenshotPreviewView(
            state: state,
            onTogglePause: { [weak self] in self?.togglePause() },
            onToggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            onUndo: { [weak self] in self?.undoLastFrame() },
            onTrimChanged: { [weak self] in self?.refreshPreviewImage() },
            onCopy: { [weak self] in self?.finishCopy() },
            onPin: { [weak self] in self?.finishPin() },
            onSave: { [weak self] in self?.finishSave() },
            onCancel: { [weak self] in self?.stopAndClose() }
        )
        previewPanel.contentView = NSHostingView(rootView: view)
        borderPanel.orderFrontRegardless()
        previewPanel.makeKeyAndOrderFront(nil)
        installKeyMonitor()

        let dispID = display.displayID
        let srcRect = captureRectDisplayLocal
        let scale = display.scaleFactor

        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.state.isCapturing {
                    if let cg = try? await ScreenCaptureService.captureRegion(
                        displayID: dispID,
                        sourceRectInDisplayPoints: srcRect,
                        scaleFactor: scale,
                        excludingOwnPID: true
                    ) {
                        let step = self.stitcher.append(frame: cg)
                        self.handleStitchStep(step)
                    }

                    if self.state.autoScrollEnabled && self.state.isCapturing {
                        if ScreenCaptureService.hasAccessibilityPermission() {
                            self.sendSyntheticDownScroll()
                        } else {
                            self.state.autoScrollEnabled = false
                            self.state.isCapturing = false
                            self.state.warningBanner = L10n.tr("long.warn.accessibility_needed")
                            self.setBorderColor(warning: true)
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }

    private func handleStitchStep(_ step: StitchStepResult) {
        switch step.status {
        case .initial, .stitched:
            consecutiveIdleAutoScrollTicks = 0
            state.frameCount = stitcher.frameCount
            state.totalHeight = step.totalHeight
            state.lastAppendedRows = step.appendedRows
            state.lastCorrelation = step.correlation
            state.canUndo = stitcher.canUndo
            state.warningBanner = nil
            setBorderColor(warning: false)
            refreshPreviewImage()

        case .scrollTooFast:
            consecutiveIdleAutoScrollTicks = 0
            state.warningBanner = L10n.tr("long.warn.too_fast")
            setBorderColor(warning: true)

        case .noChange:
            if state.autoScrollEnabled {
                consecutiveIdleAutoScrollTicks += 1
                if consecutiveIdleAutoScrollTicks >= 6 {
                    state.autoScrollEnabled = false
                    state.isCapturing = false
                    state.warningBanner = L10n.tr("long.warn.reached_bottom")
                    setBorderColor(warning: true)
                }
            }

        case .maxHeightReached:
            state.autoScrollEnabled = false
            state.isCapturing = false
            state.warningBanner = L10n.tr("long.warn.max_height", stitcher.maxHeight)
            setBorderColor(warning: true)

        case .invalidFrame:
            break
        }
    }

    private func setBorderColor(warning: Bool) {
        let color = warning
            ? NSColor.systemOrange.withAlphaComponent(0.95)
            : NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.95)
        borderView.layer?.borderColor = color.cgColor
    }

    private func togglePause() {
        state.isCapturing.toggle()
        if !state.isCapturing {
            state.autoScrollEnabled = false
        }
        setBorderColor(warning: !state.isCapturing)
    }

    private func toggleAutoScroll() {
        if !state.autoScrollEnabled && !ScreenCaptureService.hasAccessibilityPermission() {
            // Pause live stitching before system permission UI appears so System Settings is never stitched in.
            state.isCapturing = false
            state.warningBanner = L10n.tr("long.warn.accessibility_needed")
            setBorderColor(warning: true)

            let settings = WeSnapSettings.shared
            if !settings.hasRequestedAccessibilityPermission {
                settings.hasRequestedAccessibilityPermission = true
                ScreenCaptureService.requestAccessibilityPermission()
            } else {
                ScreenCaptureService.openAccessibilitySettings()
            }
            return
        }

        if WeSnapSettings.shared.hasRequestedAccessibilityPermission {
            WeSnapSettings.shared.hasRequestedAccessibilityPermission = false
        }
        state.autoScrollEnabled.toggle()
        consecutiveIdleAutoScrollTicks = 0
        if state.autoScrollEnabled {
            state.isCapturing = true
            state.warningBanner = nil
            setBorderColor(warning: false)
        }
    }

    private func undoLastFrame() {
        // Pause live capture first so the polling loop does not immediately re-stitch the reverted viewport.
        state.isCapturing = false
        state.autoScrollEnabled = false
        setBorderColor(warning: true)
        if stitcher.undoLastStep() {
            state.frameCount = stitcher.frameCount
            state.totalHeight = stitcher.height
            state.canUndo = stitcher.canUndo
            state.trimTopPx = min(state.trimTopPx, Double(max(0, stitcher.height / 2)))
            state.trimBottomPx = min(state.trimBottomPx, Double(max(0, stitcher.height / 2)))
            state.warningBanner = L10n.tr("long.warn.undid_step")
            refreshPreviewImage()
        }
    }

    private func refreshPreviewImage() {
        if let img = makeTrimmedImage() {
            state.previewImage = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        }
    }

    private func makeTrimmedImage() -> CGImage? {
        stitcher.makeImage(
            trimTopPx: Int(state.trimTopPx.rounded()),
            trimBottomPx: Int(state.trimBottomPx.rounded())
        )
    }

    /// Sends a gentle synthetic scroll-wheel event at the center of the capture region.
    private func sendSyntheticDownScroll() {
        let centerCG = CGPoint(
            x: display.displayBounds.minX + captureRectDisplayLocal.midX,
            y: display.displayBounds.minY + captureRectDisplayLocal.midY
        )
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: centerCG, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        if let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -110, wheel2: 0, wheel3: 0) {
            scroll.location = centerCG
            scroll.post(tap: .cghidEventTap)
        }
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 { // Esc
                self.stopAndClose(); return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Enter
                self.finishCopy(); return nil
            }
            if event.keyCode == 49 && flags.isEmpty { // Space
                self.togglePause(); return nil
            }
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
                self.undoLastFrame(); return nil
            }
            return event
        }
    }

    private func finishCopy() {
        if let img = makeTrimmedImage() {
            ImageUtils.copyToPasteboard(img)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
        }
        stopAndClose()
    }

    private func finishPin() {
        let img = makeTrimmedImage()
        let sf = display.screenFrame
        let pinW = min(captureRectDisplayLocal.width, 460)
        let pinH = img.map { min(680, pinW * CGFloat($0.height) / max(1, CGFloat($0.width))) } ?? 400
        let frame = CGRect(x: sf.midX - pinW / 2, y: sf.midY - pinH / 2, width: pinW, height: pinH)
        stopAndClose()
        if let img {
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
            onPinImage?(img, frame)
        }
    }

    private func finishSave() {
        state.isCapturing = false
        state.autoScrollEnabled = false
        guard let img = makeTrimmedImage() else { stopAndClose(); return }
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            _ = try? settings.quickSave(img, prefix: "WeSnap_Long")
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
            stopAndClose()
            return
        }
        let sp = NSSavePanel()
        sp.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        sp.directoryURL = settings.defaultSaveDirectory
        sp.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap_Long")
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(img, to: url)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
        }
        stopAndClose()
    }

    func stopAndClose() {
        captureTask?.cancel()
        captureTask = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        borderPanel.orderOut(nil)
        previewPanel.orderOut(nil)
        onFinish?()
    }
}

private struct LongScreenshotPreviewView: View {
    @Bindable var state: LongScreenshotState
    let onTogglePause: () -> Void
    let onToggleAutoScroll: () -> Void
    let onUndo: () -> Void
    let onTrimChanged: () -> Void
    let onCopy: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.warningBanner != nil ? Color.orange : (state.isCapturing ? Color.green : Color.secondary))
                    .frame(width: 8, height: 8)
                Text(state.autoScrollEnabled
                     ? L10n.tr("long.status.auto_scrolling")
                     : (state.isCapturing ? L10n.tr("long.status.scroll_slowly") : L10n.tr("long.status.paused")))
                    .font(.caption.bold())
                Spacer()
                Text(L10n.tr("long.stats", state.effectiveHeight, state.frameCount))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let warn = state.warningBanner {
                Text(warn)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    if let img = state.previewImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .id("bottom")
                    } else {
                        Text(L10n.tr("long.capturing_first"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(height: 180)
                    }
                }
                .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: state.frameCount) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }

            // Secondary row: Auto-Scroll, Undo Last, Trim toggle
            HStack(spacing: 6) {
                Button(L10n.tr(state.autoScrollEnabled ? "long.button.stop_auto" : "long.button.auto_scroll"), action: onToggleAutoScroll)
                    .controlSize(.small)
                    .tint(state.autoScrollEnabled ? .orange : .blue)
                Button(L10n.tr("long.button.undo"), action: onUndo)
                    .controlSize(.small)
                    .disabled(!state.canUndo)
                Spacer()
                Button(L10n.tr(state.showTrimControls ? "long.button.hide_trim" : "long.button.trim")) {
                    state.showTrimControls.toggle()
                }
                .controlSize(.small)
            }

            // Optional Top / Bottom trim sliders
            if state.showTrimControls && state.totalHeight > 64 {
                let maxTrim = Double(max(16, state.totalHeight / 2 - 16))
                VStack(spacing: 4) {
                    HStack {
                        Text(L10n.tr("long.trim.top", Int(state.trimTopPx)))
                            .font(.caption2.monospacedDigit())
                            .frame(width: 72, alignment: .leading)
                        Slider(value: $state.trimTopPx, in: 0...maxTrim, step: 4)
                            .onChange(of: state.trimTopPx) { _, _ in onTrimChanged() }
                    }
                    HStack {
                        Text(L10n.tr("long.trim.bottom", Int(state.trimBottomPx)))
                            .font(.caption2.monospacedDigit())
                            .frame(width: 72, alignment: .leading)
                        Slider(value: $state.trimBottomPx, in: 0...maxTrim, step: 4)
                            .onChange(of: state.trimBottomPx) { _, _ in onTrimChanged() }
                    }
                }
                .padding(6)
                .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            // Primary action row
            HStack(spacing: 6) {
                Button(L10n.tr(state.isCapturing ? "long.button.pause" : "long.button.resume"), action: onTogglePause)
                    .controlSize(.small)
                    .help("Space")
                Button(L10n.tr("long.button.pin"), action: onPin)
                    .controlSize(.small)
                Button(L10n.tr("long.button.save"), action: onSave)
                    .controlSize(.small)
                Spacer(minLength: 0)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .controlSize(.small)
                .help("Esc")
                Button(L10n.tr("long.button.copy"), action: onCopy)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.03, green: 0.76, blue: 0.38))
                    .help("Enter")
            }
        }
        .padding(10)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.18), lineWidth: 1))
        .environment(\.locale, L10n.currentLocale)
    }
}
