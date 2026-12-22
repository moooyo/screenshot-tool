import AppKit
import CoreGraphics
import UniformTypeIdentifiers
import WeSnapCore

/// Floating always-on-top desktop Pin window (supports dragging, scroll zoom, Option+scroll opacity,
/// and right-click Copy / Save / Auto Privacy / Offline OCR / QBar Scan).
@MainActor
final class PinWindowController: NSObject, NSWindowDelegate {
    private let panel: KeyablePanel
    private let imageView: PinImageView
    private var baseImage: CGImage
    private var displayedImage: CGImage
    private var privacyApplied = false
    private var scale: CGFloat = 1.0
    private let originalSize: CGSize

    var onClose: ((PinWindowController) -> Void)?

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

        let iv = PinImageView(frame: CGRect(origin: .zero, size: initialFrame.size))
        iv.autoresizingMask = [.width, .height]
        iv.imageScaling = .scaleAxesIndependently
        iv.wantsLayer = true
        iv.layer?.cornerRadius = 6
        iv.layer?.masksToBounds = true
        iv.layer?.borderWidth = 1.5
        iv.layer?.borderColor = NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.75).cgColor
        iv.image = NSImage(cgImage: image, size: initialFrame.size)
        self.imageView = iv

        super.init()
        p.delegate = self
        p.contentView = iv
        iv.owner = self
    }

    func show() {
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        onClose?(self)
    }

    func handleScroll(deltaY: CGFloat, optionPressed: Bool) {
        if optionPressed {
            let newAlpha = max(0.2, min(1.0, panel.alphaValue + deltaY * 0.02))
            panel.alphaValue = newAlpha
            return
        }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        let nextScale = max(0.25, min(4.0, scale * factor))
        guard abs(nextScale - scale) > 0.001 else { return }
        scale = nextScale

        let cur = panel.frame
        let newW = (originalSize.width * scale).rounded()
        let newH = (originalSize.height * scale).rounded()
        let newFrame = CGRect(
            x: cur.midX - newW / 2,
            y: cur.midY - newH / 2,
            width: newW,
            height: newH
        )
        panel.setFrame(newFrame, display: true)
    }

    func copyImage() {
        ImageUtils.copyToPasteboard(displayedImage)
    }

    func saveImage() {
        let sp = NSSavePanel()
        sp.allowedContentTypes = [.png, .jpeg]
        sp.nameFieldStringValue = "WeSnap_Pin.png"
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(displayedImage, to: url)
        }
    }

    func toggleAutoPrivacy() {
        if privacyApplied {
            displayedImage = baseImage
            privacyApplied = false
            imageView.image = NSImage(cgImage: displayedImage, size: originalSize)
            return
        }
        let src = baseImage
        Task.detached(priority: .userInitiated) {
            let detector = PrivacyDetector()
            guard let regions = try? detector.detect(in: src, confidenceThreshold: 0.45) else { return }
            let masked = AnnotationRenderer.render(
                baseImage: src,
                annotations: [],
                privacyRegions: regions,
                privacyStyle: .mosaic
            )
            await MainActor.run {
                self.displayedImage = masked
                self.privacyApplied = true
                self.imageView.image = NSImage(cgImage: masked, size: self.originalSize)
            }
        }
    }

    func runOCRAndCopy() {
        let src = displayedImage
        Task.detached(priority: .userInitiated) {
            let engine = OCREngine()
            guard let res = try? engine.recognize(in: src), !res.fullText.isEmpty else { return }
            await MainActor.run {
                ImageUtils.copyTextToPasteboard(res.fullText)
            }
        }
    }

    func runQBarAndCopy() {
        let src = displayedImage
        Task.detached(priority: .userInitiated) {
            let engine = QBarEngine()
            guard let hits = try? engine.scan(in: src), let first = hits.first else { return }
            await MainActor.run {
                ImageUtils.copyTextToPasteboard(first.payload)
            }
        }
    }

    func resetZoom() {
        scale = 1.0
        panel.alphaValue = 1.0
        let cur = panel.frame
        panel.setFrame(
            CGRect(x: cur.midX - originalSize.width / 2, y: cur.midY - originalSize.height / 2,
                   width: originalSize.width, height: originalSize.height),
            display: true
        )
    }
}

private final class PinImageView: NSImageView {
    weak var owner: PinWindowController?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            owner?.close()
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            owner?.close()
        } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
            owner?.copyImage()
        } else {
            super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        owner?.handleScroll(deltaY: event.scrollingDeltaY, optionPressed: event.modifierFlags.contains(.option))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Copy Image", action: #selector(menuCopy), keyEquivalent: "c").target = self
        m.addItem(withTitle: "Save PNG...", action: #selector(menuSave), keyEquivalent: "s").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Toggle Auto Privacy Mosaic", action: #selector(menuPrivacy), keyEquivalent: "").target = self
        m.addItem(withTitle: "Copy Offline OCR Text", action: #selector(menuOCR), keyEquivalent: "").target = self
        m.addItem(withTitle: "Copy QR / Barcode Payload", action: #selector(menuQR), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Reset Zoom & Opacity", action: #selector(menuReset), keyEquivalent: "").target = self
        m.addItem(withTitle: "Close Pin", action: #selector(menuClose), keyEquivalent: "").target = self
        return m
    }

    @objc private func menuCopy() { owner?.copyImage() }
    @objc private func menuSave() { owner?.saveImage() }
    @objc private func menuPrivacy() { owner?.toggleAutoPrivacy() }
    @objc private func menuOCR() { owner?.runOCRAndCopy() }
    @objc private func menuQR() { owner?.runQBarAndCopy() }
    @objc private func menuReset() { owner?.resetZoom() }
    @objc private func menuClose() { owner?.close() }
}
