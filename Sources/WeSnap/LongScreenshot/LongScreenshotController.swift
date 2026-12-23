import AppKit
import CoreGraphics
import Observation
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import WeSnapCore

enum LongBannerKind: Equatable {
    case tooFast
    case reachedBottom
    case maxHeight

    var message: String {
        switch self {
        case .tooFast: return L10n.tr("long.warn.too_fast")
        case .reachedBottom: return L10n.tr("long.warn.reached_bottom")
        case .maxHeight: return L10n.tr("long.warn.max_height")
        }
    }

    var dotColor: Color {
        switch self {
        case .tooFast, .maxHeight: return WSTheme.longWarningOrange
        case .reachedBottom: return WSTheme.selectionGreen
        }
    }

    var isOrangeBorder: Bool {
        self == .tooFast
    }
}

@MainActor
@Observable
final class LongScreenshotState {
    var frameCount: Int = 0
    var totalWidthPx: Int = 0
    var totalHeightPx: Int = 0
    var viewportHeightPx: Int = 0
    var isCapturing: Bool = true
    var autoScrollEnabled: Bool = false
    var isTrimming: Bool = false
    var isWaitingAfterUndo: Bool = false
    var canUndo: Bool = false
    var banner: LongBannerKind?
    var showAccessibilityPopover: Bool = false

    var trimTopPx: Double = 0
    var trimBottomPx: Double = 0
    var previewImage: NSImage?
    var activeTrimEdge: TrimEdge?

    enum TrimEdge { case top, bottom }

    var effectiveHeightPx: Int {
        max(0, totalHeightPx - Int(trimTopPx.rounded()) - Int(trimBottomPx.rounded()))
    }

    var formattedDimensions: String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.locale = Locale(identifier: "en_US")
        let hStr = nf.string(from: NSNumber(value: effectiveHeightPx)) ?? "\(effectiveHeightPx)"
        return "\(totalWidthPx) × \(hStr)"
    }
}

/// Manages scrolling long-screenshot capture across three separate `.darkAqua` panels (03-long-capture.md):
/// 1) Fullscreen click-through scrim + corner brackets + centered status pill
/// 2) Floating control bar + optional Accessibility permission popover
/// 3) Floating downsampled live-preview + direct drag-to-trim handles
@MainActor
final class LongScreenshotController {
    private let display: CapturedDisplay
    private let captureRectDisplayLocal: CGRect
    private let appKitRegion: CGRect
    private let state = LongScreenshotState()
    private let stitcher = LongScreenshotStitcher()

    private let scrimPanel: NSPanel
    private let scrimView: LongScrimCanvasView
    private let controlPanel: KeyablePanel
    private let previewPanel: KeyablePanel

    private var captureTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    private var keyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var consecutiveIdleAutoScrollTicks = 0
    private var undoBaselineGray: [UInt8]?
    private let baselineProbeSize = 64

    var onFinish: (() -> Void)?
    var onSuccessFeedback: (() -> Void)?
    var onPinImage: ((CGImage, CGRect, Bool) -> Void)?

