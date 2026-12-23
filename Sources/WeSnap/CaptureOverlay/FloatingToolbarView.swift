import AppKit
import SwiftUI
import WeSnapCore

/// Tracks interactive HUD island rects (in top-left view coordinates) so `PassThroughHostingView`
/// only intercepts pointer events on actual HUD controls and lets everything else hit `CaptureCanvasView`.
@MainActor
final class HUDHitRegionStore {
    var rects: [String: CGRect] = [:]

    func update(id: String, rect: CGRect) {
        if rect.width > 0 && rect.height > 0 {
            rects[id] = rect
        } else {
            rects.removeValue(forKey: id)
        }
    }

    func remove(id: String) {
        rects.removeValue(forKey: id)
    }

    func contains(topLeftPoint pt: CGPoint) -> Bool {
        for rect in rects.values {
            if rect.contains(pt) {
                return true
            }
        }
        return false
    }
}

final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    let hitStore: HUDHitRegionStore

    init(rootView: Content, hitStore: HUDHitRegionStore) {
        self.hitStore = hitStore
        super.init(rootView: rootView)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @MainActor @preconcurrency required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    @MainActor @preconcurrency required init(rootView: Content) {
        fatalError("init(rootView:) not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let topLeft = isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
        guard hitStore.contains(topLeftPoint: topLeft) else {
            return nil
        }
        return super.hitTest(point)
    }
}

private struct HUDHitRegionReporter: ViewModifier {
    let id: String
    let store: HUDHitRegionStore

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    let frame = geo.frame(in: .named("captureHUD"))
                    Color.clear
                        .onAppear { store.update(id: id, rect: frame) }
                        .onChange(of: frame) { _, newFrame in store.update(id: id, rect: newFrame) }
                        .onDisappear { store.remove(id: id) }
                }
            )
    }
}

private extension View {
    func reportHUDHitRegion(_ id: String, store: HUDHitRegionStore) -> some View {
        modifier(HUDHitRegionReporter(id: id, store: store))
    }
}

// MARK: - Fullscreen Capture HUD

struct CaptureHUDView: View {
    @Bindable var state: CaptureSessionState
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let hitStore: HUDHitRegionStore
    let onCopy: () -> Void
    let onCopyRecognizedText: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onStartLongScreenshot: () -> Void
    let onCancel: () -> Void
    let onNeedsRedraw: () -> Void

    @State private var toolbarTooltipState = WSTooltipBarState()
    @State private var stripTooltipState = WSTooltipBarState()
    @State private var modeTooltipState = WSTooltipBarState()
    @State private var stripWidth: CGFloat = 320
    @State private var recognizeBarWidth: CGFloat = 520
    @Namespace private var glassNamespace

