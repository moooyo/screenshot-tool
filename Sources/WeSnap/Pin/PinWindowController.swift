import AppKit
import CoreGraphics
import CoreImage
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WeSnapCore

@MainActor
@Observable
final class PinBarModel {
    var privacyApplied: Bool = false
    var isRunningPrivacy: Bool = false
    var recognitionActive: Bool = false
    var isRunningRecognition: Bool = false
    var isVisible: Bool = false
}

/// Floating desktop Pin window (04-pins.md):
/// - 14pt rounded corners (or native transparent window corners when snapped from a window)
/// - System-appearance floating hover bar in a child window 12pt below image (or inside bottom when clipped)
/// - Centered 38pt glass HUD toast (0.9s) only for non-obvious outcomes
/// - Combined OCR + QR recognition (`O`), Auto-Redact from settings defaults (`M`), native `NSMenu`
@MainActor
final class PinWindowController: NSObject, NSWindowDelegate {
    private let panel: KeyablePanel
    private let contentView: PinCanvasView
    private let hoverBarPanel: NSPanel
    private let barModel = PinBarModel()

    private let hasTransparentWindowCorners: Bool
    private var baseImage: CGImage
    private var displayedImage: CGImage
    private var originalSize: CGSize
    private var scale: CGFloat = 1.0
    private var rotationDegrees: Int = 0
    private var flippedHorizontally: Bool = false

    private var privacyRegions: [PrivacyRegion]?
    private var privacyStyle: RedactionStyle

    fileprivate var ocrResult: OCRResult?
    fileprivate var qrDetections: [QBarDetection] = []
    fileprivate var isAlwaysOnTop: Bool = true
    private(set) var isClickThrough: Bool = false

    private var hideHoverTask: Task<Void, Never>?
    private var pointerInImage: Bool = false
    private var pointerInBar: Bool = false

    var onClose: ((PinWindowController) -> Void)?
    var onClickThroughChanged: (() -> Void)?

    private static let hoverBarWidth: CGFloat = 268
    private static let hoverBarHeight: CGFloat = 42
    private static let hoverBarShadowPad: CGFloat = 20

    init(image: CGImage, initialFrame: CGRect, hasTransparentWindowCorners: Bool = false) {
        self.baseImage = image
        self.displayedImage = image
        self.originalSize = initialFrame.size
        self.hasTransparentWindowCorners = hasTransparentWindowCorners
        self.privacyStyle = WeSnapSettings.shared.redactionStyle

        let p = KeyablePanel(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        self.panel = p

        let cv = PinCanvasView(
            frame: CGRect(origin: .zero, size: initialFrame.size),
            hasTransparentWindowCorners: hasTransparentWindowCorners
        )
        cv.autoresizingMask = [.width, .height]
        self.contentView = cv

        // Child window for floating hover bar (follows system appearance, padded for Liquid Glass shadow & tooltips)
        let pad = Self.hoverBarShadowPad
        let barPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: Self.hoverBarWidth + pad * 2, height: Self.hoverBarHeight + 56 + pad),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        barPanel.level = .floating
        barPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        barPanel.backgroundColor = .clear
        barPanel.isOpaque = false
        barPanel.hasShadow = true
        barPanel.alphaValue = 0
        self.hoverBarPanel = barPanel

        super.init()
        p.delegate = self
        p.contentView = cv
        cv.owner = self
        cv.updateImage(image)

        let barView = PinHoverBarView(
            model: barModel,
            onPrivacy: { [weak self] in self?.toggleAutoPrivacy() },
            onRecognize: { [weak self] in self?.toggleRecognition() },
            onCopy: { [weak self] in self?.copyImage() },
            onSave: { [weak self] in self?.saveImage() },
            onMore: { [weak self] in self?.showMoreMenu() },
            onClose: { [weak self] in self?.close() },
            onHoverChanged: { [weak self] hovered in self?.handleBarHover(hovered) }
        )
        let barHost = NSHostingView(rootView: barView)
        barHost.wantsLayer = true
        barHost.layer?.backgroundColor = NSColor.clear.cgColor
        barPanel.contentView = barHost

        p.addChildWindow(barPanel, ordered: .above)
        positionHoverBar()
    }

    func show() {
        panel.orderFrontRegardless()
        positionHoverBar()
    }

