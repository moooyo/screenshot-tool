import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import WeSnapCore

/// Fullscreen borderless overlay panel hosting the frozen GPU backdrop, `CaptureCanvasView`,
/// and the fullscreen transparent `CaptureHUDView` (`PassThroughHostingView`).
@MainActor
final class CaptureOverlayController: NSObject {
    private let state: CaptureSessionState
    private let panel: KeyablePanel
    private let backdropView: NSView
    private let canvasView: CaptureCanvasView
    private let hudHost: PassThroughHostingView<CaptureHUDView>
    private let hitStore = HUDHitRegionStore()
    private var keyMonitor: Any?

    var onFinish: (() -> Void)?
    var onSuccessFeedback: (() -> Void)?
    var onPinImage: ((CGImage, CGRect, Bool) -> Void)?
    var onStartLongScreenshot: ((CapturedDisplay, CGRect) -> Void)?

    init(display: CapturedDisplay, initialMode: CaptureMode = .capture) {
        self.state = CaptureSessionState(display: display, initialMode: initialMode)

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
        // Capture glass is always dark (01-foundation.md).
        p.appearance = NSAppearance(named: .darkAqua)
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

        // Compute safeTop and safeBottom from NSScreen.visibleFrame (02-capture.md).
        let screen = NSScreen.screens.first(where: { $0.frame == display.screenFrame }) ?? NSScreen.main
        let sf = display.screenFrame
        let vf = screen?.visibleFrame ?? sf
        let safeTop = max(12, sf.maxY - vf.maxY + 8)
        let safeBottom = max(10, vf.minY - sf.minY + 12)

        let placeholderHUD = CaptureHUDView(
            state: state,
            safeTop: safeTop,
            safeBottom: safeBottom,
            hitStore: hitStore,
            onCopy: {},
            onCopyRecognizedText: {},
            onSave: {},
            onPin: {},
            onStartLongScreenshot: {},
            onCancel: {},
            onNeedsRedraw: {}
        )
        let host = PassThroughHostingView(rootView: placeholderHUD, hitStore: hitStore)
        host.frame = CGRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        host.alphaValue = 0
        self.hudHost = host

        super.init()

        host.rootView = CaptureHUDView(
            state: state,
            safeTop: safeTop,
            safeBottom: safeBottom,
            hitStore: hitStore,
            onCopy: { [weak self] in self?.copyAndClose() },
            onCopyRecognizedText: { [weak self] in self?.copyRecognizedTextAndClose() },
            onSave: { [weak self] in self?.saveImage() },
            onPin: { [weak self] in self?.pinAndClose() },
            onStartLongScreenshot: { [weak self] in self?.switchToLongScreenshot() },
            onCancel: { [weak self] in self?.close() },
            onNeedsRedraw: { [weak self] in
                self?.canvasView.syncActiveTextEditorStyle()
                self?.canvasView.syncChromeLayers(animated: false)
                self?.canvasView.needsDisplay = true
            }
        )

        backdrop.addSubview(canvas)
        backdrop.addSubview(host)
        p.contentView = backdrop

        canvas.onStateChanged = { [weak self] in
            self?.canvasView.syncChromeLayers(animated: false)
        }
        state.onCanvasNeedsRedraw = { [weak self] in
            self?.canvasView.needsDisplay = true
        }
        canvas.onDoubleClickCopy = { [weak self] in
            if self?.state.mode == .long {
                self?.switchToLongScreenshot()
            } else {
                self?.copyAndClose()
            }
        }
    }

