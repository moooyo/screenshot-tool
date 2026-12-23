import AppKit
import CoreGraphics
import CoreImage
import UniformTypeIdentifiers
import WeSnapCore

/// Floating desktop Pin window with:
/// - Minimal idle chrome + hover mini action bar (Auto Privacy, OCR, Copy, Close)
/// - Scroll-wheel & trackpad pinch zoom, Option+scroll opacity, live HUD toast
/// - Interactive inline OCR highlight overlay (click any line to copy)
/// - Auto Privacy Mosaic / Blur / Solid toggle, QBar QR scan, 90° rotate, horizontal flip,
///   always-on-top toggle, and Ghost (click-through) mode.
@MainActor
final class PinWindowController: NSObject, NSWindowDelegate {
    private let panel: KeyablePanel
    private let contentView: PinCanvasView

    private var baseImage: CGImage
    private var displayedImage: CGImage
    private var originalSize: CGSize
    private var scale: CGFloat = 1.0
    private var rotationDegrees: Int = 0
    private var flippedHorizontally: Bool = false

    private var privacyRegions: [PrivacyRegion]?
    private var privacyApplied: Bool = false
    private var privacyStyle: RedactionStyle = .mosaic

    fileprivate var ocrResult: OCRResult?
    fileprivate var isAlwaysOnTop: Bool = true
    private(set) var isClickThrough: Bool = false

    var onClose: ((PinWindowController) -> Void)?
    var onClickThroughChanged: (() -> Void)?

    init(image: CGImage, initialFrame: CGRect) {
        self.baseImage = image
        self.displayedImage = image
        self.originalSize = initialFrame.size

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

        let cv = PinCanvasView(frame: CGRect(origin: .zero, size: initialFrame.size))
        cv.autoresizingMask = [.width, .height]
        self.contentView = cv

        super.init()
        p.delegate = self
        p.contentView = cv
        cv.owner = self
        cv.updateImage(image)
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        onClose?(self)
    }

    func setClickThrough(_ enabled: Bool) {
        isClickThrough = enabled
        panel.ignoresMouseEvents = enabled
        if enabled {
            if panel.alphaValue > 0.85 {
                panel.alphaValue = 0.65
            }
            contentView.setHovered(false)
            contentView.showToast(L10n.tr("pin.toast.click_through_on"))
        } else {
            if panel.alphaValue < 0.9 {
                panel.alphaValue = 1.0
            }
            contentView.showToast(L10n.tr("pin.toast.click_through_off"))
        }
        onClickThroughChanged?()
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        panel.level = isAlwaysOnTop ? .floating : .normal
        contentView.showToast(L10n.tr(isAlwaysOnTop ? "pin.toast.pinned_top" : "pin.toast.normal_level"))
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
        contentView.showToast("\(Int((scale * 100).rounded()))%")
    }

    func rotateClockwise90() {
        rotationDegrees = (rotationDegrees + 90) % 360
        ocrResult = nil
        rebuildDisplayedImage()
        resizePanelForCurrentOrientation()
        contentView.showToast(L10n.tr("pin.toast.rotated", rotationDegrees))
    }

    func toggleFlipHorizontal() {
        flippedHorizontally.toggle()
        ocrResult = nil
        rebuildDisplayedImage()
        contentView.showToast(L10n.tr(flippedHorizontally ? "pin.toast.flipped" : "pin.toast.unflipped"))
    }

    func resetView() {
        scale = 1.0
        rotationDegrees = 0
        flippedHorizontally = false
        panel.alphaValue = 1.0
        if isClickThrough { setClickThrough(false) }
        rebuildDisplayedImage()
        resizePanelForCurrentOrientation()
        contentView.showToast(L10n.tr("pin.toast.reset"))
    }

    func copyImage() {
        ImageUtils.copyToPasteboard(displayedImage)
        contentView.showToast(L10n.tr("pin.toast.copied_image"))
    }

