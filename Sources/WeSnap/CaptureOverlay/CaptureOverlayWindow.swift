import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import WeSnapCore

/// Fullscreen borderless overlay panel that hosts the screenshot selection canvas and floating SwiftUI toolbar.
@MainActor
final class CaptureOverlayController: NSObject {
    private let state: CaptureSessionState
    private let panel: KeyablePanel
    private let backdropView: NSView
    private let canvasView: CaptureCanvasView
    private var toolbarHost: NSHostingView<FloatingToolbarView>?
    private var keyMonitor: Any?

    var onFinish: (() -> Void)?
    var onPinImage: ((CGImage, CGRect) -> Void)?
    var onStartLongScreenshot: ((CapturedDisplay, CGRect) -> Void)?

    init(display: CapturedDisplay, privacyThreshold: Float = 0.55, autoStartLongScreenshot: Bool = false) {
        self.state = CaptureSessionState(
            display: display,
            privacyThreshold: privacyThreshold,
            autoStartLongScreenshot: autoStartLongScreenshot
        )

        let p = KeyablePanel(
            contentRect: display.screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.backgroundColor = .clear
        p.isOpaque = true
        p.hasShadow = false
        p.animationBehavior = .none
        p.ignoresMouseEvents = false
        p.acceptsMouseMovedEvents = true
        self.panel = p

        // Non-flipped GPU backdrop view displays the frozen 1:1 screenshot immediately with zero shift or CPU redraw.
        let size = display.screenFrame.size
        let backdrop = NSView(frame: CGRect(origin: .zero, size: size))
        backdrop.wantsLayer = true
        backdrop.layer?.contents = display.image
        backdrop.layer?.contentsGravity = .resize
        backdrop.layer?.contentsScale = display.scaleFactor
        self.backdropView = backdrop

        let canvas = CaptureCanvasView(frame: CGRect(origin: .zero, size: size), state: state)
        canvas.autoresizingMask = [.width, .height]
        canvas.alphaValue = 0
        self.canvasView = canvas
        super.init()

        backdrop.addSubview(canvas)
        p.contentView = backdrop

        canvas.onSelectionChanged = { [weak self] in
            self?.layoutToolbar()
        }
        canvas.onDoubleClickCopy = { [weak self] in
            self?.copyAndClose()
        }
        canvas.onAutoStartLongScreenshot = { [weak self] in
            self?.switchToLongScreenshot()
        }

        let toolbarView = FloatingToolbarView(
            state: state,
            onCopy: { [weak self] in self?.copyAndClose() },
            onSave: { [weak self] in self?.saveImage() },
            onPin: { [weak self] in self?.pinAndClose() },
            onStartLongScreenshot: { [weak self] in self?.switchToLongScreenshot() },
            onCancel: { [weak self] in self?.close() },
            onNeedsRedraw: { [weak self] in
                self?.canvasView.needsDisplay = true
                DispatchQueue.main.async { self?.layoutToolbar() }
            }
        )
        let host = NSHostingView(rootView: toolbarView)
        host.isHidden = true
        canvas.addSubview(host)
        self.toolbarHost = host
    }

    func show() {
        // Pre-sync cursor & hovered window and cover the screen with the 1:1 frozen frame BEFORE activating WeSnap
        // so the previously active app behind us deactivates invisibly with zero visible flash or shift.
        canvasView.syncInitialMousePosition()
        panel.setFrame(state.display.screenFrame, display: true)
        canvasView.displayIfNeeded()
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        panel.makeFirstResponder(canvasView)
        installKeyMonitor()

        // Smoothly fade in the subtle gray scrim and snap chrome after the seamless freeze.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            canvasView.animator().alphaValue = 1.0
        }
    }

    func close() {
        canvasView.commitPendingTextIfNeeded()
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        panel.orderOut(nil)
        onFinish?()
    }

    private func selectTool(_ tool: AnnotationTool) {
        state.activeTool = (state.activeTool == tool) ? .none : tool
        canvasView.needsDisplay = true
        DispatchQueue.main.async { self.layoutToolbar() }
    }

    private func layoutToolbar() {
        guard let host = toolbarHost else { return }
        guard state.isSelectionConfirmed, let sel = state.selectionRect else {
            host.isHidden = true
            return
        }
        host.isHidden = false
        host.layoutSubtreeIfNeeded()
        let fitting = host.fittingSize
        let margin: CGFloat = 12

        // Reserve space for the macOS Dock and menu bar using NSScreen.visibleFrame.
        let screen = NSScreen.screens.first(where: { $0.frame == state.display.screenFrame }) ?? NSScreen.main
        let sf = state.display.screenFrame
        let vf = screen?.visibleFrame ?? sf
        let safeTop = max(margin, sf.maxY - vf.maxY + 8)
        let safeBottom = max(margin, vf.minY - sf.minY + 12)
        let maxAllowedY = canvasView.bounds.height - safeBottom

        var tx = sel.maxX - fitting.width
        if tx < margin { tx = max(margin, sel.minX) }
        if tx + fitting.width > canvasView.bounds.width - margin {
            tx = max(margin, canvasView.bounds.width - fitting.width - margin)
        }

        var ty = sel.maxY + 8
        if ty + fitting.height > maxAllowedY {
            // Try placing above selection first; if that also doesn't fit, tuck inside bottom of selection.
            let aboveY = sel.minY - fitting.height - 8
            if aboveY >= safeTop {
                ty = aboveY
            } else {
                ty = max(safeTop, min(maxAllowedY - fitting.height, sel.maxY - fitting.height - 8))
            }
        }
        host.frame = CGRect(x: tx, y: ty, width: fitting.width, height: fitting.height)
    }