    init(display: CapturedDisplay, selectionRectInDisplayPoints: CGRect) {
        self.display = display
        self.captureRectDisplayLocal = selectionRectInDisplayPoints
        self.state.totalWidthPx = Int((selectionRectInDisplayPoints.width * display.scaleFactor).rounded())
        self.state.viewportHeightPx = Int((selectionRectInDisplayPoints.height * display.scaleFactor).rounded())
        self.state.totalHeightPx = self.state.viewportHeightPx

        let sf = display.screenFrame
        let region = CGRect(
            x: sf.minX + selectionRectInDisplayPoints.minX,
            y: sf.maxY - selectionRectInDisplayPoints.maxY,
            width: selectionRectInDisplayPoints.width,
            height: selectionRectInDisplayPoints.height
        )
        self.appKitRegion = region
        let darkAppearance = NSAppearance(named: .darkAqua)

        // 1. Fullscreen click-through scrim + corner brackets + status pill
        let sp = NSPanel(
            contentRect: sf,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        sp.level = .floating
        sp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sp.backgroundColor = .clear
        sp.isOpaque = false
        sp.hasShadow = false
        sp.ignoresMouseEvents = true
        sp.appearance = darkAppearance

        let sv = LongScrimCanvasView(
            frame: CGRect(origin: .zero, size: sf.size),
            cutoutRectTopLeft: selectionRectInDisplayPoints,
            scaleFactor: display.scaleFactor
        )
        sv.autoresizingMask = [.width, .height]
        let pillHost = NSHostingView(rootView: LongStatusPillOverlay(state: state, regionTopLeft: selectionRectInDisplayPoints))
        pillHost.frame = sv.bounds
        pillHost.autoresizingMask = [.width, .height]
        pillHost.wantsLayer = true
        pillHost.layer?.backgroundColor = NSColor.clear.cgColor
        sv.addSubview(pillHost)
        sp.contentView = sv
        self.scrimPanel = sp
        self.scrimView = sv

        // 2. Control bar panel (+ room above for 312×156 AX permission popover)
        let screen = NSScreen.screens.first(where: { $0.frame == sf }) ?? NSScreen.main
        let vf = screen?.visibleFrame ?? sf
        let minBarW: CGFloat = 460
        let barW = max(minBarW, region.width)
        let barH: CGFloat = 42
        let popoverHeadroom: CGFloat = 176
        let controlTotalH = barH + popoverHeadroom

        var barX: CGFloat
        if region.width >= minBarW {
            barX = region.minX
        } else {
            barX = region.maxX - barW
        }
        barX = min(max(barX, sf.minX + 12), max(sf.minX + 12, sf.maxX - barW - 12))

        // Below 18pt -> Above 18pt -> Inside bottom 12pt (03-long-capture.md)
        let barBottomY: CGFloat
        if region.minY - 18 - barH >= vf.minY + 8 {
            barBottomY = region.minY - 18 - barH
        } else if region.maxY + 18 + barH <= vf.maxY - 8 {
            barBottomY = region.maxY + 18
        } else {
            barBottomY = max(vf.minY + 12, region.minY + 12)
        }

        let cp = KeyablePanel(
            contentRect: CGRect(x: barX, y: barBottomY, width: barW, height: controlTotalH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        cp.level = .floating
        cp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        cp.backgroundColor = .clear
        cp.isOpaque = false
        cp.hasShadow = false
        cp.appearance = darkAppearance
        self.controlPanel = cp

        // 3. Preview panel (170pt thumb + 16pt handle overhang each side = 202pt width; 36pt size badge above)
        let thumbW: CGFloat = 170
        let sidePad: CGFloat = 16
        let previewPanelW = thumbW + sidePad * 2
        let badgeHeadroom: CGFloat = 38
        let maxThumbH = max(180, min(region.height, vf.height - badgeHeadroom - 24))
        let previewPanelH = maxThumbH + badgeHeadroom + 16

        let thumbLeftX: CGFloat
        if region.maxX + 26 + thumbW + 10 <= sf.maxX {
            thumbLeftX = region.maxX + 26
        } else if region.minX - 26 - thumbW >= sf.minX + 10 {
            thumbLeftX = region.minX - 26 - thumbW
        } else {
            thumbLeftX = region.maxX - thumbW - 12
        }
        let previewTopY = min(vf.maxY - 8, region.maxY + badgeHeadroom)
        let previewBottomY = max(vf.minY + 8, previewTopY - previewPanelH)

        let pp = KeyablePanel(
            contentRect: CGRect(x: thumbLeftX - sidePad, y: previewBottomY, width: previewPanelW, height: previewPanelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pp.level = .floating
        pp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pp.backgroundColor = .clear
        pp.isOpaque = false
        pp.hasShadow = false
        pp.appearance = darkAppearance
        self.previewPanel = pp
    }

    func start() {
        let controlView = LongControlBarView(
            state: state,
            onToggleAutoScroll: { [weak self] in self?.handleAutoScrollButton() },
            onUndo: { [weak self] in self?.undoLastSection() },
            onToggleTrim: { [weak self] in self?.toggleTrimming() },
            onPin: { [weak self] in self?.finishPin() },
            onSave: { [weak self] in self?.finishSave() },
            onCancel: { [weak self] in self?.stopAndClose() },
            onDone: { [weak self] in self?.finishCopy() },
            onManualScrollChoice: { [weak self] in self?.dismissAccessibilityPopover() },
            onOpenAccessibilitySettings: { [weak self] in self?.openAccessibilityPermissionSettings() }
        )
        let controlHost = NSHostingView(rootView: controlView)
        controlHost.wantsLayer = true
        controlHost.layer?.backgroundColor = NSColor.clear.cgColor
        controlPanel.contentView = controlHost

        let maxThumbH = max(180, previewPanel.frame.height - 54)
        let previewView = LongPreviewPanelView(
            state: state,
            scaleFactor: display.scaleFactor,
            maxThumbHeight: maxThumbH,
            onBeginTrimDrag: { [weak self] in
                if self?.state.banner == .reachedBottom {
                    self?.clearBanner()
                }
            }
        )
        let previewHost = NSHostingView(rootView: previewView)
        previewHost.wantsLayer = true
        previewHost.layer?.backgroundColor = NSColor.clear.cgColor
        previewPanel.contentView = previewHost

        scrimPanel.orderFrontRegardless()
        previewPanel.orderFrontRegardless()
        controlPanel.makeKeyAndOrderFront(nil)
        installKeyMonitor()

        let dispID = display.displayID
        let srcRect = captureRectDisplayLocal
        let scale = display.scaleFactor

        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }

                // If paused after Undo, watch until the viewport frame changes meaningfully before resuming.
                if self.state.isWaitingAfterUndo {
                    if let cg = try? await ScreenCaptureService.captureRegion(
                        displayID: dispID,
                        sourceRectInDisplayPoints: srcRect,
                        scaleFactor: scale,
                        excludingOwnPID: true
                    ) {
                        if self.hasFrameChangedSignificantly(cg) {
                            self.undoBaselineGray = nil
                            self.state.isWaitingAfterUndo = false
                            self.state.isCapturing = true
                            let step = self.stitcher.append(frame: cg)
                            self.handleStitchStep(step)
                        }
                    }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }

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
                            self.state.showAccessibilityPopover = true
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
            state.totalWidthPx = stitcher.width > 0 ? stitcher.width : state.totalWidthPx
            state.totalHeightPx = step.totalHeight
            state.canUndo = stitcher.canUndo
            if state.banner == .tooFast {
                clearBanner()
            }
            scrimView.setWarningBorder(false)
            refreshDownsampledPreview()

        case .scrollTooFast:
            consecutiveIdleAutoScrollTicks = 0
            state.autoScrollEnabled = false
            showBanner(.tooFast, autoHideAfter: nil)
            scrimView.setWarningBorder(true)

        case .noChange:
            if state.autoScrollEnabled {
                consecutiveIdleAutoScrollTicks += 1
                if consecutiveIdleAutoScrollTicks >= 6 {
                    // Reached bottom: stop auto-scroll & capture, show green banner, auto-enter trim (03-long-capture.md).
                    state.autoScrollEnabled = false
                    state.isCapturing = false
                    state.isTrimming = true
                    scrimView.setWarningBorder(false)
                    showBanner(.reachedBottom, autoHideAfter: 2.0)
                }
            }

        case .maxHeightReached:
            state.autoScrollEnabled = false
            state.isCapturing = false
            scrimView.setWarningBorder(false)
            showBanner(.maxHeight, autoHideAfter: 2.0)

        case .invalidFrame:
            break
        }
    }

    private func showBanner(_ kind: LongBannerKind, autoHideAfter seconds: TimeInterval?) {
        bannerDismissTask?.cancel()
        state.banner = kind
        if let seconds {
            bannerDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                if self?.state.banner == kind {
                    self?.state.banner = nil
                }
            }
        }
    }

    private func clearBanner() {
        bannerDismissTask?.cancel()
        state.banner = nil
    }

    private func handleAutoScrollButton() {
        if state.autoScrollEnabled {
            state.autoScrollEnabled = false
            // Stay in manual capture mode
            state.isCapturing = !state.isTrimming && !state.isWaitingAfterUndo
            return
        }

        if !ScreenCaptureService.hasAccessibilityPermission() {
            state.showAccessibilityPopover = true
            return
        }

        if WeSnapSettings.shared.hasRequestedAccessibilityPermission {
            WeSnapSettings.shared.hasRequestedAccessibilityPermission = false
        }
        state.showAccessibilityPopover = false
        state.isTrimming = false
        state.isWaitingAfterUndo = false
        undoBaselineGray = nil
        state.autoScrollEnabled = true
        state.isCapturing = true
        consecutiveIdleAutoScrollTicks = 0
        if state.banner == .tooFast {
            clearBanner()
        }
        scrimView.setWarningBorder(false)
    }

    private func dismissAccessibilityPopover() {
        state.showAccessibilityPopover = false
        if !state.isTrimming && !state.isWaitingAfterUndo {
            state.isCapturing = true
        }
    }

    private func openAccessibilityPermissionSettings() {
        // Stop capture first so System Settings window is never stitched into the long capture (03-long-capture.md).
        state.isCapturing = false
        state.autoScrollEnabled = false
        state.showAccessibilityPopover = false
        let settings = WeSnapSettings.shared
        if !settings.hasRequestedAccessibilityPermission {
            settings.hasRequestedAccessibilityPermission = true
            ScreenCaptureService.requestAccessibilityPermission()
        } else {
            ScreenCaptureService.openAccessibilitySettings()
        }
    }

    private func toggleTrimming() {
        state.isTrimming.toggle()
        if state.isTrimming {
            state.autoScrollEnabled = false
            state.isCapturing = false
            state.isWaitingAfterUndo = false
            scrimView.setWarningBorder(false)
        } else {
            // Leaving trim resumes manual scrolling capture while keeping existing trims (03-long-capture.md).
            state.isCapturing = true
        }
    }

    private func undoLastSection() {
        guard stitcher.canUndo else { return }
        state.autoScrollEnabled = false
        state.isCapturing = false
        state.isTrimming = false
        scrimView.setWarningBorder(false)
        clearBanner()

        if stitcher.undoLastStep() {
            state.frameCount = stitcher.frameCount
            state.totalHeightPx = stitcher.height
            state.canUndo = stitcher.canUndo
            let maxTrim = Double(max(0, stitcher.height / 2))
            state.trimTopPx = min(state.trimTopPx, maxTrim)
            state.trimBottomPx = min(state.trimBottomPx, maxTrim)
            refreshDownsampledPreview()

            // Snapshot current viewport so polling waits until user scrolls again before resuming capture.
            state.isWaitingAfterUndo = true
            let dispID = display.displayID
            let srcRect = captureRectDisplayLocal
            let scale = display.scaleFactor
            let probe = baselineProbeSize
            Task { @MainActor [weak self] in
                if let cg = try? await ScreenCaptureService.captureRegion(
                    displayID: dispID,
                    sourceRectInDisplayPoints: srcRect,
                    scaleFactor: scale,
                    excludingOwnPID: true
                ) {
                    self?.undoBaselineGray = ImageUtils.renderGray(cgImage: cg, width: probe, height: probe)
                }
            }
        }
    }

    private func hasFrameChangedSignificantly(_ frame: CGImage) -> Bool {
        guard let baseline = undoBaselineGray,
              let cur = ImageUtils.renderGray(cgImage: frame, width: baselineProbeSize, height: baselineProbeSize),
              cur.count == baseline.count else {
            return false
        }
        var diffSum = 0
        for i in 0..<cur.count {
            diffSum += abs(Int(cur[i]) - Int(baseline[i]))
        }
        let mad = Double(diffSum) / Double(cur.count)
        return mad > 6.0
    }

    /// Generates a lightweight 340px-wide preview image so long stitches stay fast (03-long-capture.md).
    private func refreshDownsampledPreview() {
        guard let full = stitcher.makeImage(trimTopPx: 0, trimBottomPx: 0) else { return }
        let targetW = min(340, full.width)
        let scale = Double(targetW) / Double(max(1, full.width))
        let targetH = max(1, Int((Double(full.height) * scale).rounded()))

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        ctx.interpolationQuality = .medium
        ctx.draw(full, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        if let downsampled = ctx.makeImage() {
            state.previewImage = NSImage(cgImage: downsampled, size: NSSize(width: targetW, height: targetH))
        }
    }

    private func makeFinalTrimmedImage() -> CGImage? {
        stitcher.makeImage(
            trimTopPx: Int(state.trimTopPx.rounded()),
            trimBottomPx: Int(state.trimBottomPx.rounded())
        )
    }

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
                if self.state.showAccessibilityPopover {
                    self.dismissAccessibilityPopover()
                    return nil
                }
                self.stopAndClose()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return
                self.finishCopy()
                return nil
            }
            if event.keyCode == 49 && flags.isEmpty { // Space
                self.handleAutoScrollButton()
                return nil
            }
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "z":
                    self.undoLastSection()
                    return nil
                case "s":
                    self.finishSave()
                    return nil
                default:
                    break
                }
            }
            if flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "p" {
                self.finishPin()
                return nil
            }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags.isEmpty else { return }
                if event.keyCode == 53 { // Esc
                    if self.state.showAccessibilityPopover {
                        self.dismissAccessibilityPopover()
                    } else {
                        self.stopAndClose()
                    }
                } else if event.keyCode == 36 || event.keyCode == 76 { // Return
                    self.finishCopy()
                }
            }
        }
    }

    private func finishCopy() {
        if let img = makeFinalTrimmedImage() {
            ImageUtils.copyToPasteboard(img)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
            onSuccessFeedback?()
        }
        stopAndClose()
    }

    private func finishPin() {
        let img = makeFinalTrimmedImage()
        let sf = display.screenFrame
        let pinW = min(captureRectDisplayLocal.width, 460)
        let pinH = img.map { min(680, pinW * CGFloat($0.height) / max(1, CGFloat($0.width))) } ?? 400
        let frame = CGRect(x: sf.midX - pinW / 2, y: sf.midY - pinH / 2, width: pinW, height: pinH)
        stopAndClose()
        if let img {
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
            onPinImage?(img, frame, false)
        }
    }

    private func finishSave() {
        state.isCapturing = false
        state.autoScrollEnabled = false
        guard let img = makeFinalTrimmedImage() else { stopAndClose(); return }
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if (try? settings.quickSave(img, prefix: "WeSnap_Long")) != nil {
                CaptureHistoryStore.shared.recordAsync(image: img, kind: .longScreenshot)
                onSuccessFeedback?()
            }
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
            onSuccessFeedback?()
        }
        stopAndClose()
    }

    func stopAndClose() {
        captureTask?.cancel()
        captureTask = nil
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        if let gm = globalKeyMonitor {
            NSEvent.removeMonitor(gm)
            globalKeyMonitor = nil
        }
        scrimPanel.orderOut(nil)
        controlPanel.orderOut(nil)
        previewPanel.orderOut(nil)
        onFinish?()
    }
}

