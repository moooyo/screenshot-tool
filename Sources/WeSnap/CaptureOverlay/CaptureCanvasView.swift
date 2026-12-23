import AppKit
import CoreGraphics
import WeSnapCore

/// High-frame-rate flipped AppKit canvas handling window snapping, pixel magnifier,
/// selection resizing, live vector/redaction drawing, drag-select OCR lines, and interactive privacy overlays.
final class CaptureCanvasView: NSView {
    let state: CaptureSessionState
    var onSelectionChanged: (() -> Void)?
    var onDoubleClickCopy: (() -> Void)?
    var onAutoStartLongScreenshot: (() -> Void)?

    private enum DragMode {
        case none
        case creatingSelection(origin: CGPoint)
        case movingSelection(startMouse: CGPoint, origRect: CGRect)
        case resizingSelection(handle: Handle, origRect: CGRect)
        case drawingAnnotation
        case marqueeSelectingOCR(origin: CGPoint, additive: Bool)
    }

    private enum Handle: CaseIterable {
        case tl, t, tr, r, br, b, bl, l
    }

    private var dragMode: DragMode = .none
    private var mouseLocation: CGPoint = .zero
    private var initialMouseLocation: CGPoint?
    private var hasMovedMouse: Bool = false
    private var isMouseInside: Bool = false
    private var activeDraftAnnotation: AnnotationItem?
    private var ocrMarqueeRect: CGRect?
    private var activeTextField: NSTextField?
    private var activeTextOriginPx: CGPoint = .zero
    private var trackingAreaRef: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    init(frame: CGRect, state: CaptureSessionState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    /// Records the launch pointer position without snapping a window yet;
    /// window snapping and the magnifier begin only once the user moves the pointer.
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
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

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

    func commitPendingTextIfNeeded() {
        guard let tf = activeTextField else { return }
        let txt = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        tf.removeFromSuperview()
        activeTextField = nil
        if !txt.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                color: state.strokeColor,
                lineWidth: state.lineWidth,
                startPoint: activeTextOriginPx,
                endPoint: activeTextOriginPx,
                text: txt
            )
            state.addAnnotation(item)
        }
        needsDisplay = true
    }

    // MARK: - Mouse Events

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt
        markMouseMovedIfNeeded(to: pt)
        if hasMovedMouse {
            updateHoverWindow()
        }
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        isMouseInside = true
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt
        markMouseMovedIfNeeded(to: pt)
        if hasMovedMouse {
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
        commitPendingTextIfNeeded()
        let pt = convert(event.locationInWindow, from: nil)
        mouseLocation = pt

        if !state.isSelectionConfirmed {
            dragMode = .creatingSelection(origin: pt)
            state.selectionRect = CGRect(origin: pt, size: .zero)
            needsDisplay = true
            return
        }

        guard let sel = state.selectionRect else { return }

        // OCR interactive mode: double-click copies single line, click toggles line, drag marquee-selects multiple lines!
        if let ocr = state.ocrResult, state.activeTool == .none, sel.contains(pt) {
            let px = toSelectionPixelPoint(pt, selection: sel)
            if event.clickCount == 2,
               let hit = ocr.lines.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(px) }) {
                ImageUtils.copyTextToPasteboard(hit.text)
                state.selectedOCRLineIDs = [hit.id]
                state.statusMessage = L10n.tr("status.ocr.copied_line_preview", String(hit.text.prefix(36)))
                needsDisplay = true
                return
            }
            let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            dragMode = .marqueeSelectingOCR(origin: pt, additive: additive)
            ocrMarqueeRect = CGRect(origin: pt, size: .zero)
            needsDisplay = true
            return
        }

        if event.clickCount == 2, sel.contains(pt), state.activeTool == .none {
            onDoubleClickCopy?()
            return
        }

        // Interactive PrivacyRegion toggle when no drawing tool is active
        if state.activeTool == .none, state.privacyActive, sel.contains(pt) {
            let px = toSelectionPixelPoint(pt, selection: sel)
            if state.togglePrivacyRegion(at: px) {
                needsDisplay = true
                return
            }
        }

        // Resize handles
        if let handle = hitTestHandle(at: pt, selection: sel) {
            dragMode = .resizingSelection(handle: handle, origRect: sel)
            return
        }

        // Drawing inside selection
        if state.activeTool != .none, sel.contains(pt) {
            let px = toSelectionPixelPoint(pt, selection: sel)
            if state.activeTool == .counter {
                let item = AnnotationItem(
                    tool: .counter,
                    color: state.strokeColor,
                    lineWidth: state.lineWidth,
                    startPoint: px,
                    endPoint: px,
                    counterNumber: state.nextCounter
                )
                state.addAnnotation(item)
                needsDisplay = true
                return
            }
            if state.activeTool == .text {
                beginInlineTextInput(atViewPoint: pt, selectionPixelPoint: px)
                return
            }
            var draft = AnnotationItem(
                tool: state.activeTool,
                color: state.strokeColor,
                lineWidth: state.lineWidth,
                startPoint: px,
                endPoint: px
            )
            if state.activeTool == .pen || state.activeTool == .highlighter || state.activeTool.isRedactionTool {
                draft.points = [px]
            }
            activeDraftAnnotation = draft
            dragMode = .drawingAnnotation
            needsDisplay = true
            return
        }

        // Move selection if dragging inside selection with no tool active
        if state.activeTool == .none, sel.contains(pt) {
            dragMode = .movingSelection(startMouse: pt, origRect: sel)
            return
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
            onSelectionChanged?()
            needsDisplay = true

        case .movingSelection(let startMouse, let origRect):
            let dx = pt.x - startMouse.x
            let dy = pt.y - startMouse.y
            var moved = origRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(0, min(bounds.width - moved.width, moved.origin.x))
            moved.origin.y = max(0, min(bounds.height - moved.height, moved.origin.y))
            state.selectionRect = moved
            state.refreshPreview()
            onSelectionChanged?()
            needsDisplay = true

        case .resizingSelection(let handle, let orig):
            state.selectionRect = resizedRect(orig: orig, handle: handle, to: pt)
            state.resetSelectionDerivedState()
            onSelectionChanged?()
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

        case .drawingAnnotation:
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
            needsDisplay = true

        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))
        mouseLocation = pt

        switch dragMode {
        case .creatingSelection:
            if let sel = state.selectionRect, sel.width >= 6 && sel.height >= 6 {
                state.isSelectionConfirmed = true
                state.refreshPreview()
            } else if let win = state.hoveredWindow {
                state.selectionRect = win.frame
                state.isSelectionConfirmed = true
                state.refreshPreview()
            } else {
                state.selectionRect = nil
            }
            onSelectionChanged?()
            if state.isSelectionConfirmed && state.autoStartLongScreenshot {
                dragMode = .none
                onAutoStartLongScreenshot?()
                return
            }

        case .marqueeSelectingOCR(let origin, _):
            if let sel = state.selectionRect,
               let rect = ocrMarqueeRect,
               rect.width < 6 && rect.height < 6,
               let ocr = state.ocrResult {
                // Single click toggles individual OCR line
                let px = toSelectionPixelPoint(origin, selection: sel)
                if let hit = ocr.lines.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(px) }) {
                    if state.selectedOCRLineIDs.contains(hit.id) {
                        state.selectedOCRLineIDs.remove(hit.id)
                    } else {
                        state.selectedOCRLineIDs.insert(hit.id)
                    }
                    state.statusMessage = L10n.tr("status.ocr.selected_count", state.selectedOCRLineIDs.count, ocr.lines.count)
                }
            }
            ocrMarqueeRect = nil

        case .drawingAnnotation:
            if let draft = activeDraftAnnotation {
                let valid = draft.points.count >= 2 || draft.normalizedRect.width >= 3 || draft.normalizedRect.height >= 3
                if valid {
                    state.addAnnotation(draft)
                }
            }
            activeDraftAnnotation = nil

        case .movingSelection, .resizingSelection:
            state.refreshPreview()
            onSelectionChanged?()

        case .none:
            break
        }
        dragMode = .none
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Dimming scrim (base frozen screenshot is rendered by the GPU backdrop layer beneath).
        let activeRect: CGRect? = state.selectionRect ?? state.hoveredWindow?.frame
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 0.36).cgColor)
        if let r = activeRect, r.width >= 2, r.height >= 2 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(r)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // Top mode banner when launched directly in Long Screenshot mode
        if state.autoStartLongScreenshot && !state.isSelectionConfirmed {
            drawTopGuideBanner(L10n.tr("capture.banner.long"), ctx: ctx)
        }

        // 3. Rendered selection preview
        if let sel = state.selectionRect, sel.width >= 2, sel.height >= 2 {
            if let preview = state.renderedSelectionPreview {
                drawCGImage(preview, in: sel, ctx: ctx)
            }

            if let draft = activeDraftAnnotation {
                drawDraftAnnotation(draft, inSelection: sel, ctx: ctx)
            }

            // Interactive PrivacyRegion boxes
            if state.privacyActive {
                let s = state.display.scaleFactor
                for reg in state.privacyRegions {
                    let r = CGRect(
                        x: sel.minX + reg.rect.minX / s,
                        y: sel.minY + reg.rect.minY / s,
                        width: reg.rect.width / s,
                        height: reg.rect.height / s
                    )
                    ctx.saveGState()
                    ctx.setLineWidth(1.5)
                    ctx.setLineDash(phase: 0, lengths: [4, 3])
                    let col = reg.enabled
                        ? NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.95)
                        : NSColor.white.withAlphaComponent(0.45)
                    ctx.setStrokeColor(col.cgColor)
                    ctx.stroke(r)
                    ctx.restoreGState()
                }
            }

            // Interactive OCR selectable text line highlights
            if let ocr = state.ocrResult {
                let s = state.display.scaleFactor
                for line in ocr.lines {
                    let r = CGRect(
                        x: sel.minX + line.rect.minX / s,
                        y: sel.minY + line.rect.minY / s,
                        width: line.rect.width / s,
                        height: line.rect.height / s
                    )
                    let isSelected = state.selectedOCRLineIDs.contains(line.id)
                    ctx.saveGState()
                    ctx.setFillColor(
                        (isSelected ? NSColor.systemBlue.withAlphaComponent(0.26) : NSColor.white.withAlphaComponent(0.08)).cgColor
                    )
                    ctx.fill(r)
                    ctx.setStrokeColor(
                        (isSelected ? NSColor.systemBlue.withAlphaComponent(0.9) : NSColor.white.withAlphaComponent(0.45)).cgColor
                    )
                    ctx.setLineWidth(isSelected ? 1.4 : 0.8)
                    ctx.stroke(r)
                    ctx.restoreGState()
                }

                // Active drag-selection marquee box
                if let mq = ocrMarqueeRect, mq.width >= 4 || mq.height >= 4 {
                    ctx.saveGState()
                    ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.14).cgColor)
                    ctx.fill(mq)
                    ctx.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.95).cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.setLineDash(phase: 0, lengths: [4, 3])
                    ctx.stroke(mq)
                    ctx.restoreGState()
                }
            }

            // Detected QBar QR/barcode highlights
            if !state.qrDetections.isEmpty {
                let s = state.display.scaleFactor
                for qr in state.qrDetections {
                    let r = CGRect(
                        x: sel.minX + qr.rect.minX / s,
                        y: sel.minY + qr.rect.minY / s,
                        width: qr.rect.width / s,
                        height: qr.rect.height / s
                    )
                    ctx.saveGState()
                    ctx.setStrokeColor(NSColor.systemYellow.cgColor)
                    ctx.setLineWidth(2.5)
                    ctx.stroke(r)
                    ctx.restoreGState()
                }
            }

            drawSelectionChrome(sel, confirmed: state.isSelectionConfirmed, ctx: ctx)
        } else if let win = state.hoveredWindow {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.95).cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(win.frame)
            ctx.restoreGState()
            drawSizeBadge(for: win.frame, labelPrefix: win.ownerName.isEmpty ? nil : win.ownerName, ctx: ctx)
        }

        // 4. Pixel magnifier loupe
        if isMouseInside && ((hasMovedMouse && !state.isSelectionConfirmed) || isCreatingSelection) {
            drawMagnifier(at: mouseLocation, ctx: ctx)
        }
    }

    private func drawTopGuideBanner(_ text: String, ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14, padY: CGFloat = 7
        let w = sz.width + padX * 2
        let h = sz.height + padY * 2
        let r = CGRect(x: (bounds.width - w) / 2, y: 42, width: w, height: h)
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.92).cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        (text as NSString).draw(at: CGPoint(x: r.minX + padX, y: r.minY + padY), withAttributes: attrs)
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
        ctx.clip(to: sel)
        ctx.translateBy(x: sel.minX, y: sel.minY)
        ctx.scaleBy(x: 1.0 / s, y: 1.0 / s)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch item.tool {
        case .rectangle:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.stroke(item.normalizedRect)
        case .ellipse:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.strokeEllipse(in: item.normalizedRect)
        case .arrow:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.beginPath()
            ctx.move(to: item.startPoint)
            ctx.addLine(to: item.endPoint)
            ctx.strokePath()
        case .pen, .highlighter:
            guard item.points.count >= 2 else { break }
            var c = item.color
            if item.tool == .highlighter { c.a = 0.36 }
            ctx.setStrokeColor(c.cgColor)
            ctx.setLineWidth(item.tool == .highlighter ? max(14, item.lineWidth * 4) : item.lineWidth)
            ctx.beginPath()
            ctx.move(to: item.points[0])
            for p in item.points.dropFirst() { ctx.addLine(to: p) }
            ctx.strokePath()
        case .mosaic, .blur, .solidMask:
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
            if item.points.count >= 2 {
                ctx.setLineWidth(max(12, item.lineWidth * 4.5))
                ctx.beginPath()
                ctx.move(to: item.points[0])
                for p in item.points.dropFirst() { ctx.addLine(to: p) }
                ctx.strokePath()
            } else {
                ctx.fill(item.normalizedRect)
                ctx.setLineWidth(2)
                ctx.stroke(item.normalizedRect)
            }
        default:
            break
        }
        ctx.restoreGState()
    }

    private func drawSelectionChrome(_ rect: CGRect, confirmed: Bool, ctx: CGContext) {
        ctx.saveGState()
        let green = NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 1.0)
        ctx.setStrokeColor(green.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect)

        if confirmed {
            for h in Handle.allCases {
                let c = handleCenter(h, in: rect)
                let hr = CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: hr)
                ctx.setStrokeColor(green.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: hr)
            }
        }
        ctx.restoreGState()
        drawSizeBadge(for: rect, labelPrefix: nil, ctx: ctx)
    }

    private func drawSizeBadge(for rect: CGRect, labelPrefix: String?, ctx: CGContext) {
        let s = state.display.scaleFactor
        let pw = Int((rect.width * s).rounded())
        let ph = Int((rect.height * s).rounded())
        let text = labelPrefix != nil ? "\(labelPrefix!)  \(pw) × \(ph)" : "\(pw) × \(ph)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 8, padY: CGFloat = 4
        var bx = rect.minX
        var by = rect.minY - sz.height - padY * 2 - 6
        if by < 4 { by = rect.minY + 6 }
        if bx + sz.width + padX * 2 > bounds.width - 4 {
            bx = bounds.width - sz.width - padX * 2 - 4
        }
        let bg = CGRect(x: bx, y: by, width: sz.width + padX * 2, height: sz.height + padY * 2)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        ctx.addPath(CGPath(roundedRect: bg, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        (text as NSString).draw(at: CGPoint(x: bx + padX, y: by + padY), withAttributes: attrs)
    }

    private func drawMagnifier(at pt: CGPoint, ctx: CGContext) {
        let loupeSize: CGFloat = 110
        let samplePixels = 11
        let s = state.display.scaleFactor
        let pxX = Int((pt.x * s).rounded())
        let pxY = Int((pt.y * s).rounded())

        let cropRect = CGRect(
            x: max(0, min(state.display.image.width - samplePixels, pxX - samplePixels / 2)),
            y: max(0, min(state.display.image.height - samplePixels, pxY - samplePixels / 2)),
            width: samplePixels,
            height: samplePixels
        )
        guard let sample = state.display.image.cropping(to: cropRect) else { return }

        var lx = pt.x + 18
        var ly = pt.y + 18
        if lx + loupeSize + 8 > bounds.width { lx = pt.x - loupeSize - 18 }
        if ly + loupeSize + 36 > bounds.height { ly = pt.y - loupeSize - 44 }

        let box = CGRect(x: lx, y: ly, width: loupeSize, height: loupeSize)
        let infoBox = CGRect(x: lx, y: ly + loupeSize, width: loupeSize, height: 24)

        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.85).cgColor)
        ctx.fill(CGRect(x: lx - 1, y: ly - 1, width: loupeSize + 2, height: loupeSize + 26))
        drawCGImage(sample, in: box, ctx: ctx)

        let midX = box.midX
        let midY = box.midY
        ctx.setStrokeColor(NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.9).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: box.minX, y: midY)); ctx.addLine(to: CGPoint(x: box.maxX, y: midY))
        ctx.move(to: CGPoint(x: midX, y: box.minY)); ctx.addLine(to: CGPoint(x: midX, y: box.maxY))
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.stroke(box)
        ctx.restoreGState()

        let coordText = "(\(pxX), \(pxY))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        let tSize = (coordText as NSString).size(withAttributes: attrs)
        (coordText as NSString).draw(
            at: CGPoint(x: infoBox.midX - tSize.width / 2, y: infoBox.midY - tSize.height / 2),
            withAttributes: attrs
        )
    }

    // MARK: - Helpers

    private func beginInlineTextInput(atViewPoint pt: CGPoint, selectionPixelPoint px: CGPoint) {
        let tf = NSTextField(frame: CGRect(x: pt.x, y: pt.y - 12, width: 220, height: 28))
        tf.font = NSFont.systemFont(ofSize: max(14, state.lineWidth * 3.5), weight: .semibold)
        tf.textColor = state.strokeColor.nsColor
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.45)
        tf.isBordered = true
        tf.focusRingType = .none
        tf.placeholderString = L10n.tr("capture.text.placeholder")
        tf.target = self
        tf.action = #selector(inlineTextSubmitted)
        addSubview(tf)
        window?.makeFirstResponder(tf)
        activeTextField = tf
        activeTextOriginPx = px
    }

    @objc private func inlineTextSubmitted() {
        commitPendingTextIfNeeded()
    }

    private func updateHoverWindow() {
        guard !state.isSelectionConfirmed else { return }
        state.hoveredWindow = state.display.windows.first { $0.frame.contains(mouseLocation) }
    }

    private func toSelectionPixelPoint(_ viewPt: CGPoint, selection: CGRect) -> CGPoint {
        let s = state.display.scaleFactor
        return CGPoint(x: (viewPt.x - selection.minX) * s, y: (viewPt.y - selection.minY) * s)
    }

    private func clampToBounds(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(bounds.width, pt.x)), y: max(0, min(bounds.height, pt.y)))
    }

    private func handleCenter(_ h: Handle, in r: CGRect) -> CGPoint {
        switch h {
        case .tl: return CGPoint(x: r.minX, y: r.minY)
        case .t:  return CGPoint(x: r.midX, y: r.minY)
        case .tr: return CGPoint(x: r.maxX, y: r.minY)
        case .r:  return CGPoint(x: r.maxX, y: r.midY)
        case .br: return CGPoint(x: r.maxX, y: r.maxY)
        case .b:  return CGPoint(x: r.midX, y: r.maxY)
        case .bl: return CGPoint(x: r.minX, y: r.maxY)
        case .l:  return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitTestHandle(at pt: CGPoint, selection: CGRect) -> Handle? {
        for h in Handle.allCases {
            let c = handleCenter(h, in: selection)
            if hypot(pt.x - c.x, pt.y - c.y) <= 9 { return h }
        }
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