    private func copyAndClose() {
        canvasView.commitPendingTextIfNeeded()
        if let img = state.finalRenderedImage() {
            ImageUtils.copyToPasteboard(img)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
        }
        close()
    }

    private func saveImage() {
        canvasView.commitPendingTextIfNeeded()
        guard let img = state.finalRenderedImage() else { return }

        let settings = WeSnapSettings.shared
        if settings.autoSaveWithoutDialog {
            if let savedURL = try? settings.quickSave(img, prefix: "WeSnap") {
                CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
                state.statusMessage = L10n.tr("status.saved_file", savedURL.lastPathComponent)
                close()
                return
            }
        }

        // Temporarily lower overlay level so NSSavePanel appears cleanly above it.
        panel.level = .floating
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = settings.saveFormat == .png ? [.png, .jpeg] : [.jpeg, .png]
        savePanel.directoryURL = settings.defaultSaveDirectory
        savePanel.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap")

        let resp = savePanel.runModal()
        if resp == .OK, let url = savePanel.url {
            try? ImageUtils.save(img, to: url)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
            close()
        } else {
            panel.level = .screenSaver
        }
    }

    private func pinAndClose() {
        canvasView.commitPendingTextIfNeeded()
        guard let img = state.finalRenderedImage(), let sel = state.selectionRect else { return }
        CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
        // Convert display-local top-left `sel` into AppKit global bottom-left screen frame.
        let sf = state.display.screenFrame
        let appKitRect = CGRect(
            x: sf.minX + sel.minX,
            y: sf.maxY - sel.maxY,
            width: sel.width,
            height: sel.height
        )
        close()
        onPinImage?(img, appKitRect)
    }

    private func switchToLongScreenshot() {
        guard let sel = state.selectionRect, sel.width >= 40, sel.height >= 40 else { return }
        let disp = state.display
        close()
        onStartLongScreenshot?(disp, sel)
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            // Do not hijack keys while user is typing inline text.
            if self.panel.firstResponder is NSTextView {
                if event.keyCode == 53 { // Esc
                    self.canvasView.commitPendingTextIfNeeded()
                    return nil
                }
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53 { // Escape
                self.close()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                if self.state.isSelectionConfirmed {
                    self.copyAndClose()
                    return nil
                }
            }
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a":
                    if let ocr = self.state.ocrResult {
                        self.state.selectedOCRLineIDs = Set(ocr.lines.map(\.id))
                        self.state.statusMessage = L10n.tr("status.ocr.selected_all", ocr.lines.count)
                        self.canvasView.needsDisplay = true
                        return nil
                    }
                case "c":
                    if self.state.ocrResult != nil, let txt = self.state.selectedOCRText() {
                        ImageUtils.copyTextToPasteboard(txt)
                        self.state.statusMessage = L10n.tr("status.ocr.copied_lines", self.state.selectedOCRLineIDs.count)
                        return nil
                    }
                    if self.state.isSelectionConfirmed {
                        self.copyAndClose()
                        return nil
                    }
                case "s":
                    if self.state.isSelectionConfirmed {
                        self.saveImage()
                        return nil
                    }
                case "z":
                    self.state.undo()
                    self.canvasView.needsDisplay = true
                    return nil
                default:
                    break
                }
            }
            if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                self.state.redo()
                self.canvasView.needsDisplay = true
                return nil
            }
            if flags.isEmpty, self.state.isSelectionConfirmed {
                let ch = event.charactersIgnoringModifiers?.lowercased()
                switch ch {
                case "1": self.selectTool(.rectangle); return nil
                case "2": self.selectTool(.ellipse); return nil
                case "3": self.selectTool(.arrow); return nil
                case "4": self.selectTool(.pen); return nil
                case "5": self.selectTool(.highlighter); return nil
                case "6": self.selectTool(.text); return nil
                case "7": self.selectTool(.counter); return nil
                case "8": self.selectTool(.mosaic); return nil
                case "9": self.selectTool(.blur); return nil
                case "p":
                    self.pinAndClose(); return nil
                case "m":
                    self.state.toggleAutoPrivacy()
                    self.canvasView.needsDisplay = true
                    DispatchQueue.main.async { self.layoutToolbar() }
                    return nil
                case "o":
                    self.state.runOCR()
                    self.canvasView.needsDisplay = true
                    DispatchQueue.main.async { self.layoutToolbar() }
                    return nil
                default:
                    break
                }
            }
            return event
        }
    }
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Prevent AppKit from nudging fullscreen borderless overlays below the menu bar or notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