// MARK: - Panel 1: Click-Through Scrim + Corner Brackets + Status Pill

private final class LongScrimCanvasView: NSView {
    private let cutout: CGRect
    private let scaleFactor: CGFloat
    private var isWarning = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    init(frame: CGRect, cutoutRectTopLeft: CGRect, scaleFactor: CGFloat) {
        self.cutout = cutoutRectTopLeft
        self.scaleFactor = scaleFactor
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func setWarningBorder(_ warning: Bool) {
        guard isWarning != warning else { return }
        isWarning = warning
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Dimming scrim rgba(9,12,16,0.22) with cutout
        ctx.saveGState()
        ctx.setFillColor(WSTheme.longScrimNS.cgColor)
        let scrim = CGMutablePath()
        scrim.addRect(bounds)
        scrim.addRect(cutout)
        ctx.addPath(scrim)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 1px white 85% hairline
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.0 / max(1, scaleFactor))
        ctx.stroke(cutout)
        ctx.restoreGState()

        // Four corner brackets (no edge midpoint handles)
        let tone = isWarning ? WSTheme.longWarningOrangeNS : WSTheme.selectionGreenNS
        let out = cutout.insetBy(dx: -3, dy: -3)
        let R: CGFloat = 3
        let L = min(13, max(4, min(cutout.width, cutout.height) / 3 - R))
        let p = CGMutablePath()

        p.move(to: CGPoint(x: out.minX, y: out.minY + R + L))
        p.addLine(to: CGPoint(x: out.minX, y: out.minY + R))
        p.addArc(center: CGPoint(x: out.minX + R, y: out.minY + R), radius: R, startAngle: .pi, endAngle: -.pi / 2, clockwise: false)
        p.addLine(to: CGPoint(x: out.minX + R + L, y: out.minY))

        p.move(to: CGPoint(x: out.maxX - R - L, y: out.minY))
        p.addLine(to: CGPoint(x: out.maxX - R, y: out.minY))
        p.addArc(center: CGPoint(x: out.maxX - R, y: out.minY + R), radius: R, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: out.maxX, y: out.minY + R + L))