    func close() {
        hideHoverTask?.cancel()
        panel.removeChildWindow(hoverBarPanel)
        hoverBarPanel.orderOut(nil)
        panel.orderOut(nil)
        onClose?(self)
    }

    // MARK: - Window Delegate

    func windowDidMove(_ notification: Notification) {
        positionHoverBar()
    }

    func windowDidResize(_ notification: Notification) {
        positionHoverBar()
    }

    private func positionHoverBar() {
        let f = panel.frame
        let sf = (panel.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pad = Self.hoverBarShadowPad
        let w = Self.hoverBarWidth + pad * 2
        // Extra 56pt above for upward tooltips + 20pt below/sides so Liquid Glass shadow never clips.
        let h = Self.hoverBarHeight + 56 + pad
        let x = min(max(f.midX - w / 2, sf.minX + 8 - pad), max(sf.minX + 8 - pad, sf.maxX - w - 8 + pad))
        let belowY = f.minY - 12 - Self.hoverBarHeight
        let barBottomY: CGFloat
        if belowY >= sf.minY + 6 {
            barBottomY = belowY - pad
        } else {
            // Fallback inside image, 12pt from bottom edge (04-pins.md)
            barBottomY = f.minY + 12 - pad
        }
        hoverBarPanel.setFrame(CGRect(x: x, y: barBottomY, width: w, height: h), display: true)
    }

    // MARK: - Hover Coordination (0.26s exit grace period across 12pt gap)

    fileprivate func handleImageHover(_ inside: Bool) {
        pointerInImage = inside
        updateHoverBarVisibility()
    }

    private func handleBarHover(_ inside: Bool) {
        pointerInBar = inside
        updateHoverBarVisibility()
    }

    private func updateHoverBarVisibility() {
        guard !isClickThrough else {
            hideHoverBarImmediately()
            return
        }
        if pointerInImage || pointerInBar {
            hideHoverTask?.cancel()
            hideHoverTask = nil
            if !barModel.isVisible {
                positionHoverBar()
                barModel.isVisible = true
                let duration = WSTheme.reduceMotion ? 0.14 : 0.16
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = duration
                    hoverBarPanel.animator().alphaValue = 1.0
                }
            }
        } else {
            hideHoverTask?.cancel()
            hideHoverTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard !Task.isCancelled, let self else { return }
                if !self.pointerInImage && !self.pointerInBar {
                    self.barModel.isVisible = false
                    let duration = WSTheme.reduceMotion ? 0.14 : 0.16
                    await NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = duration
                        self.hoverBarPanel.animator().alphaValue = 0.0
                    }
                }
            }
        }
    }

    fileprivate func hideHoverBarImmediately() {
        hideHoverTask?.cancel()
        barModel.isVisible = false
        hoverBarPanel.alphaValue = 0
    }

    // MARK: - Actions

    func setClickThrough(_ enabled: Bool) {
        isClickThrough = enabled
        panel.ignoresMouseEvents = enabled
        hoverBarPanel.ignoresMouseEvents = enabled
        contentView.setClickThroughBadgeVisible(enabled)
        if enabled {
            if panel.alphaValue > 0.85 {
                panel.alphaValue = 0.65
            }
            hideHoverBarImmediately()
        } else {
            if panel.alphaValue < 0.9 {
                panel.alphaValue = 1.0
            }
        }
        onClickThroughChanged?()
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        let lvl: NSWindow.Level = isAlwaysOnTop ? .floating : .normal
        panel.level = lvl
        hoverBarPanel.level = lvl
    }

    func handleScroll(deltaY: CGFloat, optionPressed: Bool) {
        if optionPressed {
            let newAlpha = max(0.2, min(1.0, panel.alphaValue + deltaY * 0.018))
            panel.alphaValue = newAlpha
            contentView.showToast(L10n.tr("pin.toast.opacity", Int((newAlpha * 100).rounded())))
            return
        }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        applyScale(scale * factor)
    }

    func handleMagnify(magnification: CGFloat) {
        applyScale(scale * (1.0 + magnification))
    }

    private func applyScale(_ target: CGFloat) {
        let nextScale = max(0.2, min(4.0, target))
        guard abs(nextScale - scale) > 0.002 else { return }
        scale = nextScale

        let cur = panel.frame
        let baseSz = currentOrientedSize()
        let newW = (baseSz.width * scale).rounded()
        let newH = (baseSz.height * scale).rounded()
        let newFrame = CGRect(
            x: cur.midX - newW / 2,
            y: cur.midY - newH / 2,
            width: newW,
            height: newH
        )
        panel.setFrame(newFrame, display: true)
        positionHoverBar()
        contentView.showToast("\(Int((scale * 100).rounded()))%")
    }

    func rotateClockwise90() {
        rotationDegrees = (rotationDegrees + 90) % 360
        clearRecognition()
        rebuildDisplayedImage()
        resizePanelForCurrentOrientation()
    }

    func toggleFlipHorizontal() {
        flippedHorizontally.toggle()
        clearRecognition()
        rebuildDisplayedImage()
    }

    func resetView() {
        scale = 1.0
        rotationDegrees = 0
        flippedHorizontally = false
        panel.alphaValue = 1.0
        if isClickThrough { setClickThrough(false) }
        clearRecognition()
        rebuildDisplayedImage()
        resizePanelForCurrentOrientation()
        contentView.showToast("100%")
    }

    func copyImage() {
        ImageUtils.copyToPasteboard(displayedImage)
        contentView.showToast(L10n.tr("pin.toast.copied_image"))
    }

    func saveImage() {
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if let saved = try? settings.quickSave(displayedImage, prefix: "WeSnap_Pin") {
                let folderName = WeSnapSettings.displayName(forFolder: saved.deletingLastPathComponent())
                contentView.showToast(L10n.tr("pin.toast.saved", folderName))
                return
            }
        }
        let sp = NSSavePanel()
        sp.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        sp.directoryURL = settings.defaultSaveDirectory
        sp.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap_Pin")
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(displayedImage, to: url)
            let folderName = WeSnapSettings.displayName(forFolder: url.deletingLastPathComponent())
            contentView.showToast(L10n.tr("pin.toast.saved", folderName))
        }
    }

    func disableAutoPrivacy() {
        guard barModel.privacyApplied else { return }
        barModel.privacyApplied = false
        rebuildDisplayedImage()
    }

    func toggleAutoPrivacy(style: RedactionStyle? = nil) {
        if let style {
            privacyStyle = style
            if barModel.privacyApplied {
                rebuildDisplayedImage()
                return
            }
        }
        if barModel.privacyApplied && style == nil {
            barModel.privacyApplied = false
            rebuildDisplayedImage()
            return
        }
        if privacyRegions != nil {
            barModel.privacyApplied = true
            rebuildDisplayedImage()
            return
        }
        guard !barModel.isRunningPrivacy else { return }

        barModel.isRunningPrivacy = true
        let src = baseImage
        let settings = WeSnapSettings.shared
        let thresh = Float(settings.privacyConfidenceThreshold)
        let categories = settings.privacyCategories
        Task.detached(priority: .userInitiated) {
            let detector = PrivacyDetector()
            guard let regions = try? detector.detect(
                in: src,
                confidenceThreshold: thresh,
                defaultEnabledCategories: categories
            ) else {
                await MainActor.run {
                    self.barModel.isRunningPrivacy = false
                    self.contentView.showToast(L10n.tr("pin.toast.privacy_unavailable"))
                }
                return
            }
            await MainActor.run {
                self.barModel.isRunningPrivacy = false
                self.privacyRegions = regions
                let enabledCount = regions.filter(\.enabled).count
                if enabledCount > 0 {
                    self.barModel.privacyApplied = true
                    self.rebuildDisplayedImage()
                } else {
                    self.contentView.showToast(L10n.tr("pin.toast.privacy_none"))
                }
            }
        }
    }

    /// Combined OCR + QR recognition (`O`, 04-pins.md).
    func toggleRecognition() {
        if barModel.recognitionActive {
            clearRecognition()
            return
        }
        guard !barModel.isRunningRecognition else { return }
        barModel.isRunningRecognition = true
        let src = displayedImage
        Task.detached(priority: .userInitiated) {
            let ocrEngine = OCREngine()
            let qrEngine = QBarEngine()
            async let ocrRes: Result<OCRResult, Error> = {
                do { return .success(try ocrEngine.recognize(in: src, detectParagraphs: true)) }
                catch { return .failure(error) }
            }()
            async let qrRes: Result<[QBarDetection], Error> = {
                do { return .success(try qrEngine.scan(in: src)) }
                catch { return .failure(error) }
            }()

            let ocrOut = await ocrRes
            let qrOut = await qrRes

            await MainActor.run {
                self.barModel.isRunningRecognition = false
                let ocr = try? ocrOut.get()
                let qrs = (try? qrOut.get()) ?? []
                let hasText = !(ocr?.lines.isEmpty ?? true)
                let hasQR = !qrs.isEmpty

                if !hasText && !hasQR {
                    if case .failure = ocrOut, case .failure = qrOut {
                        self.contentView.showToast(L10n.tr("pin.toast.ocr_unavailable"))
                    } else {
                        self.contentView.showToast(L10n.tr("pin.toast.ocr_none"))
                    }
                    return
                }

                self.ocrResult = ocr
                self.qrDetections = qrs
                self.barModel.recognitionActive = true
                self.contentView.needsDisplay = true

                if let ocr, !ocr.lines.isEmpty {
                    let formatted = OCRTextFormatter.format(lines: ocr.lines, byParagraph: true)
                    ImageUtils.copyTextToPasteboard(formatted)
                    self.contentView.showToast(L10n.tr("pin.toast.ocr_copied", ocr.lines.count))
                } else if let firstQR = qrs.first {
                    ImageUtils.copyTextToPasteboard(firstQR.payload)
                    let preview = firstQR.payload.count > 28 ? String(firstQR.payload.prefix(28)) + "…" : firstQR.payload
                    self.contentView.showToast(L10n.tr("pin.toast.copied_text", preview))
                }
            }
        }
    }

    private func clearRecognition() {
        ocrResult = nil
        qrDetections.removeAll()
        barModel.recognitionActive = false
        contentView.needsDisplay = true
    }

    func copyOCRLine(_ line: OCRLine) {
        ImageUtils.copyTextToPasteboard(line.text)
        let preview = line.text.count > 28 ? String(line.text.prefix(28)) + "…" : line.text
        contentView.showToast(L10n.tr("pin.toast.copied_text", preview))
    }

    func copyQRDetection(_ qr: QBarDetection) {
        ImageUtils.copyTextToPasteboard(qr.payload)
        let preview = qr.payload.count > 28 ? String(qr.payload.prefix(28)) + "…" : qr.payload
        contentView.showToast(L10n.tr("pin.toast.copied_text", preview))
    }

    func buildContextMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false

        func addItem(
            titleKey: String,
            symbol: String?,
            action: Selector?,
            key: String = "",
            mods: NSEvent.ModifierFlags = [],
            state: NSControl.StateValue = .off
        ) -> NSMenuItem {
            let item = NSMenuItem(title: L10n.tr(titleKey), action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = self
            item.state = state
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            m.addItem(item)
            return item
        }

        _ = addItem(titleKey: "pin.menu.copy", symbol: "doc.on.doc", action: #selector(actCopy), key: "c", mods: [.command])
        _ = addItem(titleKey: "pin.menu.save", symbol: "square.and.arrow.down", action: #selector(actSave), key: "s", mods: [.command])
        m.addItem(.separator())

        _ = addItem(titleKey: "pin.menu.ocr", symbol: "text.viewfinder", action: #selector(actRecognize), key: "o", mods: [])

        let privacyItem = NSMenuItem(title: L10n.tr("pin.menu.privacy"), action: nil, keyEquivalent: "")
        privacyItem.image = NSImage(systemSymbolName: "checkerboard.rectangle", accessibilityDescription: nil)
        let sub = NSMenu()
        let mosaicItem = NSMenuItem(title: L10n.tr("redaction.mosaic"), action: #selector(actPrivacyMosaic), keyEquivalent: "")
        mosaicItem.target = self
        mosaicItem.state = (barModel.privacyApplied && privacyStyle == .mosaic) ? .on : .off
        sub.addItem(mosaicItem)

        let blurItem = NSMenuItem(title: L10n.tr("redaction.blur"), action: #selector(actPrivacyBlur), keyEquivalent: "")
        blurItem.target = self
        blurItem.state = (barModel.privacyApplied && privacyStyle == .blur) ? .on : .off
        sub.addItem(blurItem)

        let solidItem = NSMenuItem(title: L10n.tr("redaction.solid"), action: #selector(actPrivacySolid), keyEquivalent: "")
        solidItem.target = self
        solidItem.state = (barModel.privacyApplied && privacyStyle == .solid) ? .on : .off
        sub.addItem(solidItem)

        let offItem = NSMenuItem(title: L10n.tr("pin.menu.privacy.off"), action: #selector(actPrivacyOff), keyEquivalent: "")
        offItem.target = self
        offItem.state = !barModel.privacyApplied ? .on : .off
        sub.addItem(offItem)

        privacyItem.submenu = sub
        m.addItem(privacyItem)
        m.addItem(.separator())

        _ = addItem(titleKey: "pin.menu.rotate", symbol: "rotate.right", action: #selector(actRotate), key: "r", mods: [])
        _ = addItem(
            titleKey: "pin.menu.flip",
            symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
            action: #selector(actFlip),
            key: "h",
            mods: []
        )
        _ = addItem(titleKey: "pin.menu.reset", symbol: "1.magnifyingglass", action: #selector(actReset), key: "0", mods: [])
        m.addItem(.separator())

        _ = addItem(
            titleKey: "pin.menu.always_on_top",
            symbol: nil,
            action: #selector(actTop),
            key: "t",
            mods: [],
            state: isAlwaysOnTop ? .on : .off
        )
        _ = addItem(titleKey: "pin.menu.ghost", symbol: "cursorarrow", action: #selector(actGhost))
        m.addItem(.separator())

        _ = addItem(titleKey: "pin.menu.close", symbol: "xmark", action: #selector(actClose), key: "\u{1b}", mods: [])
        return m
    }

    private func showMoreMenu() {
        let menu = buildContextMenu()
        if let v = hoverBarPanel.contentView {
            menu.popUp(positioning: nil, at: NSPoint(x: v.bounds.midX + 32, y: 42), in: v)
        }
    }

    @objc private func actCopy() { copyImage() }
    @objc private func actSave() { saveImage() }
    @objc private func actRecognize() { toggleRecognition() }
    @objc private func actPrivacyMosaic() { toggleAutoPrivacy(style: .mosaic) }
    @objc private func actPrivacyBlur() { toggleAutoPrivacy(style: .blur) }
    @objc private func actPrivacySolid() { toggleAutoPrivacy(style: .solid) }
    @objc private func actPrivacyOff() { disableAutoPrivacy() }
    @objc private func actRotate() { rotateClockwise90() }
    @objc private func actFlip() { toggleFlipHorizontal() }
    @objc private func actReset() { resetView() }
    @objc private func actTop() { toggleAlwaysOnTop() }
    @objc private func actGhost() { setClickThrough(true) }
    @objc private func actClose() { close() }

    private func currentOrientedSize() -> CGSize {
        (rotationDegrees == 90 || rotationDegrees == 270)
            ? CGSize(width: originalSize.height, height: originalSize.width)
            : originalSize
    }

    private func resizePanelForCurrentOrientation() {
        let cur = panel.frame
        let baseSz = currentOrientedSize()
        let newW = (baseSz.width * scale).rounded()
        let newH = (baseSz.height * scale).rounded()
        var x = cur.midX - newW / 2
        var y = cur.midY - newH / 2
        if let vf = (panel.screen ?? NSScreen.main)?.visibleFrame {
            let margin: CGFloat = 8
            if newW <= vf.width - margin * 2 {
                x = min(max(x, vf.minX + margin), vf.maxX - newW - margin)
            }
            if newH <= vf.height - margin * 2 {
                y = min(max(y, vf.minY + margin), vf.maxY - newH - margin)
            }
        }
        panel.setFrame(CGRect(x: x, y: y, width: newW, height: newH), display: true)
        positionHoverBar()
    }

    private func rebuildDisplayedImage() {
        var img = baseImage
        if barModel.privacyApplied, let regions = privacyRegions {
            img = AnnotationRenderer.render(
                baseImage: img,
                annotations: [],
                privacyRegions: regions,
                privacyStyle: privacyStyle
            )
        }
        if rotationDegrees != 0 {
            img = ImageUtils.rotateClockwise(img, degrees: rotationDegrees)
        }
        if flippedHorizontally {
            let ci = CIImage(cgImage: img).oriented(.upMirrored)
            if let flipped = CIContext().createCGImage(ci, from: ci.extent) {
                img = flipped
            }
        }
        displayedImage = img
        contentView.updateImage(img)
    }
}

// MARK: - PinCanvasView

private final class PinCanvasView: NSView {
    weak var owner: PinWindowController?
    private let hasTransparentWindowCorners: Bool
    private var cgImage: CGImage?
    private var trackingAreaRef: NSTrackingArea?

    private let overlayState = PinCanvasOverlayState()
    private var overlayHost: NSHostingView<PinCanvasOverlaysView>?
    private var toastHideTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(frame frameRect: NSRect, hasTransparentWindowCorners: Bool) {
        self.hasTransparentWindowCorners = hasTransparentWindowCorners
        super.init(frame: frameRect)
        wantsLayer = true
        if !hasTransparentWindowCorners {
            layer?.cornerRadius = 14
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.black.withAlphaComponent(0.32).cgColor
        } else {
            layer?.cornerRadius = 0
            layer?.masksToBounds = false
            layer?.borderWidth = 0
        }

        let host = NSHostingView(rootView: PinCanvasOverlaysView(state: overlayState))
        host.frame = bounds
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(host)
        self.overlayHost = host
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func updateImage(_ img: CGImage) {
        cgImage = img
        needsDisplay = true
    }

    func setClickThroughBadgeVisible(_ visible: Bool) {
        overlayState.showClickThroughBadge = visible
    }

    func showToast(_ message: String) {
        toastHideTask?.cancel()
        overlayState.toastMessage = message
        toastHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            self?.overlayState.toastMessage = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingAreaRef = ta
    }

    override func mouseEntered(with event: NSEvent) {
        owner?.handleImageHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        owner?.handleImageHover(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let img = cgImage else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: bounds)
        ctx.restoreGState()

        guard img.width > 0, img.height > 0 else { return }
        let sx = bounds.width / CGFloat(img.width)
        let sy = bounds.height / CGFloat(img.height)

        // Inline OCR highlights: rgba(10,132,255,0.28), cornerRadius 5, expand 3x1 (04-pins.md)
        if let ocr = owner?.ocrResult {
            for line in ocr.lines {
                let r = CGRect(
                    x: line.rect.minX * sx - 3,
                    y: line.rect.minY * sy - 1,
                    width: line.rect.width * sx + 6,
                    height: line.rect.height * sy + 2
                )
                ctx.saveGState()
                ctx.setFillColor(NSColor(srgbRed: 10 / 255.0, green: 132 / 255.0, blue: 1.0, alpha: 0.28).cgColor)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil))
                ctx.fillPath()
                ctx.restoreGState()
            }
        }

        // Inline QR yellow boxes
        if let qrs = owner?.qrDetections, !qrs.isEmpty {
            for qr in qrs {
                let r = CGRect(
                    x: qr.rect.minX * sx,
                    y: qr.rect.minY * sy,
                    width: qr.rect.width * sx,
                    height: qr.rect.height * sy
                )
                ctx.saveGState()
                ctx.setStrokeColor(WSTheme.qrYellowNS.cgColor)
                ctx.setLineWidth(2.5)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let img = cgImage, img.width > 0, img.height > 0 {
            let px = CGPoint(
                x: pt.x * CGFloat(img.width) / bounds.width,
                y: pt.y * CGFloat(img.height) / bounds.height
            )
            if let qrs = owner?.qrDetections,
               let hitQR = qrs.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(px) }) {
                owner?.copyQRDetection(hitQR)
                return
            }
            if let ocr = owner?.ocrResult,
               let hitLine = ocr.lines.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(px) }) {
                owner?.copyOCRLine(hitLine)
                return
            }
        }
        if event.clickCount == 2 {
            owner?.close()
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            owner?.close()
            return
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let ocr = owner?.ocrResult, !ocr.lines.isEmpty {
                let text = OCRTextFormatter.format(lines: ocr.lines, byParagraph: true)
                ImageUtils.copyTextToPasteboard(text)
                showToast(L10n.tr("pin.toast.ocr_copied", ocr.lines.count))
            } else {
                owner?.copyImage()
            }
            return
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
            owner?.saveImage()
            return
        }
        if flags.isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "m": owner?.toggleAutoPrivacy(); return
            case "o": owner?.toggleRecognition(); return
            case "r": owner?.rotateClockwise90(); return
            case "h": owner?.toggleFlipHorizontal(); return
            case "t": owner?.toggleAlwaysOnTop(); return
            case "0": owner?.resetView(); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        owner?.handleScroll(deltaY: event.scrollingDeltaY, optionPressed: event.modifierFlags.contains(.option))
    }

    override func magnify(with event: NSEvent) {
        owner?.handleMagnify(magnification: event.magnification)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.hideHoverBarImmediately()
        return owner?.buildContextMenu()
    }
}

@MainActor
@Observable
private final class PinCanvasOverlayState {
    var toastMessage: String?
    var showClickThroughBadge: Bool = false
}

private struct PinCanvasOverlaysView: View {
    @Bindable var state: PinCanvasOverlayState

    var body: some View {
        ZStack {
            if state.showClickThroughBadge {
                VStack {
                    HStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.tr("pin.menu.ghost"))
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.leading, 9)
                        .padding(.trailing, 12)
                        .frame(height: 28)
                        .wsGlass(in: Capsule())
                    }
                    Spacer()
                }
                .padding(10)
            }

            if let msg = state.toastMessage {
                Text(msg)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .wsGlass(in: Capsule())
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.14), value: state.toastMessage)
        .environment(\.locale, L10n.currentLocale)
    }
}

// MARK: - Floating Hover Bar Child Window View

private struct PinHoverBarView: View {
    @Bindable var model: PinBarModel
    let onPrivacy: () -> Void
    let onRecognize: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onMore: () -> Void
    let onClose: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var tooltipState = WSTooltipBarState()

    var body: some View {
        let darkGlass = (colorScheme == .dark)
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            WSGlassContainer(spacing: WSTheme.groupSpacing) {
                HStack(spacing: WSTheme.groupSpacing) {
                    WSGlassGroup(isDarkOverlay: darkGlass) {
                        WSIconButton(
                            id: "pin.privacy",
                            systemImage: "checkerboard.rectangle",
                            title: L10n.tr("pin.tooltip.privacy"),
                            shortcut: "M",
                            isSelected: model.privacyApplied,
                            isLoading: model.isRunningPrivacy,
                            accentWhenSelected: true,
                            tooltipState: tooltipState,
                            tooltipEdge: .leading,
                            showTooltipOnFocus: false,
                            action: onPrivacy
                        )
                        WSIconButton(
                            id: "pin.recognize",
                            systemImage: "text.viewfinder",
                            title: L10n.tr("pin.tooltip.ocr"),
                            shortcut: "O",
                            isSelected: model.recognitionActive,
                            isLoading: model.isRunningRecognition,
                            accentWhenSelected: true,
                            tooltipState: tooltipState,
                            showTooltipOnFocus: false,
                            action: onRecognize
                        )
                    }

                    WSGlassGroup(isDarkOverlay: darkGlass) {
                        WSIconButton(
                            id: "pin.copy",
                            systemImage: "doc.on.doc",
                            title: L10n.tr("pin.tooltip.copy"),
                            shortcut: "⌘C",
                            tooltipState: tooltipState,
                            showTooltipOnFocus: false,
                            action: onCopy
                        )
                        WSIconButton(
                            id: "pin.save",
                            systemImage: "square.and.arrow.down",
                            title: L10n.tr("pin.tooltip.save"),
                            shortcut: "⌘S",
                            tooltipState: tooltipState,
                            showTooltipOnFocus: false,
                            action: onSave
                        )
                        WSIconButton(
                            id: "pin.more",
                            systemImage: "ellipsis",
                            title: L10n.tr("pin.tooltip.more"),
                            tooltipState: tooltipState,
                            showTooltipOnFocus: false,
                            action: onMore
                        )
                    }

                    WSGlassGroup(isDarkOverlay: darkGlass, isCircle: true) {
                        WSIconButton(
                            id: "pin.close",
                            systemImage: "xmark",
                            title: L10n.tr("pin.tooltip.close"),
                            shortcut: "esc",
                            tooltipState: tooltipState,
                            tooltipEdge: .trailing,
                            showTooltipOnFocus: false,
                            action: onClose
                        )
                    }
                }
            }
            .overlay {
                WSHoverTracker(onHoverChanged: onHoverChanged)
            }
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.locale, L10n.currentLocale)
    }
}