    func saveImage() {
        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if let saved = try? settings.quickSave(displayedImage, prefix: "WeSnap_Pin") {
                contentView.showToast(L10n.tr("pin.toast.saved", saved.lastPathComponent))
                return
            }
        }
        let sp = NSSavePanel()
        sp.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        sp.directoryURL = settings.defaultSaveDirectory
        sp.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap_Pin")
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(displayedImage, to: url)
            contentView.showToast(L10n.tr("pin.toast.saved", url.lastPathComponent))
        }
    }

    func toggleAutoPrivacy(style: RedactionStyle? = nil) {
        if let style {
            privacyStyle = style
            if privacyApplied {
                rebuildDisplayedImage()
                contentView.showToast(L10n.tr("pin.toast.privacy_style", style.title))
                return
            }
        }
        if privacyApplied && style == nil {
            privacyApplied = false
            rebuildDisplayedImage()
            contentView.showToast(L10n.tr("pin.toast.privacy_off"))
            return
        }
        if privacyRegions != nil {
            privacyApplied = true
            rebuildDisplayedImage()
            contentView.showToast(L10n.tr("pin.toast.privacy_style", privacyStyle.title))
            return
        }

        contentView.showToast(L10n.tr("pin.toast.privacy_detecting"))
        let src = baseImage
        let thresh = Float(WeSnapSettings.shared.privacyConfidenceThreshold)
        Task.detached(priority: .userInitiated) {
            let detector = PrivacyDetector()
            guard let regions = try? detector.detect(in: src, confidenceThreshold: thresh) else {
                await MainActor.run { self.contentView.showToast(L10n.tr("pin.toast.privacy_unavailable")) }
                return
            }
            await MainActor.run {
                self.privacyRegions = regions
                self.privacyApplied = true
                self.rebuildDisplayedImage()
                let count = regions.filter(\.enabled).count
                self.contentView.showToast(count > 0 ? L10n.tr("pin.toast.privacy_masked", count) : L10n.tr("pin.toast.privacy_none"))
            }
        }
    }

    func toggleOCR() {
        if ocrResult != nil {
            ocrResult = nil
            contentView.needsDisplay = true
            contentView.showToast(L10n.tr("pin.toast.ocr_off"))
            return
        }
        contentView.showToast(L10n.tr("pin.toast.ocr_running"))
        let src = displayedImage
        Task.detached(priority: .userInitiated) {
            let engine = OCREngine()
            guard let res = try? engine.recognize(in: src, detectParagraphs: true) else {
                await MainActor.run { self.contentView.showToast(L10n.tr("pin.toast.ocr_unavailable")) }
                return
            }
            await MainActor.run {
                if res.lines.isEmpty {
                    self.contentView.showToast(L10n.tr("pin.toast.ocr_none"))
                } else {
                    self.ocrResult = res
                    self.contentView.needsDisplay = true
                    ImageUtils.copyTextToPasteboard(res.fullText)
                    self.contentView.showToast(L10n.tr("pin.toast.ocr_copied", res.lines.count))
                }
            }
        }
    }

    func runQBarScan() {
        contentView.showToast(L10n.tr("pin.toast.qr_scanning"))
        let src = displayedImage
        Task.detached(priority: .userInitiated) {
            let engine = QBarEngine()
            guard let hits = try? engine.scan(in: src) else {
                await MainActor.run { self.contentView.showToast(L10n.tr("pin.toast.qr_unavailable")) }
                return
            }
            await MainActor.run {
                guard let first = hits.first else {
                    self.contentView.showToast(L10n.tr("pin.toast.qr_none"))
                    return
                }
                ImageUtils.copyTextToPasteboard(first.payload)
                let preview = first.payload.count > 32 ? String(first.payload.prefix(32)) + "…" : first.payload
                self.contentView.showToast(L10n.tr("pin.toast.qr_copied", preview))
            }
        }
    }

    func copyOCRLine(_ line: OCRLine) {
        ImageUtils.copyTextToPasteboard(line.text)
        let preview = line.text.count > 28 ? String(line.text.prefix(28)) + "…" : line.text
        contentView.showToast(L10n.tr("pin.toast.copied_text", preview))
    }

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
    }

    private func rebuildDisplayedImage() {
        var img = baseImage
        if privacyApplied, let regions = privacyRegions {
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
    private var cgImage: CGImage?
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    private let hoverBar = NSVisualEffectView()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastHideWorkItem: DispatchWorkItem?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor

        setupHoverBar()
        setupToast()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func updateImage(_ img: CGImage) {
        cgImage = img
        needsDisplay = true
    }

    func setHovered(_ hovered: Bool) {
        isHovered = hovered
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            hoverBar.animator().alphaValue = hovered ? 1.0 : 0.0
        }
        layer?.borderWidth = hovered ? 1.6 : 1.0
        layer?.borderColor = hovered
            ? NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.88).cgColor
            : NSColor.white.withAlphaComponent(0.28).cgColor
    }

    func showToast(_ message: String) {
        toastHideWorkItem?.cancel()
        toastLabel.stringValue = "  \(message)  "
        toastLabel.sizeToFit()
        layoutOverlays()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            toastLabel.animator().alphaValue = 1.0
        }
        let item = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                self?.toastLabel.animator().alphaValue = 0.0
            }
        }
        toastHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    private func setupHoverBar() {
        hoverBar.material = .hudWindow
        hoverBar.appearance = NSAppearance(named: .darkAqua)
        hoverBar.state = .active
        hoverBar.wantsLayer = true
        hoverBar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        hoverBar.layer?.cornerRadius = 7
        hoverBar.layer?.masksToBounds = true
        hoverBar.alphaValue = 0

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 5, bottom: 3, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let items: [(String, String, Selector)] = [
            ("eye.slash.fill", L10n.tr("pin.tooltip.privacy"), #selector(actPrivacy)),
            ("text.viewfinder", L10n.tr("pin.tooltip.ocr"), #selector(actOCR)),
            ("doc.on.doc", L10n.tr("pin.tooltip.copy"), #selector(actCopy)),
            ("xmark", L10n.tr("pin.tooltip.close"), #selector(actClose)),
        ]
        for (sym, tip, sel) in items {
            let btn = NSButton()
            btn.bezelStyle = .regularSquare
            btn.isBordered = false
            btn.image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)
            btn.contentTintColor = .white
            btn.toolTip = tip
            btn.target = self
            btn.action = sel
            btn.widthAnchor.constraint(equalToConstant: 22).isActive = true
            btn.heightAnchor.constraint(equalToConstant: 22).isActive = true
            stack.addArrangedSubview(btn)
        }

        hoverBar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: hoverBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: hoverBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: hoverBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: hoverBar.bottomAnchor),
        ])
        addSubview(hoverBar)
    }

    private func setupToast() {
        toastLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastLabel.wantsLayer = true
        toastLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
        toastLabel.layer?.cornerRadius = 11
        toastLabel.layer?.masksToBounds = true
        toastLabel.alphaValue = 0
        addSubview(toastLabel)
    }

    override func layout() {
        super.layout()
        layoutOverlays()
    }

    private func layoutOverlays() {
        let barW: CGFloat = 104, barH: CGFloat = 28
        hoverBar.frame = CGRect(x: max(6, bounds.width - barW - 8), y: 8, width: barW, height: barH)
        hoverBar.isHidden = bounds.width < 120 || bounds.height < 48

        let tw = min(bounds.width - 16, max(64, toastLabel.frame.width + 12))
        let th: CGFloat = 24
        toastLabel.frame = CGRect(
            x: (bounds.width - tw) / 2,
            y: max(8, bounds.height - th - 12),
            width: tw,
            height: th
        )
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
        if owner?.isClickThrough == false { setHovered(true) }
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let img = cgImage else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: bounds)
        ctx.restoreGState()

        // Inline OCR line highlights
        if let ocr = owner?.ocrResult, img.width > 0, img.height > 0 {
            let sx = bounds.width / CGFloat(img.width)
            let sy = bounds.height / CGFloat(img.height)
            for line in ocr.lines {
                let r = CGRect(
                    x: line.rect.minX * sx,
                    y: line.rect.minY * sy,
                    width: line.rect.width * sx,
                    height: line.rect.height * sy
                )
                ctx.saveGState()
                ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.22).cgColor)
                ctx.fill(r)
                ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.85).cgColor)
                ctx.setLineWidth(1.0)
                ctx.stroke(r)
                ctx.restoreGState()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        // Click an OCR line on the pinned image to copy that line directly
        if let ocr = owner?.ocrResult, let img = cgImage, img.width > 0, img.height > 0 {
            let px = CGPoint(
                x: pt.x * CGFloat(img.width) / bounds.width,
                y: pt.y * CGFloat(img.height) / bounds.height
            )
            if let hit = ocr.lines.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(px) }) {
                owner?.copyOCRLine(hit)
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
            owner?.close(); return
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let ocr = owner?.ocrResult, !ocr.fullText.isEmpty {
                ImageUtils.copyTextToPasteboard(ocr.fullText)
                showToast(L10n.tr("pin.toast.ocr_copied_all"))
            } else {
                owner?.copyImage()
            }
            return
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "s" {
            owner?.saveImage(); return
        }
        if flags.isEmpty {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "m": owner?.toggleAutoPrivacy(); return
            case "o": owner?.toggleOCR(); return
            case "q": owner?.runQBarScan(); return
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
        let m = NSMenu()
        m.addItem(withTitle: L10n.tr("pin.menu.copy"), action: #selector(actCopy), keyEquivalent: "").target = self
        m.addItem(withTitle: L10n.tr("pin.menu.save"), action: #selector(actSave), keyEquivalent: "").target = self
        m.addItem(.separator())

        let privacyItem = NSMenuItem(title: L10n.tr("pin.menu.privacy"), action: nil, keyEquivalent: "")
        let privacyMenu = NSMenu()
        privacyMenu.addItem(withTitle: L10n.tr("pin.menu.privacy.toggle"), action: #selector(actPrivacy), keyEquivalent: "").target = self
        privacyMenu.addItem(.separator())
        privacyMenu.addItem(withTitle: L10n.tr("pin.menu.privacy.mosaic"), action: #selector(actPrivacyMosaic), keyEquivalent: "").target = self
        privacyMenu.addItem(withTitle: L10n.tr("pin.menu.privacy.blur"), action: #selector(actPrivacyBlur), keyEquivalent: "").target = self
        privacyMenu.addItem(withTitle: L10n.tr("pin.menu.privacy.solid"), action: #selector(actPrivacySolid), keyEquivalent: "").target = self
        privacyItem.submenu = privacyMenu
        m.addItem(privacyItem)

        m.addItem(withTitle: L10n.tr("pin.menu.ocr"), action: #selector(actOCR), keyEquivalent: "").target = self
        m.addItem(withTitle: L10n.tr("pin.menu.qr"), action: #selector(actQR), keyEquivalent: "").target = self
        m.addItem(.separator())

        m.addItem(withTitle: L10n.tr("pin.menu.rotate"), action: #selector(actRotate), keyEquivalent: "").target = self
        m.addItem(withTitle: L10n.tr("pin.menu.flip"), action: #selector(actFlip), keyEquivalent: "").target = self
        let topItem = m.addItem(withTitle: L10n.tr("pin.menu.always_on_top"), action: #selector(actTop), keyEquivalent: "")
        topItem.target = self
        topItem.state = (owner?.isAlwaysOnTop == true) ? .on : .off
        m.addItem(withTitle: L10n.tr("pin.menu.ghost"), action: #selector(actGhost), keyEquivalent: "").target = self
        m.addItem(withTitle: L10n.tr("pin.menu.reset"), action: #selector(actReset), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: L10n.tr("pin.menu.close"), action: #selector(actClose), keyEquivalent: "").target = self
        return m
    }

    @objc private func actCopy() { owner?.copyImage() }
    @objc private func actSave() { owner?.saveImage() }
    @objc private func actPrivacy() { owner?.toggleAutoPrivacy() }
    @objc private func actPrivacyMosaic() { owner?.toggleAutoPrivacy(style: .mosaic) }
    @objc private func actPrivacyBlur() { owner?.toggleAutoPrivacy(style: .blur) }
    @objc private func actPrivacySolid() { owner?.toggleAutoPrivacy(style: .solid) }
    @objc private func actOCR() { owner?.toggleOCR() }
    @objc private func actQR() { owner?.runQBarScan() }
    @objc private func actRotate() { owner?.rotateClockwise90() }
    @objc private func actFlip() { owner?.toggleFlipHorizontal() }
    @objc private func actTop() { owner?.toggleAlwaysOnTop() }
    @objc private func actGhost() { owner?.setClickThrough(true) }
    @objc private func actReset() { owner?.resetView() }
    @objc private func actClose() { owner?.close() }
}