        p.move(to: CGPoint(x: out.maxX, y: out.maxY - R - L))
        p.addLine(to: CGPoint(x: out.maxX, y: out.maxY - R))
        p.addArc(center: CGPoint(x: out.maxX - R, y: out.maxY - R), radius: R, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        p.addLine(to: CGPoint(x: out.maxX - R - L, y: out.maxY))

        p.move(to: CGPoint(x: out.minX + R + L, y: out.maxY))
        p.addLine(to: CGPoint(x: out.minX + R, y: out.maxY))
        p.addArc(center: CGPoint(x: out.minX + R, y: out.maxY - R), radius: R, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        p.addLine(to: CGPoint(x: out.minX, y: out.maxY - R - L))

        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 1.5, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.setStrokeColor(tone.cgColor)
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.addPath(p)
        ctx.strokePath()
        ctx.restoreGState()
    }
}

private struct LongStatusPillOverlay: View {
    @Bindable var state: LongScreenshotState
    let regionTopLeft: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let banner = state.banner {
                HStack(spacing: 8) {
                    Circle()
                        .fill(banner.dotColor)
                        .frame(width: 10, height: 10)
                    Text(banner.message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.leading, 11)
                .padding(.trailing, 15)
                .frame(height: 34)
                .wsGlass(in: Capsule(), isDarkOverlay: true)
                .frame(width: regionTopLeft.width, alignment: .center)
                .offset(x: regionTopLeft.minX, y: regionTopLeft.minY + 20)
                .transition(WSTheme.popTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(WSTheme.springAnimation, value: state.banner)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, L10n.currentLocale)
    }
}

// MARK: - Panel 2: Control Bar + Accessibility Popover

private struct LongControlBarView: View {
    @Bindable var state: LongScreenshotState
    let onToggleAutoScroll: () -> Void
    let onUndo: () -> Void
    let onToggleTrim: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void
    let onManualScrollChoice: () -> Void
    let onOpenAccessibilitySettings: () -> Void

