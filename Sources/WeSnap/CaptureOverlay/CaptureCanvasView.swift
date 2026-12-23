import AppKit
import CoreGraphics
import QuartzCore
import WeSnapCore

/// High-frame-rate flipped AppKit canvas managing:
/// - Layer-backed dimming scrim & spring-animated green corner brackets (`CAShapeLayer`)
/// - Whole-edge + corner resize hit-testing (9pt tolerance, corners prioritized)
/// - Custom crosshair & circular 132pt sRGB pixel magnifier loupe + color copy (`C`)
/// - Live vector/redaction drawing using the exact same `AnnotationRenderer` path as export
/// - Annotation selection box, drag-to-move, and mouseUp inline IME-safe text input
/// - Interactive OCR line highlights & QR bounding boxes
final class CaptureCanvasView: NSView, NSTextViewDelegate {
    let state: CaptureSessionState
    var onStateChanged: (() -> Void)?
    var onDoubleClickCopy: (() -> Void)?

    private enum DragMode {
        case none
        case creatingSelection(origin: CGPoint)
        case movingSelection(startMouse: CGPoint, lastRect: CGRect)
        case resizingSelection(handle: Handle, origRect: CGRect, lastRect: CGRect)
        case drawingAnnotation(startViewPt: CGPoint, isPrivacyToggleCandidate: Bool)
        case movingAnnotation(id: UUID, startPx: CGPoint, snapshot: [AnnotationItem])
        case marqueeSelectingOCR(origin: CGPoint, additive: Bool)
    }

    private enum Handle {
        case tl, t, tr, r, br, b, bl, l
    }

    // Layer-backed chrome for Core Animation window-snap spring glides
    private let scrimLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let cornersLayer = CAShapeLayer()
    private let gripsLayer = CAShapeLayer()
    private var lastAnimatedChromeRect: CGRect?
    private var lastAnimatedChromeRadius: CGFloat = 0

    private var dragMode: DragMode = .none
    private(set) var mouseLocation: CGPoint = .zero
    private var initialMouseLocation: CGPoint?
    private var hasMovedMouse: Bool = false
    private var isMouseInside: Bool = false
    private var cursorHidden: Bool = false