    var body: some View {
        GeometryReader { geo in
            let screenSize = geo.size
            let activeRect: CGRect? = state.selectionRect ?? state.hoveredWindow?.frame
            let toolbarLayout: ToolbarLayoutResult? = (state.isSelectionConfirmed ? state.selectionRect : nil).map {
                CaptureToolbarLayout.compute(
                    selection: $0,
                    screenSize: screenSize,
                    safeTop: safeTop,
                    safeBottom: safeBottom
                )
            }

            ZStack(alignment: .topLeading) {
                // 1. Selection / hovered window size badge
                if let r = activeRect, r.width >= 2, r.height >= 2 {
                    let prefix = state.selectionRect == nil ? state.hoveredWindow?.ownerName : state.snappedWindowOwner
                    let badgeOrigin = CaptureToolbarLayout.sizeBadgeOrigin(
                        selection: r,
                        toolbarPlacement: state.stage == .selecting ? nil : toolbarLayout?.placement
                    )
                    sizeBadge(rect: r, ownerPrefix: prefix)
                        .offset(x: badgeOrigin.x, y: badgeOrigin.y)
                        .animation(WSTheme.springAnimation, value: badgeOrigin)
                        .allowsHitTesting(false)
                }

                // 2. Selecting stage: bottom Mode Bar (34pt above bottom, or clear of Dock)
                if state.stage == .selecting {
                    modeBar
                        .reportHUDHitRegion("modeBar", store: hitStore)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, max(34, safeBottom + 16))
                        .transition(WSTheme.popTransition)
                }

                // 3. Long mode confirmed selection: centered "Start Scrolling Capture" button in toolbar slot
                if state.stage == .editing, state.mode == .long,
                   let sel = state.selectionRect, let layout = toolbarLayout {
                    let btnX = min(max(sel.midX - 96, 12), screenSize.width - 192 - 12)
                    longStartButton
                        .reportHUDHitRegion("longStart", store: hitStore)
                        .offset(x: btnX, y: layout.toolbarOrigin.y)
                        .transition(WSTheme.popTransition)
                }

                // 4. Editing stage (Capture mode): Main 6-group Toolbar + Contextual Property Strip
                if state.stage == .editing, state.mode == .capture, let layout = toolbarLayout {
                    let toolbarTipDir: WSTooltipDirection = (layout.placement == .above) ? .down : .up
                    let stripTipDir: WSTooltipDirection = (layout.placement == .above) ? .up : .down

                    mainEditToolbar(tipDirection: toolbarTipDir)
                        .reportHUDHitRegion("mainToolbar", store: hitStore)
                        .offset(x: layout.toolbarOrigin.x, y: layout.toolbarOrigin.y)
                        .transition(WSTheme.popTransition)

                    if let propTool = propertyStripTool {
                        let alignRight = propTool.isRedactionTool
                        let sx = layout.stripX(
                            stripWidth: stripWidth,
                            alignRight: alignRight,
                            screenWidth: screenSize.width
                        )
                        propertyStrip(for: propTool, tipDirection: stripTipDir)
                            .background(
                                GeometryReader { sGeo in
                                    Color.clear
                                        .onAppear { stripWidth = sGeo.size.width }
                                        .onChange(of: sGeo.size.width) { _, w in stripWidth = w }
                                }
                            )
                            .reportHUDHitRegion("propertyStrip", store: hitStore)
                            .offset(x: sx, y: layout.stripY)
                            .transition(WSTheme.popTransition)
                    }
                }

                // 5. Recognizing stage: Recognize Bar + QR Capsules + Optional OCR Text Side Panel
                if state.stage == .recognizing, let sel = state.selectionRect, let layout = toolbarLayout {
                    let recTipDir: WSTooltipDirection = (layout.placement == .above) ? .down : .up
                    let rx = min(
                        max(layout.toolbarOrigin.x + layout.toolbarWidth - recognizeBarWidth, 12),
                        max(12, screenSize.width - recognizeBarWidth - 12)
                    )

                    recognizeBar(tipDirection: recTipDir)
                        .background(
                            GeometryReader { rGeo in
                                Color.clear
                                    .onAppear { recognizeBarWidth = rGeo.size.width }
                                    .onChange(of: rGeo.size.width) { _, w in recognizeBarWidth = w }
                            }
                        )
                        .reportHUDHitRegion("recognizeBar", store: hitStore)
                        .offset(x: rx, y: layout.toolbarOrigin.y)
                        .transition(WSTheme.popTransition)

                    // Floating QR capsules (5pt below each QR box)
                    ForEach(state.qrDetections) { qr in
                        let s = state.display.scaleFactor
                        let qrViewRect = CGRect(
                            x: sel.minX + qr.rect.minX / s,
                            y: sel.minY + qr.rect.minY / s,
                            width: qr.rect.width / s,
                            height: qr.rect.height / s
                        )
                        let capsuleX = min(max(qrViewRect.minX, 12), max(12, screenSize.width - 360))
                        let capsuleY = min(qrViewRect.maxY + 5, screenSize.height - safeBottom - 44)
                        qrCapsule(qr)
                            .reportHUDHitRegion("qr_\(qr.id.uuidString)", store: hitStore)
                            .offset(x: capsuleX, y: capsuleY)
                    }

                    // Side OCR text panel (330pt wide, 16pt right of selection or 16pt left)
                    if state.showTextPanel, let ocr = state.ocrResult, !ocr.lines.isEmpty {
                        let panelW: CGFloat = 330
                        let maxPanelH = max(180, screenSize.height - safeTop - safeBottom - 24)
                        let panelH = min(max(260, sel.height), maxPanelH)
                        let rightX = sel.maxX + 16
                        let panelX = (rightX + panelW <= screenSize.width - 12)
                            ? rightX
                            : max(12, sel.minX - 16 - panelW)
                        let panelY = min(
                            max(sel.minY, safeTop + 8),
                            max(safeTop + 8, screenSize.height - safeBottom - panelH - 8)
                        )
                        ocrTextPanel(ocr: ocr, width: panelW, height: panelH)
                            .reportHUDHitRegion("ocrPanel", store: hitStore)
                            .offset(x: panelX, y: panelY)
                            .transition(WSTheme.popTransition)
                    }
                }

                // 6. Transient status pill centered above selection (or above bottom mode bar while selecting)
                if let banner = state.transientBanner {
                    let pillPos: CGPoint = state.selectionRect.map { sel in
                        CGPoint(
                            x: min(max(sel.midX, 120), screenSize.width - 120),
                            y: max(safeTop + 10, sel.minY - 48) + 17
                        )
                    } ?? CGPoint(
                        x: screenSize.width / 2,
                        y: screenSize.height - max(34, safeBottom + 16) - WSTheme.groupHeight - 28
                    )
                    Text(banner)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .frame(height: 34)
                        .wsGlass(in: Capsule(), isDarkOverlay: true)
                        .position(x: pillPos.x, y: pillPos.y)
                        .allowsHitTesting(false)
                        .transition(WSTheme.popTransition)
                }
            }
            .coordinateSpace(name: "captureHUD")
            .animation(WSTheme.springAnimation, value: state.stage)
            .animation(WSTheme.springAnimation, value: state.activeTool)
            .animation(WSTheme.springAnimation, value: state.showTextPanel)
            .animation(WSTheme.springAnimation, value: state.transientBanner)
        }
        .environment(\.locale, L10n.currentLocale)
        .environment(\.colorScheme, .dark)
    }

    private var propertyStripTool: AnnotationTool? {
        if state.activeTool != .none { return state.activeTool }
        if let id = state.selectedAnnotationID,
           let item = state.annotations.first(where: { $0.id == id }) {
            return item.tool
        }
        return nil
    }

    // MARK: - Size Badge

    private func sizeBadge(rect: CGRect, ownerPrefix: String?) -> some View {
        let s = state.display.scaleFactor
        let pw = Int((rect.width * s).rounded())
        let ph = Int((rect.height * s).rounded())
        let label = (ownerPrefix.map { !$0.isEmpty ? "\($0)  \(pw) × \(ph)" : "\(pw) × \(ph)" }) ?? "\(pw) × \(ph)"
        return Text(label)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .wsGlass(in: Capsule(), isDarkOverlay: true)
    }

    // MARK: - Bottom Mode Bar (Selecting)

    private var modeBar: some View {
        WSGlassContainer {
            HStack(spacing: WSTheme.groupSpacing) {
                WSGlassGroup(spacing: 0) {
                    modeSegmentButton(
                        mode: .capture,
                        icon: "viewfinder",
                        title: L10n.tr("capture.mode.capture"),
                        otherTitle: L10n.tr("capture.mode.long")
                    )
                    modeSegmentButton(
                        mode: .long,
                        icon: "arrow.up.and.down.text.horizontal",
                        title: L10n.tr("capture.mode.long"),
                        otherTitle: L10n.tr("capture.mode.capture")
                    )
                }

                WSGlassGroup {
                    WSIconButton(
                        id: "mode.cancel",
                        systemImage: "xmark",
                        title: L10n.tr("toolbar.tooltip.cancel"),
                        shortcut: "esc",
                        tooltipState: modeTooltipState,
                        tooltipDirection: .up,
                        tooltipEdge: .trailing,
                        action: onCancel
                    )
                }
            }
        }
    }

    private func modeSegmentButton(mode: CaptureMode, icon: String, title: String, otherTitle: String) -> some View {
        let active = (state.mode == mode)
        return Button {
            modeTooltipState.hideImmediately()
            state.mode = mode
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
            }
            .foregroundStyle(.white)
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(height: WSTheme.iconButtonSize)
            .background(active ? WSTheme.controlFillActive : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(WSScalePressButtonStyle())
        .wsTooltip(
            id: "mode.\(mode.rawValue)",
            title: active ? title : L10n.tr("capture.mode.switch_to", title),
            shortcut: active ? nil : "⇥",
            barState: modeTooltipState,
            direction: .up
        )
    }

    // MARK: - Long Mode Start Button

    private var longStartButton: some View {
        WSGlassContainer {
            HStack(spacing: WSTheme.groupSpacing) {
                WSGlassGroup {
                    WSIconButton(
                        id: "longstart.cancel",
                        systemImage: "xmark",
                        title: L10n.tr("toolbar.tooltip.cancel"),
                        shortcut: "esc",
                        tooltipState: toolbarTooltipState,
                        action: onCancel
                    )
                }

                if #available(macOS 26, *) {
                    Button(action: onStartLongScreenshot) {
                        HStack(spacing: 7) {
                            Image(systemName: "arrow.up.and.down.text.horizontal")
                                .font(.system(size: 15, weight: .semibold))
                            Text(L10n.tr("capture.long.start"))
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .frame(height: 22)
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.extraLarge)
                    .tint(WSTheme.accentFill)
                    .focusEffectDisabled()
                } else {
                    Button(action: onStartLongScreenshot) {
                        HStack(spacing: 7) {
                            Image(systemName: "arrow.up.and.down.text.horizontal")
                                .font(.system(size: 15, weight: .semibold))
                            Text(L10n.tr("capture.long.start"))
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                    }
                    .buttonStyle(WSProminentCapsuleButtonStyle(height: WSTheme.groupHeight, horizontalPadding: 16))
                    .focusEffectDisabled()
                }
            }
        }
    }

    // MARK: - Main 6-Group Edit Toolbar (632pt)

    private func mainEditToolbar(tipDirection: WSTooltipDirection) -> some View {
        WSGlassContainer(spacing: WSTheme.groupSpacing) {
            HStack(spacing: WSTheme.groupSpacing) {
                // Group 1: Undo / Redo (78pt)
                WSGlassGroup {
                    WSIconButton(
                        id: "tb.undo",
                        systemImage: "arrow.uturn.backward",
                        title: L10n.tr("toolbar.tooltip.undo"),
                        shortcut: "⌘Z",
                        isDisabled: !state.canUndo,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        tooltipEdge: .leading
                    ) {
                        state.undo()
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.redo",
                        systemImage: "arrow.uturn.forward",
                        title: L10n.tr("toolbar.tooltip.redo"),
                        shortcut: "⇧⌘Z",
                        isDisabled: !state.canRedo,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.redo()
                        onNeedsRedraw()
                    }
                }

                // Group 2: 7 Annotation Tools (258pt)
                WSGlassGroup {
                    WSIconButton(
                        id: "tb.shape",
                        systemImage: "square.on.circle",
                        title: L10n.tr("tool.shape"),
                        shortcut: "1",
                        isSelected: state.activeTool.isShapeTool,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleShapeGroup()
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.arrow",
                        systemImage: "arrow.up.right",
                        title: L10n.tr("tool.arrow"),
                        shortcut: "2",
                        isSelected: state.activeTool == .arrow,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleTool(.arrow)
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.pen",
                        systemImage: "pencil.tip",
                        title: L10n.tr("tool.pen"),
                        shortcut: "3",
                        isSelected: state.activeTool == .pen,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleTool(.pen)
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.highlighter",
                        systemImage: "highlighter",
                        title: L10n.tr("tool.highlighter"),
                        shortcut: "4",
                        isSelected: state.activeTool == .highlighter,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleTool(.highlighter)
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.text",
                        systemImage: "textformat",
                        title: L10n.tr("tool.text"),
                        shortcut: "5",
                        isSelected: state.activeTool == .text,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleTool(.text)
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.counter",
                        systemImage: "1.circle",
                        title: L10n.tr("tool.counter"),
                        shortcut: "6",
                        isSelected: state.activeTool == .counter,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleTool(.counter)
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.redact",
                        systemImage: "checkerboard.rectangle",
                        title: L10n.tr("tool.redact"),
                        shortcut: "7",
                        isSelected: state.activeTool.isRedactionTool,
                        isLoading: state.isRunningPrivacy,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.toggleRedactGroup()
                        onNeedsRedraw()
                    }
                }

                // Group 3: Recognize / Long Capture (78pt)
                WSGlassGroup {
                    WSIconButton(
                        id: "tb.recognize",
                        systemImage: "text.viewfinder",
                        title: L10n.tr("toolbar.tooltip.ocr"),
                        shortcut: "O",
                        isSelected: state.stage == .recognizing,
                        isLoading: state.isRunningRecognition,
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.runRecognition()
                        onNeedsRedraw()
                    }
                    WSIconButton(
                        id: "tb.long",
                        systemImage: "arrow.up.and.down.text.horizontal",
                        title: L10n.tr("toolbar.tooltip.long_screenshot"),
                        shortcut: "L",
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        action: onStartLongScreenshot
                    )
                }

                // Group 4: Pin / Save (78pt)
                WSGlassGroup {
                    WSIconButton(
                        id: "tb.pin",
                        systemImage: "pin",
                        title: L10n.tr("toolbar.tooltip.pin"),
                        shortcut: "P",
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        action: onPin
                    )
                    WSIconButton(
                        id: "tb.save",
                        systemImage: "square.and.arrow.down",
                        title: L10n.tr("toolbar.tooltip.save"),
                        shortcut: "⌘S",
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        action: onSave
                    )
                }

                // Group 5: Cancel (42pt)
                WSGlassGroup {
                    WSIconButton(
                        id: "tb.cancel",
                        systemImage: "xmark",
                        title: L10n.tr("toolbar.tooltip.cancel"),
                        shortcut: "esc",
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        action: onCancel
                    )
                }

                // Group 6: Done (40pt optically balanced circle)
                WSDoneButton(
                    id: "tb.done",
                    title: L10n.tr("toolbar.tooltip.copy"),
                    shortcut: "↩",
                    tooltipState: toolbarTooltipState,
                    tooltipDirection: tipDirection,
                    tooltipEdge: .trailing,
                    action: onCopy
                )
            }
        }
    }

    // MARK: - Contextual Property Strip (height 38)

    private func propertyStrip(for tool: AnnotationTool, tipDirection: WSTooltipDirection) -> some View {
        HStack(spacing: 10) {
            if tool.isShapeTool {
                WSSegmentedControl(
                    options: ShapeSubtool.allCases,
                    selection: Binding(
                        get: { state.lastShapeSubtool },
                        set: { state.selectShapeSubtool($0); onNeedsRedraw() }
                    ),
                    label: \.title
                )
            } else if tool.isRedactionTool {
                WSSegmentedControl(
                    options: RedactionStyle.allCases,
                    selection: Binding(
                        get: { state.privacyStyle },
                        set: { state.selectRedactionStyle($0); onNeedsRedraw() }
                    ),
                    label: \.title
                )
            }

            // Size tier dots (Thin / Medium / Thick or Small / Medium / Large)
            HStack(spacing: 2) {
                ForEach(AnnotationSizeTier.allCases) { tier in
                    WSSizeDotButton(
                        id: "strip.size.\(tier.rawValue)",
                        tier: tier,
                        tool: tool,
                        isSelected: state.currentSizeTier == tier,
                        tooltipState: stripTooltipState,
                        tooltipDirection: tipDirection
                    ) {
                        state.currentSizeTier = tier
                        onNeedsRedraw()
                    }
                }
            }
            .padding(.leading, (tool.isShapeTool || tool.isRedactionTool) ? 0 : 4)

            if tool.isRedactionTool {
                let nonEmptyCats = state.privacyActive
                    ? PrivacyCategory.allCases.filter { cat in
                        state.privacyRegions.contains(where: { $0.category == cat })
                    }
                    : []
                if !nonEmptyCats.isEmpty {
                    WSStripDivider()
                    HStack(spacing: 4) {
                        ForEach(nonEmptyCats, id: \.rawValue) { cat in
                            let matching = state.privacyRegions.filter { $0.category == cat }
                            let enabled = matching.contains(where: \.enabled)
                            WSChipButton(
                                title: cat.label,
                                count: matching.count,
                                isSelected: enabled
                            ) {
                                state.setPrivacyCategory(cat, enabled: !enabled)
                                onNeedsRedraw()
                            }
                        }
                    }
                }
            } else {
                WSStripDivider()

                // 8 ink swatches
                HStack(spacing: 2) {
                    ForEach(RGBAColor.palette, id: \.self) { col in
                        WSColorSwatchButton(
                            id: "strip.ink.\(col.localizationKey)",
                            color: col,
                            isSelected: state.currentToolColor == col,
                            tooltipState: stripTooltipState,
                            tooltipDirection: tipDirection
                        ) {
                            state.currentToolColor = col
                            onNeedsRedraw()
                        }
                    }
                }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 12)
        .frame(height: WSTheme.stripHeight)
        .wsGlass(in: Capsule(), interactive: true, isDarkOverlay: true)
        .wsGlassID("propertyStrip", in: glassNamespace)
    }

    // MARK: - Recognize Bar (02-capture.md)

    private func recognizeBar(tipDirection: WSTooltipDirection) -> some View {
        let totalLines = state.ocrResult?.lines.count ?? 0
        let selectedLines = state.selectedOCRLineIDs.count
        let allSelected = totalLines > 0 && selectedLines == totalLines

        return WSGlassContainer(spacing: WSTheme.groupSpacing) {
            HStack(spacing: WSTheme.groupSpacing) {
                // Back button group
                WSGlassGroup {
                    WSIconButton(
                        id: "rec.back",
                        systemImage: "chevron.left",
                        title: L10n.tr("toolbar.ocr.back"),
                        shortcut: "esc",
                        tooltipState: toolbarTooltipState,
                        tooltipDirection: tipDirection,
                        tooltipEdge: .leading
                    ) {
                        state.exitRecognition()
                        onNeedsRedraw()
                    }
                }

                // Selection count + Select All + Redact + Show Text
                if totalLines > 0 {
                    HStack(spacing: 6) {
                        Text(L10n.tr("toolbar.ocr.header", selectedLines, totalLines))
                            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.leading, 8)
                            .padding(.trailing, 4)

                        WSChipButton(
                            title: L10n.tr(allSelected ? "toolbar.ocr.select_none" : "toolbar.ocr.select_all"),
                            isSelected: false
                        ) {
                            if let ocr = state.ocrResult {
                                state.selectedOCRLineIDs = allSelected ? [] : Set(ocr.lines.map(\.id))
                                onNeedsRedraw()
                            }
                        }

                        WSChipButton(
                            title: L10n.tr("toolbar.ocr.mask"),
                            isSelected: false
                        ) {
                            state.maskSelectedOCRLines()
                            onNeedsRedraw()
                        }
                        .disabled(selectedLines == 0)
                        .opacity(selectedLines == 0 ? 0.4 : 1)

                        WSChipButton(
                            title: L10n.tr(state.showTextPanel ? "toolbar.ocr.hide_text" : "toolbar.ocr.show_text"),
                            isSelected: state.showTextPanel
                        ) {
                            state.showTextPanel.toggle()
                        }
                    }
                    .padding(.horizontal, 6)
                    .frame(height: WSTheme.groupHeight)
                    .wsGlass(in: Capsule(), interactive: true, isDarkOverlay: true)

                    // Copy Text primary button
                    if #available(macOS 26, *) {
                        Button(action: onCopyRecognizedText) {
                            Text(L10n.tr("toolbar.ocr.copy_text"))
                                .font(.system(size: 13, weight: .semibold))
                                .frame(height: 22)
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.extraLarge)
                        .tint(WSTheme.accentFill)
                        .focusEffectDisabled()
                        .disabled(selectedLines == 0)
                    } else {
                        Button(action: onCopyRecognizedText) {
                            Text(L10n.tr("toolbar.ocr.copy_text"))
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(WSProminentCapsuleButtonStyle(height: WSTheme.groupHeight, horizontalPadding: 16))
                        .focusEffectDisabled()
                        .disabled(selectedLines == 0)
                    }
                }
            }
        }
    }

    // MARK: - QR Floating Capsule (height 36)

    private func qrCapsule(_ qr: QBarDetection) -> some View {
        let displayPayload: String = qr.payload.hasPrefix("https://")
            ? String(qr.payload.dropFirst("https://".count))
            : qr.payload
        let openURL: URL? = {
            guard let url = URL(string: qr.payload),
                  url.scheme == "http" || url.scheme == "https" else { return nil }
            return url
        }()

        return HStack(spacing: 10) {
            Text(displayPayload)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220, alignment: .leading)

            HStack(spacing: 4) {
                if let url = openURL {
                    WSChipButton(title: L10n.tr("toolbar.qr.open"), isSelected: true) {
                        NSWorkspace.shared.open(url)
                    }
                }
                WSChipButton(title: L10n.tr("toolbar.qr.copy"), isSelected: true) {
                    ImageUtils.copyTextToPasteboard(qr.payload)
                    state.showTransientBanner(L10n.tr("pin.toast.copied_image"), duration: 1.0)
                }
            }
        }
        .padding(.leading, 13)
        .padding(.trailing, 5)
        .frame(height: 36)
        .wsGlass(in: Capsule(), interactive: true, isDarkOverlay: true)
    }

    // MARK: - OCR Text Side Panel (width 330, cornerRadius 20)

    private func ocrTextPanel(ocr: OCRResult, width: CGFloat, height: CGFloat) -> some View {
        let formatted = state.selectedOCRText()
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                WSSegmentedControl(
                    options: OCRViewMode.allCases,
                    selection: $state.ocrViewMode,
                    label: \.title
                )
                Spacer()
            }

            ScrollView {
                if let text = formatted, !text.isEmpty {
                    Text(text)
                        .font(.system(size: 14))
                        .lineSpacing(6)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(L10n.tr("toolbar.ocr.no_selection"))
                        .font(.system(size: 14))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
            }
        }
        .padding(16)
        .frame(width: width, height: height, alignment: .topLeading)
        .wsGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), isDarkOverlay: true)
    }
}