    @State private var tooltipState = WSTooltipBarState()
    @State private var isAutoScrollHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)

            if state.showAccessibilityPopover {
                accessibilityPopover
                    .transition(WSTheme.popTransition)
            }

            WSGlassContainer(spacing: WSTheme.groupSpacing) {
                HStack(spacing: WSTheme.groupSpacing) {
                    // Left: Auto-Scroll / Pause
                    WSGlassGroup(spacing: 0) {
                        let label = L10n.tr(state.autoScrollEnabled ? "long.pause" : "long.auto_scroll")
                        Button {
                            tooltipState.hideImmediately()
                            onToggleAutoScroll()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: state.autoScrollEnabled ? "pause.fill" : "play.fill")
                                    .font(.system(size: 13.5, weight: .semibold))
                                Text(label)
                                    .font(.system(size: 13, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.leading, 11)
                            .padding(.trailing, 16)
                            .frame(height: WSTheme.iconButtonSize)
                            .background(
                                state.autoScrollEnabled
                                    ? WSTheme.controlFillActive
                                    : (isAutoScrollHovered ? WSTheme.controlFill : .clear),
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(WSScalePressButtonStyle())
                        .wsTooltip(
                            id: "long.auto",
                            title: label,
                            shortcut: "Space",
                            barState: tooltipState,
                            direction: .up,
                            edge: .leading,
                            isHoveredBinding: $isAutoScrollHovered
                        )
                        .animation(WSTheme.hoverAnimation, value: isAutoScrollHovered)
                    }

                    Spacer(minLength: 8)

                    // Right: Undo + Trim
                    WSGlassGroup {
                        WSIconButton(
                            id: "long.undo",
                            systemImage: "arrow.uturn.backward",
                            title: L10n.tr("long.undo"),
                            shortcut: "⌘Z",
                            isDisabled: !state.canUndo,
                            tooltipState: tooltipState,
                            action: onUndo
                        )
                        WSIconButton(
                            id: "long.trim",
                            systemImage: "crop",
                            title: L10n.tr("long.trim"),
                            isSelected: state.isTrimming,
                            tooltipState: tooltipState,
                            action: onToggleTrim
                        )
                    }

                    // Pin + Save
                    WSGlassGroup {
                        WSIconButton(
                            id: "long.pin",
                            systemImage: "pin",
                            title: L10n.tr("toolbar.tooltip.pin"),
                            shortcut: "P",
                            tooltipState: tooltipState,
                            action: onPin
                        )
                        WSIconButton(
                            id: "long.save",
                            systemImage: "square.and.arrow.down",
                            title: L10n.tr("toolbar.tooltip.save"),
                            shortcut: "⌘S",
                            tooltipState: tooltipState,
                            action: onSave
                        )
                    }

                    // Cancel
                    WSGlassGroup(isCircle: true) {
                        WSIconButton(
                            id: "long.cancel",
                            systemImage: "xmark",
                            title: L10n.tr("toolbar.tooltip.cancel"),
                            shortcut: "esc",
                            tooltipState: tooltipState,
                            action: onCancel
                        )
                    }

                    // Done
                    WSDoneButton(
                        id: "long.done",
                        title: L10n.tr("toolbar.tooltip.copy"),
                        shortcut: "↩",
                        tooltipState: tooltipState,
                        tooltipEdge: .trailing,
                        action: onDone
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(WSTheme.springAnimation, value: state.showAccessibilityPopover)
        .environment(\.colorScheme, .dark)
        .environment(\.controlActiveState, .active)
        .environment(\.locale, L10n.currentLocale)
    }

    private var accessibilityPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("long.ax.title"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
            Text(L10n.tr("long.ax.message"))
                .font(.system(size: 13))
                .foregroundStyle(Color.white.opacity(0.68))
            HStack(spacing: 8) {
                Spacer()
                WSPillButton(title: L10n.tr("long.ax.manual"), isPrimary: false, action: onManualScrollChoice)
                WSPillButton(title: L10n.tr("prefs.permissions.open_settings"), isPrimary: true, action: onOpenAccessibilitySettings)
            }
        }
        .padding(16)
        .frame(width: 312, alignment: .leading)
        .wsGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), isDarkOverlay: true)
    }
}

// MARK: - Panel 3: Downsampled Live Preview & Direct Drag-to-Trim

private struct LongPreviewPanelView: View {
    @Bindable var state: LongScreenshotState
    let scaleFactor: CGFloat
    let maxThumbHeight: CGFloat
    let onBeginTrimDrag: () -> Void