    func show() {
        // Order preserved (README.md): frozen backdrop -> orderFront -> activate -> fade in scrim 0.12s.
        canvasView.syncInitialMousePosition()
        panel.setFrame(state.display.screenFrame, display: true)
        canvasView.displayIfNeeded()
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        panel.makeFirstResponder(canvasView)
        installKeyMonitor()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            canvasView.animator().alphaValue = 1.0
            hudHost.animator().alphaValue = 1.0
        }
    }

    func close() {
        canvasView.commitPendingTextIfNeeded()
        canvasView.restoreSystemCursorIfNeeded()
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
        panel.orderOut(nil)
        onFinish?()
    }

    private func copyAndClose() {
        canvasView.commitPendingTextIfNeeded()
        if let img = state.finalRenderedImage(applyWindowMask: true) {
            ImageUtils.copyToPasteboard(img)
            CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
            onSuccessFeedback?()
        }
        close()
    }

    private func copyRecognizedTextAndClose() {
        if let txt = state.selectedOCRText() {
            ImageUtils.copyTextToPasteboard(txt)
            onSuccessFeedback?()
            close()
        }
    }

    private func saveImage() {
        canvasView.commitPendingTextIfNeeded()
        let settings = WeSnapSettings.shared
        // JPEG has no alpha channel: never clip corners when saving JPEG (02-capture.md).
        let isPNG = (settings.saveFormat == .png)

        if settings.autoSaveWithoutDialog {
            if let img = state.finalRenderedImage(applyWindowMask: isPNG),
               (try? settings.quickSave(img, prefix: "WeSnap")) != nil {
                CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
                onSuccessFeedback?()
                close()
                return
            }
        }

        // Temporarily lower overlay level so NSSavePanel appears cleanly above it.
        panel.level = .floating
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = isPNG ? [.png, .jpeg] : [.jpeg, .png]
        savePanel.directoryURL = settings.defaultSaveDirectory
        savePanel.nameFieldStringValue = settings.suggestedFilename(prefix: "WeSnap")

        let resp = savePanel.runModal()
        if resp == .OK, let url = savePanel.url {
            let ext = url.pathExtension.lowercased()
            let applyMask = (ext != "jpg" && ext != "jpeg")
            if let img = state.finalRenderedImage(applyWindowMask: applyMask) {
                try? ImageUtils.save(img, to: url)
                CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
                onSuccessFeedback?()
            }
            close()
        } else {
            panel.level = .screenSaver
        }
    }

    private func pinAndClose() {
        canvasView.commitPendingTextIfNeeded()
        let hasWindowRoundedAlpha = (state.snappedWindowAlphaMask != nil && state.snappedWindowRadius > 0)
        guard let img = state.finalRenderedImage(applyWindowMask: true),
              let sel = state.selectionRect else { return }
        CaptureHistoryStore.shared.recordAsync(image: img, kind: .screenshot)
        let sf = state.display.screenFrame
        let appKitRect = CGRect(
            x: sf.minX + sel.minX,
            y: sf.maxY - sel.maxY,
            width: sel.width,
            height: sel.height
        )
        close()
        onPinImage?(img, appKitRect, hasWindowRoundedAlpha)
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

            // Allow inline NSTextView / IME to handle all typing; Esc cancels only when IME has no marked text.
            if let tv = self.panel.firstResponder as? NSTextView {
                if event.keyCode == 53 && !tv.hasMarkedText() {
                    self.canvasView.cancelPendingTextIfNeeded()
                    return nil
                }
                return event
            }
            if self.canvasView.isEditingText {
                if event.keyCode == 53 {
                    self.canvasView.cancelPendingTextIfNeeded()
                    return nil
                }
                return event
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // Esc priority (02-capture.md): text commit -> exit recognizing -> cancel capture
            if event.keyCode == 53 {
                if self.state.stage == .recognizing {
                    self.state.exitRecognition()
                    self.canvasView.syncChromeLayers(animated: false)
                    self.canvasView.needsDisplay = true
                    return nil
                }
                self.close()
                return nil
            }

            // Tab switches Capture <-> Long Capture in selecting stage
            if event.keyCode == 48, flags.isEmpty, self.state.stage == .selecting {
                self.state.mode = (self.state.mode == .capture) ? .long : .capture
                return nil
            }

            // C copies pointer color hex in selecting stage without exiting
            if flags.isEmpty, self.state.stage == .selecting,
               event.charactersIgnoringModifiers?.lowercased() == "c" {
                self.canvasView.copyPointerColorHex()
                return nil
            }

            // Return / Enter
            if event.keyCode == 36 || event.keyCode == 76 {
                if self.state.stage == .editing {
                    if self.state.mode == .long {
                        self.switchToLongScreenshot()
                    } else {
                        self.copyAndClose()
                    }
                    return nil
                }
                if self.state.stage == .recognizing {
                    self.copyRecognizedTextAndClose()
                    return nil
                }
            }

            // Delete / Forward Delete removes selected annotation
            if (event.keyCode == 51 || event.keyCode == 117), flags.isEmpty, self.state.stage == .editing {
                if self.state.deleteSelectedAnnotation() {
                    self.canvasView.needsDisplay = true
                    return nil
                }
            }

            // Command shortcuts
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a":
                    if self.state.stage == .recognizing, let ocr = self.state.ocrResult {
                        self.state.selectedOCRLineIDs = Set(ocr.lines.map(\.id))
                        self.canvasView.needsDisplay = true
                        return nil
                    }
                case "c":
                    if self.state.stage == .recognizing {
                        self.copyRecognizedTextAndClose()
                        return nil
                    }
                    if self.state.stage == .editing, self.state.mode == .capture {
                        self.copyAndClose()
                        return nil
                    }
                case "s":
                    if self.state.stage == .editing, self.state.mode == .capture {
                        self.saveImage()
                        return nil
                    }
                case "z":
                    if self.state.stage == .editing {
                        self.state.undo()
                        self.canvasView.needsDisplay = true
                        return nil
                    }
                default:
                    break
                }
            }

            if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
                if self.state.stage == .editing {
                    self.state.redo()
                    self.canvasView.needsDisplay = true
                    return nil
                }
            }

            // Single-key shortcuts in editing stage (capture mode)
            if flags.isEmpty, self.state.stage == .editing, self.state.mode == .capture {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "1": self.state.toggleShapeGroup(); self.canvasView.needsDisplay = true; return nil
                case "2": self.state.toggleTool(.arrow); self.canvasView.needsDisplay = true; return nil
                case "3": self.state.toggleTool(.pen); self.canvasView.needsDisplay = true; return nil
                case "4": self.state.toggleTool(.highlighter); self.canvasView.needsDisplay = true; return nil
                case "5": self.state.toggleTool(.text); self.canvasView.needsDisplay = true; return nil
                case "6": self.state.toggleTool(.counter); self.canvasView.needsDisplay = true; return nil
                case "7": self.state.toggleRedactGroup(); self.canvasView.needsDisplay = true; return nil
                case "o":
                    self.state.runRecognition()
                    self.canvasView.needsDisplay = true
                    return nil
                case "l":
                    self.switchToLongScreenshot()
                    return nil
                case "p":
                    self.pinAndClose()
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