    private var activeDraftAnnotation: AnnotationItem?
    private var ocrMarqueeRect: CGRect?
    private var pendingTextClick: (viewPt: CGPoint, pixelPt: CGPoint)?
    private var pendingExistingTextEdit: AnnotationItem?
    private var activeTextEditor: InlineTextEditorView?
    private var activeTextOriginPx: CGPoint = .zero
    private var editingExistingText: (id: UUID, snapshot: [AnnotationItem])?
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(frame: CGRect, state: CaptureSessionState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupChromeLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupChromeLayers() {
        scrimLayer.fillRule = .evenOdd
        scrimLayer.fillColor = WSTheme.captureScrimNS.cgColor
        scrimLayer.frame = bounds
        scrimLayer.zPosition = -10

        borderLayer.fillColor = nil
        borderLayer.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        borderLayer.lineWidth = 1.0 / max(1, state.display.scaleFactor)
        borderLayer.frame = bounds
        borderLayer.zPosition = 20

        cornersLayer.fillColor = nil
        cornersLayer.strokeColor = WSTheme.selectionGreenNS.cgColor
        cornersLayer.lineWidth = 3.5
        cornersLayer.lineCap = .round
        cornersLayer.shadowColor = NSColor.black.cgColor
        cornersLayer.shadowOpacity = 0.45
        cornersLayer.shadowRadius = 1.0
        cornersLayer.shadowOffset = .zero
        cornersLayer.frame = bounds
        cornersLayer.zPosition = 22

        gripsLayer.fillColor = NSColor.white.cgColor
        gripsLayer.shadowColor = NSColor.black.cgColor
        gripsLayer.shadowOpacity = 0.35
        gripsLayer.shadowRadius = 1.5
        gripsLayer.shadowOffset = .zero
        gripsLayer.frame = bounds
        gripsLayer.zPosition = 23

        layer?.addSublayer(scrimLayer)
        layer?.addSublayer(borderLayer)
        layer?.addSublayer(cornersLayer)
        layer?.addSublayer(gripsLayer)
    }

    override func layout() {
        super.layout()
        scrimLayer.frame = bounds
        borderLayer.frame = bounds
        cornersLayer.frame = bounds
        gripsLayer.frame = bounds
        syncChromeLayers(animated: false)
    }

    // MARK: - Cursor Management

    func updateCursorVisibility() {
        let shouldHide = isMouseInside && state.stage == .selecting
        if shouldHide && !cursorHidden {
            NSCursor.hide()
            cursorHidden = true
        } else if !shouldHide && cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }

    func restoreSystemCursorIfNeeded() {
        if cursorHidden {
            NSCursor.unhide()
            cursorHidden = false
        }
    }

    /// Records launch pointer without snapping yet; snapping & loupe activate on first pointer movement.
    func syncInitialMousePosition() {
        let globalMouse = NSEvent.mouseLocation
        let sf = state.display.screenFrame
        let local = CGPoint(x: globalMouse.x - sf.minX, y: sf.maxY - globalMouse.y)
        initialMouseLocation = local
        hasMovedMouse = false
        state.hoveredWindow = nil
        if bounds.contains(local) {
            isMouseInside = true
            mouseLocation = local
        }
        updateCursorVisibility()
        syncChromeLayers(animated: false)
        needsDisplay = true
    }

    /// Samples the current pixel color under the pointer as `#RRGGBB` in sRGB.
    func currentPointerColorHex() -> (hex: String, nsColor: NSColor, pixelPoint: (Int, Int))? {
        let s = state.display.scaleFactor
        let img = state.display.image
        let pxX = max(0, min(img.width - 1, Int((mouseLocation.x * s).rounded())))
        let pxY = max(0, min(img.height - 1, Int((mouseLocation.y * s).rounded())))
        guard let pixelCrop = img.cropping(to: CGRect(x: pxX, y: pxY, width: 1, height: 1)) else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(pixelCrop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let hex = String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
        let col = NSColor(
            srgbRed: CGFloat(rgba[0]) / 255.0,
            green: CGFloat(rgba[1]) / 255.0,
            blue: CGFloat(rgba[2]) / 255.0,
            alpha: 1.0
        )
        return (hex, col, (pxX, pxY))
    }

    func copyPointerColorHex() {
        guard state.stage == .selecting, let info = currentPointerColorHex() else { return }
        ImageUtils.copyTextToPasteboard(info.hex)
        if WeSnapSettings.shared.showMagnifier {
            state.showCopiedColorFeedback(info.hex)
        } else {
            state.showTransientBanner(L10n.tr("capture.color.copied", info.hex), duration: 0.9)
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingAreaRef = ta
    }

    // MARK: - Inline Text Input (Frosted Adaptive Multi-Line WYSIWYG)

    var isEditingText: Bool { activeTextEditor != nil }

    func commitPendingTextIfNeeded() {
        guard let editor = activeTextEditor else { return }
        let raw = editor.textView.string
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        editor.removeFromSuperview()
        activeTextEditor = nil

        if let existing = editingExistingText {
            editingExistingText = nil
            state.commitEditedTextAnnotation(
                originalID: existing.id,
                fromSnapshot: existing.snapshot,
                newText: trimmed,
                color: state.color(for: .text),
                lineWidth: state.pixelWidth(for: .text),
                originPx: activeTextOriginPx
            )
            onStateChanged?()
        } else if !trimmed.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                color: state.color(for: .text),
                lineWidth: state.pixelWidth(for: .text),
                startPoint: activeTextOriginPx,
                endPoint: activeTextOriginPx,
                text: trimmed
            )
            state.addAnnotation(item)
            onStateChanged?()
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func cancelPendingTextIfNeeded() {
        guard let editor = activeTextEditor else { return }
        editor.removeFromSuperview()
        activeTextEditor = nil
        if let existing = editingExistingText {
            editingExistingText = nil
            state.restoreSnapshotInPlace(existing.snapshot)
            onStateChanged?()
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private var activeTextBackgroundIsDark: Bool = false

    /// Synchronizes live text editor color, font size, frosted tint, and bounding size
    /// whenever the user picks a different swatch or size dot in the Text property strip.
    func syncActiveTextEditorStyle() {
        guard let editor = activeTextEditor else { return }
        if state.activeTool != .text {
            commitPendingTextIfNeeded()
            return
        }
        let color = state.color(for: .text)
        let fontSizePt = state.pixelWidth(for: .text) / max(1, state.display.scaleFactor)
        editor.applyStyle(color: color, fontSizePt: fontSizePt, backgroundIsDark: activeTextBackgroundIsDark)
        layoutActiveTextEditor()
    }

    private func beginInlineTextInput(
        atViewPoint pt: CGPoint,
        selectionPixelPoint px: CGPoint,
        initialText: String = ""
    ) {
        let color = state.color(for: .text)
        let fontSizePt = state.pixelWidth(for: .text) / max(1, state.display.scaleFactor)

        let sel = state.selectionRect ?? bounds
        let padH = InlineTextEditorView.padH
        let padV = InlineTextEditorView.padV
        let minGlyphX = sel.minX + 4
        let maxGlyphX = max(minGlyphX, sel.maxX - 40)
        let minGlyphY = sel.minY + 4
        let maxGlyphY = max(minGlyphY, sel.maxY - fontSizePt - 8)
        let clampedGlyphPt = CGPoint(
            x: min(max(pt.x, minGlyphX), maxGlyphX),
            y: min(max(pt.y, minGlyphY), maxGlyphY)
        )

        activeTextBackgroundIsDark = isBackdropDark(nearViewPoint: clampedGlyphPt)
        let editor = InlineTextEditorView(
            color: color,
            fontSizePt: fontSizePt,
            initialText: initialText,
            backgroundIsDark: activeTextBackgroundIsDark
        )
        editor.textView.delegate = self
        editor.textView.onCommit = { [weak self] in
            self?.commitPendingTextIfNeeded()
        }
        editor.textView.onCancel = { [weak self] in
            self?.cancelPendingTextIfNeeded()
        }
        editor.textView.onContentChanged = { [weak self] in
            self?.layoutActiveTextEditor()
        }

        editor.frame = CGRect(
            x: clampedGlyphPt.x - padH,
            y: clampedGlyphPt.y - padV,
            width: 48,
            height: fontSizePt + padV * 2 + 4
        )
        addSubview(editor)
        activeTextEditor = editor
        activeTextOriginPx = toSelectionPixelPoint(clampedGlyphPt, selection: sel)
        layoutActiveTextEditor()

        window?.makeFirstResponder(editor.textView)
        editor.textView.setSelectedRange(NSRange(location: (editor.textView.string as NSString).length, length: 0))
    }

    /// Samples a tiny patch of the frozen display backdrop behind the text insertion point
    /// so the frosted editing box automatically uses light frost on bright pages and dark frost on dark IDEs.
    private func isBackdropDark(nearViewPoint viewPt: CGPoint) -> Bool {
        let img = state.display.image
        let s = state.display.scaleFactor
        let cx = max(0, min(img.width - 1, Int((viewPt.x * s).rounded())))
        let cy = max(0, min(img.height - 1, Int((viewPt.y * s).rounded())))
        let patchW = min(16, img.width - cx)
        let patchH = min(16, img.height - cy)
        guard patchW > 0, patchH > 0,
              let cropped = img.cropping(to: CGRect(x: cx, y: cy, width: patchW, height: patchH)) else {
            return false
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let luma = (0.2126 * Double(rgba[0]) + 0.7152 * Double(rgba[1]) + 0.0722 * Double(rgba[2])) / 255.0
        return luma < 0.50
    }

    private func beginEditingExistingText(_ item: AnnotationItem) {
        guard let sel = state.selectionRect else { return }
        let s = max(1, state.display.scaleFactor)
        state.activeTool = .text
        state.currentToolColor = item.color
        state.currentSizeTier = AnnotationSizeTier.closest(pixelWidth: item.lineWidth, tool: .text, scaleFactor: s)
        let snapshot = state.hideAnnotationForEditing(id: item.id)
        editingExistingText = (id: item.id, snapshot: snapshot)

        let viewPt = CGPoint(
            x: sel.minX + item.startPoint.x / s,
            y: sel.minY + item.startPoint.y / s
        )
        beginInlineTextInput(atViewPoint: viewPt, selectionPixelPoint: item.startPoint, initialText: item.text)
        onStateChanged?()
    }

    private func layoutActiveTextEditor() {
        guard let editor = activeTextEditor else { return }
        let sel = state.selectionRect ?? bounds
        let padH = InlineTextEditorView.padH
        let glyphX = editor.frame.origin.x + padH
        let maxTextW = max(64, sel.maxX - glyphX - padH - 4)
        editor.resizeToFit(maxTextWidth: maxTextW)
    }

    func textDidChange(_ notification: Notification) {
        layoutActiveTextEditor()
    }

    // MARK: - Chrome Layer Sync & Spring Animation

    func syncChromeLayers(animated: Bool) {
        let activeRect: CGRect?
        let cornerRadius: CGFloat
        let showGrips: Bool

        if let sel = state.selectionRect, sel.width >= 2, sel.height >= 2 {
            activeRect = sel
            cornerRadius = state.snappedWindowRadius
            showGrips = (state.stage == .editing)
        } else if let win = state.hoveredWindow {
            activeRect = win.frame
            cornerRadius = win.isClippedByDisplay ? 0 : ScreenCaptureService.defaultWindowCornerRadius
            showGrips = false
        } else {
            activeRect = nil
            cornerRadius = 0
            showGrips = false
        }

        let scrimPath = makeScrimPath(hole: activeRect, radius: cornerRadius)
        let borderPath = activeRect.map { makeBorderPath(rect: $0, radius: cornerRadius) }
        let cornersPath = activeRect.map { makeCornersPath(rect: $0, radius: cornerRadius) }
        let gripsPath = (showGrips ? activeRect : nil).map { makeGripsPath(rect: $0) }

        let shouldAnimate = animated
            && activeRect != nil
            && lastAnimatedChromeRect != nil
            && activeRect != lastAnimatedChromeRect

        if shouldAnimate && !WSTheme.reduceMotion {
            animatePath(on: scrimLayer, to: scrimPath)
            if let bp = borderPath { animatePath(on: borderLayer, to: bp) }
            if let cp = cornersPath { animatePath(on: cornersLayer, to: cp) }
        } else if shouldAnimate && WSTheme.reduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            scrimLayer.path = scrimPath
            borderLayer.path = borderPath
            cornersLayer.path = cornersPath
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            scrimLayer.path = scrimPath
            borderLayer.path = borderPath
            cornersLayer.path = cornersPath
            CATransaction.commit()
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gripsLayer.path = gripsPath
        CATransaction.commit()

        lastAnimatedChromeRect = activeRect
        lastAnimatedChromeRadius = cornerRadius
    }

    private func animatePath(on shapeLayer: CAShapeLayer, to newPath: CGPath) {
        let fromPath = shapeLayer.presentation()?.path ?? shapeLayer.path
        shapeLayer.path = newPath
        guard let fromPath else { return }
        let anim = CASpringAnimation(keyPath: "path")
        anim.fromValue = fromPath
        anim.toValue = newPath
        anim.mass = 1.0
        anim.stiffness = 380
        anim.damping = 30
        anim.duration = 0.26
        shapeLayer.add(anim, forKey: "snapGlide")
    }

    private func makeScrimPath(hole: CGRect?, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.addRect(bounds)
        if let r = hole, r.width >= 2, r.height >= 2 {
            let cr = min(radius, min(r.width, r.height) / 2)
            if cr > 0.5 {
                p.addPath(CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil))
            } else {
                p.addRect(r)
            }
        }
        return p
    }

    private func makeBorderPath(rect: CGRect, radius: CGFloat) -> CGPath {
        let cr = min(radius, min(rect.width, rect.height) / 2)
        if cr > 0.5 {
            return CGPath(roundedRect: rect, cornerWidth: cr, cornerHeight: cr, transform: nil)
        }
        return CGPath(rect: rect, transform: nil)
    }

    /// Four rounded corner brackets centered 3pt outside the selection (02-capture.md).
    private func makeCornersPath(rect: CGRect, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        let out = rect.insetBy(dx: -3, dy: -3)
        let arcR = radius + 3
        let maxArc = min(out.width, out.height) / 2
        let R = min(arcR, maxArc)
        let L = min(13, max(4, min(rect.width, rect.height) / 3 - arcR))

        // Top-left
        p.move(to: CGPoint(x: out.minX, y: out.minY + R + L))
        p.addLine(to: CGPoint(x: out.minX, y: out.minY + R))
        p.addArc(center: CGPoint(x: out.minX + R, y: out.minY + R), radius: R, startAngle: .pi, endAngle: -.pi / 2, clockwise: false)
        p.addLine(to: CGPoint(x: out.minX + R + L, y: out.minY))

        // Top-right
        p.move(to: CGPoint(x: out.maxX - R - L, y: out.minY))
        p.addLine(to: CGPoint(x: out.maxX - R, y: out.minY))
        p.addArc(center: CGPoint(x: out.maxX - R, y: out.minY + R), radius: R, startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: out.maxX, y: out.minY + R + L))

        // Bottom-right
        p.move(to: CGPoint(x: out.maxX, y: out.maxY - R - L))
        p.addLine(to: CGPoint(x: out.maxX, y: out.maxY - R))
        p.addArc(center: CGPoint(x: out.maxX - R, y: out.maxY - R), radius: R, startAngle: 0, endAngle: .pi / 2, clockwise: false)
        p.addLine(to: CGPoint(x: out.maxX - R - L, y: out.maxY))

        // Bottom-left
        p.move(to: CGPoint(x: out.minX + R + L, y: out.maxY))
        p.addLine(to: CGPoint(x: out.minX + R, y: out.maxY))
        p.addArc(center: CGPoint(x: out.minX + R, y: out.maxY - R), radius: R, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
        p.addLine(to: CGPoint(x: out.minX, y: out.maxY - R - L))

        return p
    }

    /// Four 26 × 4 white edge midpoint grip pills 1pt outside each edge (02-capture.md).
    private func makeGripsPath(rect: CGRect) -> CGPath {
        let p = CGMutablePath()
        let len: CGFloat = 26
        let thick: CGFloat = 4
        let gap: CGFloat = 1
        if rect.width >= 60 {
            let topGrip = CGRect(x: rect.midX - len / 2, y: rect.minY - gap - thick, width: len, height: thick)
            let botGrip = CGRect(x: rect.midX - len / 2, y: rect.maxY + gap, width: len, height: thick)
            p.addPath(CGPath(roundedRect: topGrip, cornerWidth: 2, cornerHeight: 2, transform: nil))
            p.addPath(CGPath(roundedRect: botGrip, cornerWidth: 2, cornerHeight: 2, transform: nil))
        }
        if rect.height >= 60 {
            let leftGrip = CGRect(x: rect.minX - gap - thick, y: rect.midY - len / 2, width: thick, height: len)
            let rightGrip = CGRect(x: rect.maxX + gap, y: rect.midY - len / 2, width: thick, height: len)
            p.addPath(CGPath(roundedRect: leftGrip, cornerWidth: 2, cornerHeight: 2, transform: nil))
            p.addPath(CGPath(roundedRect: rightGrip, cornerWidth: 2, cornerHeight: 2, transform: nil))
        }
        return p
    }

    // MARK: - Mouse Events

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt
        markMouseMovedIfNeeded(to: pt)
        updateCursorVisibility()
        if hasMovedMouse {
            updateHoverWindow()
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        updateCursorVisibility()
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt
        markMouseMovedIfNeeded(to: pt)
        updateCursorVisibility()
        if hasMovedMouse && state.stage == .selecting {
            updateHoverWindow()
            needsDisplay = true
        }
    }

    private func markMouseMovedIfNeeded(to pt: CGPoint) {
        guard !hasMovedMouse else { return }
        if let origin = initialMouseLocation {
            if hypot(pt.x - origin.x, pt.y - origin.y) >= 3 {
                hasMovedMouse = true
            }
        } else {
            hasMovedMouse = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let wasEditingText = isEditingText
        commitPendingTextIfNeeded()
        pendingTextClick = nil
        pendingExistingTextEdit = nil
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt

        if wasEditingText && state.activeTool == .text {
            // Clicking outside while actively typing commits cleanly without spawning a new box immediately.
            return
        }

        if state.stage == .selecting {
            dragMode = .creatingSelection(origin: pt)
            state.selectionRect = CGRect(origin: pt, size: .zero)
            state.clearSnappedWindow()
            syncChromeLayers(animated: false)
            needsDisplay = true
            return
        }

        guard let sel = state.selectionRect else { return }

        // Recognizing stage: OCR line click / double-click / drag marquee
        if state.stage == .recognizing, sel.contains(pt), let ocr = state.ocrResult {
            let px = toSelectionPixelPoint(pt, selection: sel)
            if event.clickCount == 2,
               let hit = ocr.lines.first(where: { $0.rect.insetBy(dx: -4 * state.display.scaleFactor, dy: -4 * state.display.scaleFactor).contains(px) }) {
                ImageUtils.copyTextToPasteboard(hit.text)
                state.selectedOCRLineIDs = [hit.id]
                needsDisplay = true
                return
            }
            let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            dragMode = .marqueeSelectingOCR(origin: pt, additive: additive)
            ocrMarqueeRect = CGRect(origin: pt, size: .zero)
            needsDisplay = true
            return
        }

        // Whole-edge & corner resize hit-test (corners prioritized)
        if state.stage == .editing, let handle = hitTestHandle(at: pt, selection: sel) {
            dragMode = .resizingSelection(handle: handle, origRect: sel, lastRect: sel)
            return
        }

        // Editing stage interactions inside selection
        if state.stage == .editing, sel.contains(pt) {
            let px = toSelectionPixelPoint(pt, selection: sel)

            // Double-clicking an existing text annotation re-opens it for in-place editing.
            if event.clickCount == 2,
               let hit = state.hitTestAnnotation(atSelectionPixelPoint: px),
               hit.tool == .text {
                pendingExistingTextEdit = hit
                return
            }

            // If pressing inside the currently selected annotation, move it (regardless of active tool).
            if let selID = state.selectedAnnotationID,
               let item = state.annotations.first(where: { $0.id == selID }) {
                let s = state.display.scaleFactor
                let box = AnnotationRenderer.boundingBox(for: item, scaleFactor: s).insetBy(dx: -7 * s, dy: -7 * s)
                if box.contains(px) {
                    dragMode = .movingAnnotation(id: selID, startPx: px, snapshot: state.snapshotBeforeMove())
                    return
                }
            }

            if state.activeTool == .none {
                // Double-click empty area -> copy & finish
                if let hit = state.hitTestAnnotation(atSelectionPixelPoint: px) {
                    state.selectedAnnotationID = hit.id
                    dragMode = .movingAnnotation(id: hit.id, startPx: px, snapshot: state.snapshotBeforeMove())
                    onStateChanged?()
                    needsDisplay = true
                    return
                }
                if state.privacyActive, state.togglePrivacyRegion(at: px) {
                    state.selectedAnnotationID = nil
                    onStateChanged?()
                    needsDisplay = true
                    return
                }
                if event.clickCount == 2 {
                    onDoubleClickCopy?()
                    return
                }
                state.selectedAnnotationID = nil
                dragMode = .movingSelection(startMouse: pt, lastRect: sel)
                onStateChanged?()
                needsDisplay = true
                return
            }

            // Active drawing tool
            state.selectedAnnotationID = nil
            if state.activeTool == .counter {
                let item = AnnotationItem(
                    tool: .counter,
                    color: state.color(for: .counter),
                    lineWidth: state.pixelWidth(for: .counter),
                    startPoint: px,
                    endPoint: px,
                    counterNumber: state.nextCounter
                )
                state.addAnnotation(item)
                onStateChanged?()
                needsDisplay = true
                return
            }
            if state.activeTool == .text {
                // Clicking directly on an existing text annotation re-opens it in place; clicking empty canvas creates a new box.
                if let hit = state.hitTestAnnotation(atSelectionPixelPoint: px), hit.tool == .text {
                    pendingExistingTextEdit = hit
                    return
                }
                // Defer NSTextView creation until mouseUp so focus is not stolen by the click lifecycle.
                pendingTextClick = (pt, px)
                return
            }

            var draft = AnnotationItem(
                tool: state.activeTool,
                color: state.color(for: state.activeTool),
                lineWidth: state.pixelWidth(for: state.activeTool),
                startPoint: px,
                endPoint: px
            )
            if state.activeTool == .pen || state.activeTool == .highlighter || state.activeTool.isRedactionTool {
                draft.points = [px]
            }
            let canTogglePrivacy = state.activeTool.isRedactionTool && state.privacyActive
            activeDraftAnnotation = draft
            dragMode = .drawingAnnotation(startViewPt: pt, isPrivacyToggleCandidate: canTogglePrivacy)
            needsDisplay = true
            return
        }

        // Clicking outside selection deselects any selected annotation.
        if state.selectedAnnotationID != nil {
            state.selectedAnnotationID = nil
            onStateChanged?()
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocation = pt

        switch dragMode {
        case .creatingSelection(let origin):
            state.selectionRect = CGRect(
                x: min(origin.x, pt.x),
                y: min(origin.y, pt.y),
                width: abs(pt.x - origin.x),
                height: abs(pt.y - origin.y)
            )
            syncChromeLayers(animated: false)
            onStateChanged?()
            needsDisplay = true

        case .movingSelection(let startMouse, let lastRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var moved = lastRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(0, min(bounds.width - moved.width, moved.origin.x))
            moved.origin.y = max(0, min(bounds.height - moved.height, moved.origin.y))
            state.handleSelectionChanged(from: lastRect, to: moved)
            dragMode = .movingSelection(startMouse: pt, lastRect: moved)
            syncChromeLayers(animated: false)
            onStateChanged?()
            needsDisplay = true

        case .resizingSelection(let handle, let orig, let lastRect):
            let next = resizedRect(orig: orig, handle: handle, to: pt)
            state.handleSelectionChanged(from: lastRect, to: next)
            dragMode = .resizingSelection(handle: handle, origRect: orig, lastRect: next)
            syncChromeLayers(animated: false)
            onStateChanged?()
            needsDisplay = true

        case .movingAnnotation(let id, let startPx, let snapshot):
            guard let sel = state.selectionRect else { return }
            let curPx = toSelectionPixelPoint(pt, selection: sel)
            let delta = CGPoint(x: curPx.x - startPx.x, y: curPx.y - startPx.y)
            state.moveAnnotationInPlace(id: id, fromSnapshot: snapshot, pixelDelta: delta)
            needsDisplay = true

        case .marqueeSelectingOCR(let origin, let additive):
            guard let sel = state.selectionRect else { return }
            let clamped = CGPoint(x: max(sel.minX, min(sel.maxX, pt.x)), y: max(sel.minY, min(sel.maxY, pt.y)))
            let rect = CGRect(
                x: min(origin.x, clamped.x),
                y: min(origin.y, clamped.y),
                width: abs(clamped.x - origin.x),
                height: abs(clamped.y - origin.y)
            )
            ocrMarqueeRect = rect
            if rect.width >= 6 || rect.height >= 6 {
                let s = state.display.scaleFactor
                let rectPx = CGRect(
                    x: (rect.minX - sel.minX) * s,
                    y: (rect.minY - sel.minY) * s,
                    width: rect.width * s,
                    height: rect.height * s
                )
                state.selectOCRLines(inSelectionPixelRect: rectPx, additive: additive)
            }
            needsDisplay = true

        case .drawingAnnotation(let startViewPt, let canToggle):
            guard let sel = state.selectionRect, var draft = activeDraftAnnotation else { return }
            let clamped = CGPoint(
                x: max(sel.minX, min(sel.maxX, pt.x)),
                y: max(sel.minY, min(sel.maxY, pt.y))
            )
            let px = toSelectionPixelPoint(clamped, selection: sel)
            draft.endPoint = px
            if draft.tool == .pen || draft.tool == .highlighter || (draft.tool.isRedactionTool && !event.modifierFlags.contains(.shift)) {
                draft.points.append(px)
            } else if draft.tool.isRedactionTool {
                draft.points.removeAll()
            }
            activeDraftAnnotation = draft
            if canToggle && hypot(pt.x - startViewPt.x, pt.y - startViewPt.y) >= 3 {
                dragMode = .drawingAnnotation(startViewPt: startViewPt, isPrivacyToggleCandidate: false)
            }
            needsDisplay = true

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocation = pt

        if let existingText = pendingExistingTextEdit {
            pendingExistingTextEdit = nil
            beginEditingExistingText(existingText)
            return
        }

        if let textClick = pendingTextClick {
            pendingTextClick = nil
            beginInlineTextInput(atViewPoint: textClick.viewPt, selectionPixelPoint: textClick.pixelPt)
            return
        }

        switch dragMode {
        case .creatingSelection:
            if let sel = state.selectionRect, sel.width >= 6 && sel.height >= 6 {
                state.confirmFreeformSelection(sel)
            } else if let win = state.hoveredWindow {
                state.confirmWindowSelection(win)
            } else {
                state.selectionRect = nil
            }
            updateCursorVisibility()
            syncChromeLayers(animated: false)
            onStateChanged?()

        case .marqueeSelectingOCR(let origin, _):
            if let sel = state.selectionRect,
               let rect = ocrMarqueeRect,
               rect.width < 6 && rect.height < 6,
               let ocr = state.ocrResult {
                let px = toSelectionPixelPoint(origin, selection: sel)
                let pad = 4 * state.display.scaleFactor
                if let hit = ocr.lines.first(where: { $0.rect.insetBy(dx: -pad, dy: -pad).contains(px) }) {
                    if state.selectedOCRLineIDs.contains(hit.id) {
                        state.selectedOCRLineIDs.remove(hit.id)
                    } else {
                        state.selectedOCRLineIDs.insert(hit.id)
                    }
                }
            }
            ocrMarqueeRect = nil

        case .drawingAnnotation(let startViewPt, let isPrivacyCandidate):
            let isClick = hypot(pt.x - startViewPt.x, pt.y - startViewPt.y) < 3
            if isPrivacyCandidate, isClick, let sel = state.selectionRect {
                let px = toSelectionPixelPoint(pt, selection: sel)
                _ = state.togglePrivacyRegion(at: px)
            } else if let draft = activeDraftAnnotation {
                let valid = draft.points.count >= 2 || draft.normalizedRect.width >= 3 || draft.normalizedRect.height >= 3
                if valid {
                    state.addAnnotation(draft)
                } else if isClick, let sel = state.selectionRect {
                    let px = toSelectionPixelPoint(pt, selection: sel)
                    if let hit = state.hitTestAnnotation(atSelectionPixelPoint: px) {
                        state.selectedAnnotationID = hit.id
                    }
                }
            }
            activeDraftAnnotation = nil
            onStateChanged?()

        case .movingAnnotation(_, _, let snapshot):
            state.commitMove(fromSnapshot: snapshot)
            onStateChanged?()

        case .movingSelection, .resizingSelection:
            state.refreshPreview()
            state.rerunPrivacyAfterSelectionChangeIfNeeded()
            syncChromeLayers(animated: false)
            onStateChanged?()

        case .none:
            break
        }
        dragMode = .none
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Rendered selection preview + draft annotation + selection box + privacy/OCR/QR overlays
        if let sel = state.selectionRect, sel.width >= 2, sel.height >= 2 {
            ctx.saveGState()
            let cr = min(state.snappedWindowRadius, min(sel.width, sel.height) / 2)
            if cr > 0.5 {
                ctx.addPath(CGPath(roundedRect: sel, cornerWidth: cr, cornerHeight: cr, transform: nil))
                ctx.clip()
            } else {
                ctx.clip(to: sel)
            }

            if let preview = state.renderedSelectionPreview {
                drawCGImage(preview, in: sel, ctx: ctx)
            }

            if let draft = activeDraftAnnotation {
                drawDraftAnnotation(draft, inSelection: sel, ctx: ctx)
            }

            // Disabled privacy regions get 1.5pt white dashed outline (02-capture.md)
            if state.privacyActive {
                let s = state.display.scaleFactor
                for reg in state.privacyRegions where !reg.enabled {
                    let r = CGRect(
                        x: sel.minX + reg.rect.minX / s,
                        y: sel.minY + reg.rect.minY / s,
                        width: reg.rect.width / s,
                        height: reg.rect.height / s
                    )
                    ctx.saveGState()
                    ctx.setLineWidth(1.5)
                    ctx.setLineDash(phase: 0, lengths: [4, 3])
                    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
                    ctx.stroke(r)
                    ctx.restoreGState()
                }
            }

            // OCR selectable text line highlights (02-capture.md: expand 3x1, radius 5)
            if state.stage == .recognizing, let ocr = state.ocrResult {
                let s = state.display.scaleFactor
                for line in ocr.lines {
                    let r = CGRect(
                        x: sel.minX + line.rect.minX / s - 3,
                        y: sel.minY + line.rect.minY / s - 1,
                        width: line.rect.width / s + 6,
                        height: line.rect.height / s + 2
                    )
                    let isSelected = state.selectedOCRLineIDs.contains(line.id)
                    let path = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
                    ctx.saveGState()
                    if isSelected {
                        ctx.setFillColor(NSColor(srgbRed: 10 / 255.0, green: 132 / 255.0, blue: 1.0, alpha: 0.30).cgColor)
                        ctx.addPath(path)
                        ctx.fillPath()
                    } else {
                        ctx.setStrokeColor(NSColor(srgbRed: 10 / 255.0, green: 132 / 255.0, blue: 1.0, alpha: 0.85).cgColor)
                        ctx.setLineWidth(1.0 / s)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                    ctx.restoreGState()
                }

                if let mq = ocrMarqueeRect, mq.width >= 4 || mq.height >= 4 {
                    ctx.saveGState()
                    ctx.setFillColor(NSColor(srgbRed: 10 / 255.0, green: 132 / 255.0, blue: 1.0, alpha: 0.14).cgColor)
                    ctx.fill(mq)
                    ctx.setStrokeColor(NSColor(srgbRed: 10 / 255.0, green: 132 / 255.0, blue: 1.0, alpha: 0.95).cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.setLineDash(phase: 0, lengths: [4, 3])
                    ctx.stroke(mq)
                    ctx.restoreGState()
                }
            }

            // QR bounding boxes: #FFD60A 2.5pt stroke, cornerRadius 10 (02-capture.md)
            if state.stage == .recognizing, !state.qrDetections.isEmpty {
                let s = state.display.scaleFactor
                for qr in state.qrDetections {
                    let r = CGRect(
                        x: sel.minX + qr.rect.minX / s,
                        y: sel.minY + qr.rect.minY / s,
                        width: qr.rect.width / s,
                        height: qr.rect.height / s
                    )
                    ctx.saveGState()
                    ctx.setStrokeColor(WSTheme.qrYellowNS.cgColor)
                    ctx.setLineWidth(2.5)
                    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 10, cornerHeight: 10, transform: nil))
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }

            ctx.restoreGState()

            // Selected annotation outline (outside clip so 7pt expansion is never cut off)
            if state.stage == .editing,
               let selID = state.selectedAnnotationID,
               let item = state.annotations.first(where: { $0.id == selID }) {
                drawSelectedAnnotationBox(for: item, inSelection: sel, ctx: ctx)
            }
        }

        // 2. Selecting-stage custom crosshair & optional circular magnifier loupe
        if isMouseInside && state.stage == .selecting {
            if WeSnapSettings.shared.showMagnifier && (hasMovedMouse || isCreatingSelection) {
                drawCircularMagnifier(at: mouseLocation, ctx: ctx)
            }
            drawCrosshair(at: mouseLocation, ctx: ctx)
        }
    }

    private var isCreatingSelection: Bool {
        if case .creatingSelection = dragMode { return true }
        return false
    }

    private func drawCGImage(_ img: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    private func drawDraftAnnotation(_ item: AnnotationItem, inSelection sel: CGRect, ctx: CGContext) {
        let s = state.display.scaleFactor
        ctx.saveGState()
        ctx.translateBy(x: sel.minX, y: sel.minY)
        ctx.scaleBy(x: 1.0 / s, y: 1.0 / s)

        if item.tool.isRedactionTool {
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if item.tool == .solidMask {
                ctx.setFillColor(RGBAColor.inkBlack.cgColor)
                ctx.setStrokeColor(RGBAColor.inkBlack.cgColor)
            } else {
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            }
            if item.points.count >= 2 {
                ctx.setLineWidth(max(12, item.lineWidth * 4.5))
                ctx.beginPath()
                ctx.move(to: item.points[0])
                for p in item.points.dropFirst() { ctx.addLine(to: p) }
                ctx.strokePath()
            } else {
                let r = item.normalizedRect
                let cr = min(4 * s, min(r.width, r.height) / 2)
                let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                if item.tool != .solidMask {
                    ctx.setLineWidth(1.5 * s)
                    ctx.addPath(path)
                    ctx.strokePath()
                }
            }
        } else {
            // Exact same renderer as export so releasing the mouse never shifts appearance.
            AnnotationRenderer.drawVectorAnnotation(item, scaleFactor: s, in: ctx)
        }
        ctx.restoreGState()
    }

    /// Selected annotation frame: expand 7pt, cornerRadius 8, white stroke + outer dark hairline (02-capture.md).
    private func drawSelectedAnnotationBox(for item: AnnotationItem, inSelection sel: CGRect, ctx: CGContext) {
        let s = state.display.scaleFactor
        let pxBox = AnnotationRenderer.boundingBox(for: item, scaleFactor: s)
        let ptBox = CGRect(
            x: sel.minX + pxBox.minX / s - 7,
            y: sel.minY + pxBox.minY / s - 7,
            width: pxBox.width / s + 14,
            height: pxBox.height / s + 14
        )
        let path = CGPath(roundedRect: ptBox, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(3.0)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Crosshair cursor: four 10pt white lines with center gap and dark outer stroke (02-capture.md).
    private func drawCrosshair(at pt: CGPoint, ctx: CGContext) {
        let gap: CGFloat = 4
        let len: CGFloat = 10
        let segments: [(CGPoint, CGPoint)] = [
            (CGPoint(x: pt.x - gap - len, y: pt.y), CGPoint(x: pt.x - gap, y: pt.y)),
            (CGPoint(x: pt.x + gap, y: pt.y), CGPoint(x: pt.x + gap + len, y: pt.y)),
            (CGPoint(x: pt.x, y: pt.y - gap - len), CGPoint(x: pt.x, y: pt.y - gap)),
            (CGPoint(x: pt.x, y: pt.y + gap), CGPoint(x: pt.x, y: pt.y + gap + len)),
        ]
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(3.2)
        for (a, b) in segments {
            ctx.move(to: a); ctx.addLine(to: b)
        }
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.6)
        for (a, b) in segments {
            ctx.move(to: a); ctx.addLine(to: b)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Circular 132pt loupe (11 × 11 pixels at 12pt/pixel) + 26pt sRGB color & coord capsule 8pt below (02-capture.md).
    private func drawCircularMagnifier(at pt: CGPoint, ctx: CGContext) {
        let diameter: CGFloat = 132
        let samplePixels = 11
        let cellSize: CGFloat = 12 // 11 * 12 = 132
        let capsuleH: CGFloat = 26
        let capsuleGap: CGFloat = 8
        let offset: CGFloat = 24
        let totalH = diameter + capsuleGap + capsuleH

        let s = state.display.scaleFactor
        let img = state.display.image
        let pxX = max(0, min(img.width - 1, Int((pt.x * s).rounded())))
        let pxY = max(0, min(img.height - 1, Int((pt.y * s).rounded())))

        let cropX = max(0, min(img.width - samplePixels, pxX - samplePixels / 2))
        let cropY = max(0, min(img.height - samplePixels, pxY - samplePixels / 2))
        guard let sample = img.cropping(to: CGRect(x: cropX, y: cropY, width: samplePixels, height: samplePixels)) else {
            return
        }

        var lx = pt.x + offset
        var ly = pt.y + offset
        if lx + diameter + 12 > bounds.width {
            lx = pt.x - offset - diameter
        }
        if ly + totalH + 12 > bounds.height {
            ly = pt.y - offset - totalH
        }
        lx = max(8, min(bounds.width - diameter - 8, lx))
        ly = max(8, min(bounds.height - totalH - 8, ly))

        let circleRect = CGRect(x: lx, y: ly, width: diameter, height: diameter)
        let circlePath = CGPath(ellipseIn: circleRect, transform: nil)

        // Drop shadow + clipped pixel zoom
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -5), blur: 16, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.setFillColor(NSColor(srgbRed: 24 / 255.0, green: 26 / 255.0, blue: 30 / 255.0, alpha: 1).cgColor)
        ctx.addPath(circlePath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(circlePath)
        ctx.clip()
        ctx.interpolationQuality = .none
        drawCGImage(sample, in: circleRect, ctx: ctx)

        // Pixel grid visible on both light/pure-white and dark surfaces
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1..<samplePixels {
            let d = CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: circleRect.minX + d, y: circleRect.minY))
            ctx.addLine(to: CGPoint(x: circleRect.minX + d, y: circleRect.maxY))
            ctx.move(to: CGPoint(x: circleRect.minX, y: circleRect.minY + d))
            ctx.addLine(to: CGPoint(x: circleRect.maxX, y: circleRect.minY + d))
        }
        ctx.strokePath()

        // Center pixel white box
        let centerIdx = samplePixels / 2
        let centerPixelRect = CGRect(
            x: circleRect.minX + CGFloat(centerIdx) * cellSize,
            y: circleRect.minY + CGFloat(centerIdx) * cellSize,
            width: cellSize,
            height: cellSize
        )
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(2.6)
        ctx.stroke(centerPixelRect)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(centerPixelRect)
        ctx.restoreGState()

        // Outer glass-like ring around circle
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(circlePath)
        ctx.strokePath()
        ctx.restoreGState()

        // Info capsule below loupe: swatch + #RRGGBB + pixel coordinates (or Copied #RRGGBB)
        let colorInfo = currentPointerColorHex()
        let hex = colorInfo?.hex ?? "#000000"
        let swatchColor = colorInfo?.nsColor ?? .black
        let labelText: String
        if let copied = state.copiedColorHex {
            labelText = L10n.tr("capture.color.copied", copied)
        } else {
            labelText = "\(hex)  \(pxX), \(pxY)"
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (labelText as NSString).size(withAttributes: attrs)
        let showSwatch = (state.copiedColorHex == nil)
        let swatchW: CGFloat = showSwatch ? 18 : 0
        let pillW = max(diameter, textSize.width + swatchW + 20)
        let pillX = max(8, min(bounds.width - pillW - 8, circleRect.midX - pillW / 2))
        let pillY = circleRect.maxY + capsuleGap
        let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: capsuleH)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: capsuleH / 2, cornerHeight: capsuleH / 2, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.setFillColor(NSColor(srgbRed: 28 / 255.0, green: 30 / 255.0, blue: 33 / 255.0, alpha: 0.90).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(0.75)
        ctx.addPath(pillPath)
        ctx.strokePath()

        let contentW = swatchW + textSize.width
        var curX = pillRect.midX - contentW / 2
        if showSwatch {
            let swRect = CGRect(x: curX, y: pillRect.midY - 6, width: 12, height: 12)
            let swPath = CGPath(roundedRect: swRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            ctx.setFillColor(swatchColor.cgColor)
            ctx.addPath(swPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(swPath)
            ctx.strokePath()
            curX += swatchW
        }
        (labelText as NSString).draw(
            at: CGPoint(x: curX, y: pillRect.midY - textSize.height / 2),
            withAttributes: attrs
        )
        ctx.restoreGState()
    }

    // MARK: - Helpers

    private func updateHoverWindow() {
        guard state.stage == .selecting else { return }
        let next = state.display.windows.first { $0.frame.contains(mouseLocation) }
        if next != state.hoveredWindow {
            state.hoveredWindow = next
            syncChromeLayers(animated: true)
            onStateChanged?()
        }
    }

    private func toSelectionPixelPoint(_ viewPt: CGPoint, selection: CGRect) -> CGPoint {
        let s = state.display.scaleFactor
        return CGPoint(x: (viewPt.x - selection.minX) * s, y: (viewPt.y - selection.minY) * s)
    }

    private func clampToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
    }

    /// Whole-edge resize hit-testing with 9pt tolerance; corners take priority over edges (02-capture.md).
    private func hitTestHandle(at pt: CGPoint, selection r: CGRect) -> Handle? {
        let tol: CGFloat = 9
        let corners: [(Handle, CGPoint)] = [
            (.tl, CGPoint(x: r.minX, y: r.minY)),
            (.tr, CGPoint(x: r.maxX, y: r.minY)),
            (.br, CGPoint(x: r.maxX, y: r.maxY)),
            (.bl, CGPoint(x: r.minX, y: r.maxY)),
        ]
        for (h, c) in corners {
            if hypot(pt.x - c.x, pt.y - c.y) <= tol { return h }
        }
        if abs(pt.y - r.minY) <= tol && pt.x >= r.minX - tol && pt.x <= r.maxX + tol { return .t }
        if abs(pt.y - r.maxY) <= tol && pt.x >= r.minX - tol && pt.x <= r.maxX + tol { return .b }
        if abs(pt.x - r.minX) <= tol && pt.y >= r.minY - tol && pt.y <= r.maxY + tol { return .l }
        if abs(pt.x - r.maxX) <= tol && pt.y >= r.minY - tol && pt.y <= r.maxY + tol { return .r }
        return nil
    }

    private func resizedRect(orig: CGRect, handle: Handle, to pt: CGPoint) -> CGRect {
        var minX = orig.minX, minY = orig.minY, maxX = orig.maxX, maxY = orig.maxY
        switch handle {
        case .tl: minX = pt.x; minY = pt.y
        case .t:  minY = pt.y
        case .tr: maxX = pt.x; minY = pt.y
        case .r:  maxX = pt.x
        case .br: maxX = pt.x; maxY = pt.y
        case .b:  maxY = pt.y
        case .bl: minX = pt.x; maxY = pt.y
        case .l:  minX = pt.x
        }
        return CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: max(10, abs(maxX - minX)),
            height: max(10, abs(maxY - minY))
        )
    }
}

// MARK: - Frosted Adaptive Multi-Line Inline Text Editor

private final class InlineKeyHandlingTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onContentChanged: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onContentChanged?()
    }

    override func unmarkText() {
        super.unmarkText()
        onContentChanged?()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onContentChanged?()
    }

    override func keyDown(with event: NSEvent) {
        // Never intercept while an IME (e.g. Chinese Pinyin) is composing marked text.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Numpad Enter
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) || flags.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
                onContentChanged?()
            } else {
                onCommit?()
            }
            return
        }
        if event.keyCode == 53 { // Esc
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class InlineTextEditorView: NSView {
    static let padH: CGFloat = 8
    static let padV: CGFloat = 5

    let textView: InlineKeyHandlingTextView
    private let effectView: NSVisualEffectView
    private let tintView: NSView
    private var currentFontSizePt: CGFloat
    private var currentColor: RGBAColor

    override var isFlipped: Bool { true }

    init(color: RGBAColor, fontSizePt: CGFloat, initialText: String, backgroundIsDark: Bool) {
        self.currentColor = color
        self.currentFontSizePt = fontSizePt

        let vfx = NSVisualEffectView()
        vfx.blendingMode = .withinWindow
        vfx.state = .active
        vfx.material = .popover
        vfx.wantsLayer = true
        vfx.layer?.cornerRadius = 8
        vfx.layer?.cornerCurve = .continuous
        vfx.layer?.masksToBounds = true
        self.effectView = vfx

        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.cornerRadius = 8
        tint.layer?.cornerCurve = .continuous
        tint.layer?.borderWidth = 1.0
        self.tintView = tint

        let tv = InlineKeyHandlingTextView(frame: .zero)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.string = initialText
        self.textView = tv

        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.shadowColor = NSColor.black.withAlphaComponent(0.14).cgColor
        layer?.shadowOpacity = 1.0
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        addSubview(vfx)
        addSubview(tint)
        addSubview(tv)
        applyStyle(color: color, fontSizePt: fontSizePt, backgroundIsDark: backgroundIsDark)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func applyStyle(color: RGBAColor, fontSizePt: CGFloat, backgroundIsDark: Bool) {
        currentColor = color
        currentFontSizePt = fontSizePt

        // Match the actual screenshot surface behind the cursor (light frost on bright pages,
        // dark smoky frost on dark IDEs), overridden only when ink contrast demands it.
        let useDarkFrost: Bool
        if color == .inkWhite {
            useDarkFrost = true
        } else if color == .inkBlack {
            useDarkFrost = false
        } else {
            useDarkFrost = backgroundIsDark
        }

        effectView.appearance = NSAppearance(named: useDarkFrost ? .darkAqua : .aqua)
        effectView.alphaValue = useDarkFrost ? 0.42 : 0.38
        tintView.layer?.backgroundColor = useDarkFrost
            ? NSColor(srgbRed: 18 / 255.0, green: 21 / 255.0, blue: 27 / 255.0, alpha: 0.26).cgColor
            : NSColor.white.withAlphaComponent(0.24).cgColor
        tintView.layer?.borderColor = useDarkFrost
            ? NSColor.white.withAlphaComponent(0.36).cgColor
            : NSColor.black.withAlphaComponent(0.14).cgColor

        let attrs = AnnotationRenderer.textAttributes(fontSize: fontSizePt, color: color, scaleFactor: 1.0)
        textView.typingAttributes = attrs
        textView.insertionPointColor = color.nsColor
        var markedAttrs = attrs
        markedAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        markedAttrs[.underlineColor] = color.nsColor.withAlphaComponent(0.75)
        textView.markedTextAttributes = markedAttrs

        if let storage = textView.textStorage, storage.length > 0, !textView.hasMarkedText() {
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        }
    }

    func resizeToFit(maxTextWidth: CGFloat) {
        let attrs = AnnotationRenderer.textAttributes(
            fontSize: currentFontSizePt,
            color: currentColor,
            scaleFactor: 1.0
        )
        let font = (attrs[.font] as? NSFont) ?? NSFont.systemFont(ofSize: currentFontSizePt, weight: .semibold)
        let minLineH = ceil(font.ascender - font.descender + font.leading)

        let raw = textView.string
        let measuredUnwrappedW: CGFloat
        if raw.isEmpty {
            measuredUnwrappedW = 24
        } else {
            let b = (raw as NSString).boundingRect(
                with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            measuredUnwrappedW = ceil(b.width) + 3
        }

        let targetTextW = min(max(24, measuredUnwrappedW), max(64, maxTextWidth))
        if let tc = textView.textContainer, let lm = textView.layoutManager {
            tc.containerSize = CGSize(width: targetTextW, height: .greatestFiniteMagnitude)
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let targetTextH = max(minLineH, ceil(used.height))

            let padH = Self.padH
            let padV = Self.padV
            let boxSize = CGSize(width: targetTextW + padH * 2, height: targetTextH + padV * 2)

            frame.size = boxSize
            effectView.frame = CGRect(origin: .zero, size: boxSize)
            tintView.frame = CGRect(origin: .zero, size: boxSize)
            textView.frame = CGRect(x: padH, y: padV, width: targetTextW, height: targetTextH)
        }
    }
}