    private let thumbWidth: CGFloat = 170
    @State private var dragStartTrimPx: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Size badge (height 26, centered above thumbnail)
            Text(state.formattedDimensions)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .wsGlass(in: Capsule(), isDarkOverlay: true)
                .frame(width: thumbWidth + 20, alignment: .center)
                .padding(.horizontal, 16)

            // Scrollable thumbnail + live viewport box or interactive trim handles
            ScrollViewReader { proxy in
                let totalW = max(1, CGFloat(state.totalWidthPx))
                let totalH = max(1, CGFloat(state.totalHeightPx))
                let naturalH = max(60, thumbWidth * (totalH / totalW))
                let fitInTrim = state.isTrimming && (totalH / totalW <= 5.0)
                let effectiveH = fitInTrim ? min(naturalH, max(120, maxThumbHeight - 24)) : naturalH
                let overflowsTop = !state.isTrimming && effectiveH > maxThumbHeight

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        previewContent(displayH: effectiveH)
                        Color.clear
                            .frame(height: 1)
                            .id("previewBottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
                .frame(maxHeight: maxThumbHeight + 28)
                .mask(
                    LinearGradient(
                        stops: overflowsTop
                            ? [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.06),
                                .init(color: .black, location: 1.0),
                            ]
                            : [
                                .init(color: .black, location: 0.0),
                                .init(color: .black, location: 1.0),
                            ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onChange(of: state.totalHeightPx) { _, _ in
                    if !state.isTrimming {
                        proxy.scrollTo("previewBottom", anchor: .bottom)
                    }
                }
                .onChange(of: state.frameCount) { _, _ in
                    if !state.isTrimming {
                        proxy.scrollTo("previewBottom", anchor: .bottom)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .environment(\.controlActiveState, .active)
        .environment(\.locale, L10n.currentLocale)
    }

    private func previewContent(displayH: CGFloat) -> some View {
        let totalH = max(1, CGFloat(state.totalHeightPx))
        let pxPerPt = totalH / displayH
        let viewportH = min(displayH, CGFloat(state.viewportHeightPx) / pxPerPt)
        let cutTopPt = CGFloat(state.trimTopPx) / pxPerPt
        let cutBottomPt = CGFloat(state.trimBottomPx) / pxPerPt
        let minRemainingPx = min(Double(state.totalHeightPx), Double(200 * scaleFactor))

        return ZStack(alignment: .top) {
            // Thumbnail card
            ZStack(alignment: .top) {
                if let img = state.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: thumbWidth, height: displayH)
                } else {
                    Color.white.opacity(0.12)
                        .frame(width: thumbWidth, height: displayH)
                }

                // Trimmed dim overlays (62% dark)
                if state.isTrimming {
                    VStack(spacing: 0) {
                        Color(red: 9 / 255.0, green: 12 / 255.0, blue: 16 / 255.0).opacity(0.62)
                            .frame(height: max(0, cutTopPt))
                        Spacer(minLength: 0)
                        Color(red: 9 / 255.0, green: 12 / 255.0, blue: 16 / 255.0).opacity(0.62)
                            .frame(height: max(0, cutBottomPt))
                    }
                    .frame(width: thumbWidth, height: displayH)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: thumbWidth, height: displayH)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.black.opacity(0.45), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.32), radius: 12, y: 6)

            // Live capturing viewport indicator (2.5pt green box, 4pt wider each side)
            if !state.isTrimming && state.banner != .tooFast {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(WSTheme.selectionGreen, lineWidth: 2.5)
                    .frame(width: thumbWidth + 8, height: viewportH)
                    .offset(y: max(0, displayH - viewportH))
                    .allowsHitTesting(false)
            }

            // Interactive top & bottom trim handles (4pt green line overhanging 10pt each side + white grip)
            if state.isTrimming {
                trimHandle(accessibilityLabel: L10n.tr("long.trim.top"))
                    .offset(y: cutTopPt - 11)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if dragStartTrimPx == nil {
                                    dragStartTrimPx = state.trimTopPx
                                    onBeginTrimDrag()
                                }
                                let deltaPx = Double(value.translation.height * pxPerPt)
                                let maxTop = max(0, Double(state.totalHeightPx) - state.trimBottomPx - minRemainingPx)
                                state.trimTopPx = min(max(0, (dragStartTrimPx ?? 0) + deltaPx), maxTop)
                            }
                            .onEnded { _ in dragStartTrimPx = nil }
                    )

                trimHandle(accessibilityLabel: L10n.tr("long.trim.bottom"))
                    .offset(y: (displayH - cutBottomPt) - 11)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if dragStartTrimPx == nil {
                                    dragStartTrimPx = state.trimBottomPx
                                    onBeginTrimDrag()
                                }
                                let deltaPx = Double(-value.translation.height * pxPerPt)
                                let maxBottom = max(0, Double(state.totalHeightPx) - state.trimTopPx - minRemainingPx)
                                state.trimBottomPx = min(max(0, (dragStartTrimPx ?? 0) + deltaPx), maxBottom)
                            }
                            .onEnded { _ in dragStartTrimPx = nil }
                    )
            }
        }
        .frame(width: thumbWidth + 20, height: displayH)
    }

    private func trimHandle(accessibilityLabel: String) -> some View {
        ZStack {
            Capsule()
                .fill(WSTheme.selectionGreen)
                .frame(width: thumbWidth + 20, height: 4)
                .shadow(color: .black.opacity(0.35), radius: 1)
            Capsule()
                .fill(Color.white)
                .frame(width: 40, height: 12)
                .overlay(Capsule().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        }
        .frame(width: thumbWidth + 20, height: 22)
        .contentShape(Rectangle())
        .accessibilityLabel(Text(accessibilityLabel))
    }
}
