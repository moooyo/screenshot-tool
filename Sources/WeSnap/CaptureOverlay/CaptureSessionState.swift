import Foundation
import CoreGraphics
import Observation
import WeSnapCore

enum CaptureStage: Equatable {
    case selecting
    case editing
    case recognizing
}

enum CaptureMode: String, CaseIterable, Identifiable, Equatable {
    case capture
    case long
    var id: String { rawValue }
}

enum OCRViewMode: String, CaseIterable, Identifiable {
    case paragraphs
    case lines
    var id: String { rawValue }

    var title: String {
        switch self {
        case .paragraphs: return L10n.tr("toolbar.ocr.mode.paragraphs")
        case .lines: return L10n.tr("toolbar.ocr.mode.lines")
        }
    }
}

enum ShapeSubtool: String, CaseIterable, Identifiable {
    case rectangle
    case ellipse
    var id: String { rawValue }

    var annotationTool: AnnotationTool {
        self == .rectangle ? .rectangle : .ellipse
    }

    var title: String {
        annotationTool.title
    }
}

@MainActor
@Observable
final class CaptureSessionState {
    let display: CapturedDisplay

    // Stage & mode
    var stage: CaptureStage = .selecting
    var mode: CaptureMode

    // Selection in display-local top-left points
    var hoveredWindow: WindowCandidate?
    var selectionRect: CGRect?
    var isSelectionConfirmed: Bool = false

    // Window snap metadata & transparent corner alpha mask
    var snappedWindowID: CGWindowID?
    var snappedWindowOwner: String?
    var snappedWindowRadius: CGFloat = 0
    var snappedWindowAlphaMask: CGImage?
    private var alphaFetchTask: Task<Void, Never>?

    // Per-tool remembered annotation state (02-capture.md)
    var activeTool: AnnotationTool = .none
    var lastShapeSubtool: ShapeSubtool = .rectangle
    var lastRedactionStyle: RedactionStyle
    private var toolColors: [AnnotationTool: RGBAColor] = [.highlighter: .inkYellow]
    private var toolSizes: [AnnotationTool: AnnotationSizeTier] = [:]

    // Selected annotation & snapshot undo stack
    var selectedAnnotationID: UUID?
    var undoStack = AnnotationUndoStack()

    private enum UndoActionKind {
        case annotation
        case autoPrivacy
    }
    private var undoTimeline: [UndoActionKind] = []
    private var redoTimeline: [UndoActionKind] = []

    var annotations: [AnnotationItem] { undoStack.items }
    var canUndo: Bool { !undoTimeline.isEmpty }
    var canRedo: Bool { !redoTimeline.isEmpty }
    var nextCounter: Int { undoStack.nextCounter }

    // Auto Privacy (PrivacyDetectV8)
    var privacyActive: Bool = false
    var isRunningPrivacy: Bool = false
    var hasRunAutoPrivacyForSelection: Bool = false
    var privacyStyle: RedactionStyle
    var privacyRegions: [PrivacyRegion] = []
    var privacyThreshold: Float
    var defaultPrivacyCategories: Set<PrivacyCategory>

    // Combined Recognition (OCR + QBar)
    var isRunningRecognition: Bool = false
    var ocrResult: OCRResult?
    var selectedOCRLineIDs: Set<UUID> = []
    var ocrViewMode: OCRViewMode = .paragraphs
    var showTextPanel: Bool = false
    var qrDetections: [QBarDetection] = []

    // Cached rendered preview for pixel-level redactions & annotations inside selection
    var renderedSelectionPreview: CGImage?
    @ObservationIgnored var onCanvasNeedsRedraw: (() -> Void)?

    // Transient feedback banners
    var transientBanner: String?
    private var bannerTask: Task<Void, Never>?
    var copiedColorHex: String?
    private var colorCopyTask: Task<Void, Never>?

    private let privacyDetector = PrivacyDetector()
    private let ocrEngine = OCREngine()
    private let qbarEngine = QBarEngine()

    init(
        display: CapturedDisplay,
        initialMode: CaptureMode = .capture,
        settings: WeSnapSettings = .shared
    ) {
        self.display = display
        self.mode = initialMode
        self.privacyThreshold = Float(settings.privacyConfidenceThreshold)
        self.defaultPrivacyCategories = settings.privacyCategories
        self.privacyStyle = settings.redactionStyle
        self.lastRedactionStyle = settings.redactionStyle
    }

    // MARK: - Current Tool Properties

    var currentToolColor: RGBAColor {
        get {
            if let id = selectedAnnotationID,
               let item = annotations.first(where: { $0.id == id }),
               !item.tool.isRedactionTool {
                return item.color
            }
            let tool = effectivePropertyTool
            if let stored = toolColors[tool] { return stored }
            return tool == .highlighter ? .inkYellow : .inkRed
        }
        set {
            let tool = effectivePropertyTool
            toolColors[tool] = newValue
            if tool.isShapeTool {
                toolColors[.rectangle] = newValue
                toolColors[.ellipse] = newValue
            }
            if let id = selectedAnnotationID,
               let idx = annotations.firstIndex(where: { $0.id == id }),
               !annotations[idx].tool.isRedactionTool {
                commitAnnotationChange { items in
                    items[idx].color = newValue
                }
                refreshPreview()
            }
        }
    }

    var currentSizeTier: AnnotationSizeTier {
        get {
            if let id = selectedAnnotationID,
               let item = annotations.first(where: { $0.id == id }) {
                return AnnotationSizeTier.closest(
                    pixelWidth: item.lineWidth,
                    tool: item.tool,
                    scaleFactor: display.scaleFactor
                )
            }
            return toolSizes[effectivePropertyTool] ?? .medium
        }
        set {
            let tool = effectivePropertyTool
            toolSizes[tool] = newValue
            if tool.isShapeTool {
                toolSizes[.rectangle] = newValue
                toolSizes[.ellipse] = newValue
            } else if tool.isRedactionTool {
                toolSizes[.mosaic] = newValue
                toolSizes[.blur] = newValue
                toolSizes[.solidMask] = newValue
            }
            if let id = selectedAnnotationID,
               let idx = annotations.firstIndex(where: { $0.id == id }) {
                let targetTool = annotations[idx].tool
                let newPixelWidth = newValue.pointWidth(for: targetTool) * display.scaleFactor
                commitAnnotationChange { items in
                    items[idx].lineWidth = newPixelWidth
                }
                refreshPreview()
            }
        }
    }

    var effectivePropertyTool: AnnotationTool {
        if activeTool != .none { return activeTool }
        if let id = selectedAnnotationID,
           let item = annotations.first(where: { $0.id == id }) {
            return item.tool
        }
        return .rectangle
    }

    func pixelWidth(for tool: AnnotationTool) -> CGFloat {
        let tier = toolSizes[tool] ?? .medium
        return tier.pointWidth(for: tool) * display.scaleFactor
    }

    func color(for tool: AnnotationTool) -> RGBAColor {
        if tool == .solidMask { return .inkBlack }
        if let stored = toolColors[tool] { return stored }
        return tool == .highlighter ? .inkYellow : .inkRed
    }

    // MARK: - Tool Selection Helpers

    func toggleShapeGroup() {
        if activeTool.isShapeTool {
            activeTool = .none
        } else {
            activeTool = lastShapeSubtool.annotationTool
        }
    }

    func selectShapeSubtool(_ sub: ShapeSubtool) {
        lastShapeSubtool = sub
        activeTool = sub.annotationTool
    }

    func toggleRedactGroup() {
        if activeTool.isRedactionTool {
            activeTool = .none
        } else {
            activeTool = lastRedactionStyle.annotationTool
            triggerAutoPrivacyIfNeeded()
        }
    }

    func selectRedactionStyle(_ style: RedactionStyle) {
        lastRedactionStyle = style
        privacyStyle = style
        activeTool = style.annotationTool
        if privacyActive {
            refreshPreview()
        }
    }

    func toggleTool(_ tool: AnnotationTool) {
        if activeTool == tool {
            activeTool = .none
        } else {
            activeTool = tool
        }
    }

    // MARK: - Selection & Window Corner Mask

    var selectionPixelRect: CGRect? {
        guard let sel = selectionRect, sel.width >= 2, sel.height >= 2 else { return nil }
        let s = display.scaleFactor
        return CGRect(
            x: (sel.minX * s).rounded(),
            y: (sel.minY * s).rounded(),
            width: (sel.width * s).rounded(),
            height: (sel.height * s).rounded()
        )
    }

    func confirmFreeformSelection(_ rect: CGRect) {
        selectionRect = rect
        isSelectionConfirmed = true
        clearSnappedWindow()
        stage = .editing
        refreshPreview()
    }

    func confirmWindowSelection(_ win: WindowCandidate) {
        selectionRect = win.frame
        isSelectionConfirmed = true
        snappedWindowID = win.windowID
        snappedWindowOwner = win.ownerName.isEmpty ? nil : win.ownerName
        snappedWindowAlphaMask = nil

        if win.isClippedByDisplay {
            snappedWindowRadius = 0
        } else {
            snappedWindowRadius = ScreenCaptureService.defaultWindowCornerRadius
            let wid = win.windowID
            let scale = display.scaleFactor
            alphaFetchTask?.cancel()
            alphaFetchTask = Task { @MainActor [weak self] in
                let alphaImg = await ScreenCaptureService.captureWindowAlphaSource(windowID: wid, scaleFactor: scale)
                guard !Task.isCancelled, let self, self.snappedWindowID == wid else { return }
                if let alphaImg {
                    self.snappedWindowAlphaMask = alphaImg
                    let measured = ScreenCaptureService.estimateCornerRadius(fromAlphaImage: alphaImg, scaleFactor: scale)
                    self.snappedWindowRadius = measured
                } else {
                    self.snappedWindowRadius = 0
                }
            }
        }
        stage = .editing
        refreshPreview()
    }

    func clearSnappedWindow() {
        alphaFetchTask?.cancel()
        alphaFetchTask = nil
        snappedWindowID = nil
        snappedWindowOwner = nil
        snappedWindowRadius = 0
        snappedWindowAlphaMask = nil
    }

    /// Translates all annotations and privacy regions when selection top-left shifts so markup stays pinned to pixels.
    func handleSelectionChanged(from oldRect: CGRect, to newRect: CGRect) {
        clearSnappedWindow()
        selectionRect = newRect
        let delta = CGPoint(x: newRect.minX - oldRect.minX, y: newRect.minY - oldRect.minY)
        if abs(delta.x) > 0.001 || abs(delta.y) > 0.001 {
            let pixelDelta = CGPoint(x: -delta.x * display.scaleFactor, y: -delta.y * display.scaleFactor)
            undoStack.translateAll(by: pixelDelta)
            privacyRegions = privacyRegions.map { reg in
                var copy = reg
                copy.rect = reg.rect.offsetBy(dx: pixelDelta.x, dy: pixelDelta.y)
                return copy
            }
        }
        // OCR / QR no longer correspond after selection change.
        if ocrResult != nil || !qrDetections.isEmpty {
            ocrResult = nil
            selectedOCRLineIDs.removeAll()
            qrDetections.removeAll()
            showTextPanel = false
            if stage == .recognizing {
                stage = .editing
            }
        }
        refreshPreview()
    }

    /// Re-runs auto privacy after selection resize/move finishes, preserving manually disabled regions by overlap.
    func rerunPrivacyAfterSelectionChangeIfNeeded() {
        if !privacyActive {
            hasRunAutoPrivacyForSelection = false
            privacyRegions.removeAll()
            return
        }
        guard let raw = rawSelectionImage(), !isRunningPrivacy else { return }
        let previousDisabled = privacyRegions.filter { !$0.enabled }
        runAutoPrivacyDetection(on: raw, previouslyDisabled: previousDisabled, recordUndoStep: false)
    }

    // MARK: - Image Rendering

    func rawSelectionImage() -> CGImage? {
        guard let px = selectionPixelRect else { return nil }
        return ImageUtils.cropTopLeft(display.image, rect: px)
    }

    func finalRenderedImage(applyWindowMask: Bool = true) -> CGImage? {
        guard let raw = rawSelectionImage() else { return nil }
        let activePrivacy = privacyActive ? privacyRegions : []
        var rendered: CGImage
        if annotations.isEmpty && !activePrivacy.contains(where: \.enabled) {
            rendered = raw
        } else {
            rendered = AnnotationRenderer.render(
                baseImage: raw,
                annotations: annotations,
                privacyRegions: activePrivacy,
                privacyStyle: privacyStyle,
                scaleFactor: display.scaleFactor
            )
        }
        if applyWindowMask, let alphaMask = snappedWindowAlphaMask, snappedWindowRadius > 0 {
            rendered = AnnotationRenderer.applyAlphaMask(from: alphaMask, to: rendered)
        }
        return rendered
    }

    func refreshPreview() {
        renderedSelectionPreview = finalRenderedImage(applyWindowMask: false)
        onCanvasNeedsRedraw?()
    }

    // MARK: - Annotation Editing & Undo

    private func commitAnnotationChange(_ mutation: (inout [AnnotationItem]) -> Void) {
        let before = undoStack.items
        undoStack.commit(mutation)
        if undoStack.items != before {
            undoTimeline.append(.annotation)
            redoTimeline.removeAll()
        }
    }

    func addAnnotation(_ item: AnnotationItem) {
        commitAnnotationChange { items in
            items.append(item)
        }
        selectedAnnotationID = nil
        refreshPreview()
    }

    func deleteSelectedAnnotation() -> Bool {
        guard let id = selectedAnnotationID,
              let idx = annotations.firstIndex(where: { $0.id == id }) else {
            return false
        }
        commitAnnotationChange { items in
            items.remove(at: idx)
        }
        selectedAnnotationID = nil
        refreshPreview()
        return true
    }

    func snapshotBeforeMove() -> [AnnotationItem] {
        undoStack.items
    }

    func moveAnnotationInPlace(id: UUID, fromSnapshot base: [AnnotationItem], pixelDelta: CGPoint) {
        guard let idx = base.firstIndex(where: { $0.id == id }) else { return }
        undoStack.replaceInPlace { items in
            guard idx < items.count, items[idx].id == id else { return }
            items[idx] = base[idx].translated(by: pixelDelta)
        }
        refreshPreview()
    }

    func commitMove(fromSnapshot base: [AnnotationItem]) {
        guard undoStack.items != base else { return }
        undoStack.commit(fromSnapshot: base)
        undoTimeline.append(.annotation)
        redoTimeline.removeAll()
        refreshPreview()
    }

    func hideAnnotationForEditing(id: UUID) -> [AnnotationItem] {
        let snapshot = undoStack.items
        undoStack.replaceInPlace { items in
            items.removeAll { $0.id == id }
        }
        selectedAnnotationID = nil
        refreshPreview()
        return snapshot
    }

    func restoreSnapshotInPlace(_ snapshot: [AnnotationItem]) {
        undoStack.replaceInPlace { items in
            items = snapshot
        }
        refreshPreview()
    }

    func commitEditedTextAnnotation(
        originalID: UUID,
        fromSnapshot base: [AnnotationItem],
        newText: String,
        color: RGBAColor,
        lineWidth: CGFloat,
        originPx: CGPoint
    ) {
        undoStack.replaceInPlace { items in
            items = base
            if let idx = items.firstIndex(where: { $0.id == originalID }) {
                if newText.isEmpty {
                    items.remove(at: idx)
                } else {
                    items[idx].text = newText
                    items[idx].color = color
                    items[idx].lineWidth = lineWidth
                    items[idx].startPoint = originPx
                    items[idx].endPoint = originPx
                }
            }
        }
        if undoStack.items != base {
            undoStack.commit(fromSnapshot: base)
            undoTimeline.append(.annotation)
            redoTimeline.removeAll()
        }
        selectedAnnotationID = nil
        refreshPreview()
    }

    func undo() {
        guard let kind = undoTimeline.popLast() else { return }
        switch kind {
        case .annotation:
            if undoStack.undo() {
                redoTimeline.append(.annotation)
                if let id = selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
                    selectedAnnotationID = nil
                }
            }
        case .autoPrivacy:
            privacyActive = false
            redoTimeline.append(.autoPrivacy)
        }
        refreshPreview()
    }

    func redo() {
        guard let kind = redoTimeline.popLast() else { return }
        switch kind {
        case .annotation:
            if undoStack.redo() {
                undoTimeline.append(.annotation)
                if let id = selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
                    selectedAnnotationID = nil
                }
            }
        case .autoPrivacy:
            privacyActive = true
            undoTimeline.append(.autoPrivacy)
        }
        refreshPreview()
    }

    func hitTestAnnotation(atSelectionPixelPoint px: CGPoint) -> AnnotationItem? {
        let s = display.scaleFactor
        for item in annotations.reversed() {
            let box = AnnotationRenderer.boundingBox(for: item, scaleFactor: s).insetBy(dx: -7 * s, dy: -7 * s)
            if box.contains(px) {
                return item
            }
        }
        return nil
    }

    // MARK: - Auto Privacy (triggered automatically when selecting the Redact tool)

    func triggerAutoPrivacyIfNeeded() {
        guard !privacyActive, !isRunningPrivacy else { return }
        let settings = WeSnapSettings.shared
        let categories = settings.privacyCategories
        guard !categories.isEmpty else { return }

        if hasRunAutoPrivacyForSelection {
            if !privacyRegions.isEmpty {
                privacyActive = true
                if privacyRegions.contains(where: \.enabled) {
                    undoTimeline.append(.autoPrivacy)
                    redoTimeline.removeAll()
                }
                refreshPreview()
            }
            return
        }

        guard let raw = rawSelectionImage() else { return }
        privacyThreshold = Float(settings.privacyConfidenceThreshold)
        defaultPrivacyCategories = categories
        runAutoPrivacyDetection(on: raw, previouslyDisabled: [], recordUndoStep: true)
    }

    private func runAutoPrivacyDetection(on raw: CGImage, previouslyDisabled: [PrivacyRegion], recordUndoStep: Bool) {
        isRunningPrivacy = true
        let threshold = privacyThreshold
        let defaultCats = defaultPrivacyCategories
        let detector = privacyDetector
        Task.detached(priority: .userInitiated) {
            do {
                var regions = try detector.detect(
                    in: raw,
                    confidenceThreshold: threshold,
                    defaultEnabledCategories: defaultCats
                )
                if !previouslyDisabled.isEmpty {
                    for i in regions.indices {
                        let r = regions[i].rect
                        let matchedDisabled = previouslyDisabled.contains { old in
                            guard old.category == regions[i].category else { return false }
                            let inter = r.intersection(old.rect)
                            guard !inter.isNull else { return false }
                            let ia = inter.width * inter.height
                            let ua = r.width * r.height + old.rect.width * old.rect.height - ia
                            return ua > 0 && (ia / ua) > 0.3
                        }
                        if matchedDisabled {
                            regions[i].enabled = false
                        }
                    }
                }
                await MainActor.run {
                    self.privacyRegions = regions
                    self.hasRunAutoPrivacyForSelection = true
                    self.isRunningPrivacy = false
                    if !regions.isEmpty {
                        self.privacyActive = true
                        if recordUndoStep && regions.contains(where: \.enabled) {
                            self.undoTimeline.append(.autoPrivacy)
                            self.redoTimeline.removeAll()
                        }
                    } else {
                        self.privacyActive = false
                    }
                    self.refreshPreview()
                }
            } catch {
                await MainActor.run {
                    self.isRunningPrivacy = false
                    self.privacyActive = false
                    self.showTransientBanner(L10n.tr("capture.redact.failed"))
                }
            }
        }
    }

    func togglePrivacyRegion(at selectionPixelPoint: CGPoint) -> Bool {
        guard privacyActive else { return false }
        let pad = 4 * display.scaleFactor
        for idx in privacyRegions.indices {
            if privacyRegions[idx].rect.insetBy(dx: -pad, dy: -pad).contains(selectionPixelPoint) {
                privacyRegions[idx].enabled.toggle()
                refreshPreview()
                return true
            }
        }
        return false
    }

    func setPrivacyCategory(_ cat: PrivacyCategory, enabled: Bool) {
        for idx in privacyRegions.indices where privacyRegions[idx].category == cat {
            privacyRegions[idx].enabled = enabled
        }
        refreshPreview()
    }

    // MARK: - Combined Recognition (OCR + QBar in parallel)

    func runRecognition() {
        if stage == .recognizing {
            exitRecognition()
            return
        }
        guard let raw = rawSelectionImage(), !isRunningRecognition else { return }
        isRunningRecognition = true
        selectedAnnotationID = nil
        activeTool = .none

        let ocrEng = ocrEngine
        let qrEng = qbarEngine
        Task.detached(priority: .userInitiated) {
            async let ocrTask: Result<OCRResult, Error> = {
                do { return .success(try ocrEng.recognize(in: raw, detectParagraphs: true)) }
                catch { return .failure(error) }
            }()
            async let qrTask: Result<[QBarDetection], Error> = {
                do { return .success(try qrEng.scan(in: raw)) }
                catch { return .failure(error) }
            }()

            let ocrOutcome = await ocrTask
            let qrOutcome = await qrTask

            await MainActor.run {
                self.isRunningRecognition = false
                let ocrRes = try? ocrOutcome.get()
                let qrHits = (try? qrOutcome.get()) ?? []
                let hasText = !(ocrRes?.lines.isEmpty ?? true)
                let hasQR = !qrHits.isEmpty

                if !hasText && !hasQR {
                    if case .failure = ocrOutcome, case .failure = qrOutcome {
                        self.showTransientBanner(L10n.tr("status.recognize.failed"))
                    } else {
                        self.showTransientBanner(L10n.tr("status.recognize.none"))
                    }
                    return
                }

                self.ocrResult = ocrRes
                self.selectedOCRLineIDs = Set(ocrRes?.lines.map(\.id) ?? [])
                self.qrDetections = qrHits
                self.showTextPanel = false
                self.stage = .recognizing
                self.onCanvasNeedsRedraw?()
            }
        }
    }

    func exitRecognition() {
        stage = .editing
        ocrResult = nil
        selectedOCRLineIDs.removeAll()
        qrDetections.removeAll()
        showTextPanel = false
    }

    func selectOCRLines(inSelectionPixelRect rectPx: CGRect, additive: Bool) {
        guard let ocr = ocrResult else { return }
        var next = additive ? selectedOCRLineIDs : Set<UUID>()
        for line in ocr.lines {
            if line.rect.intersects(rectPx) {
                next.insert(line.id)
            }
        }
        selectedOCRLineIDs = next
    }

    func selectedOCRText() -> String? {
        guard let ocr = ocrResult else { return nil }
        let chosen = ocr.lines.filter { selectedOCRLineIDs.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        return OCRTextFormatter.format(lines: chosen, byParagraph: ocrViewMode == .paragraphs)
    }

    func maskSelectedOCRLines() {
        guard let ocr = ocrResult else { return }
        let chosen = ocr.lines.filter { selectedOCRLineIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let tool = privacyStyle.annotationTool
        let strokeW = pixelWidth(for: tool)
        commitAnnotationChange { items in
            for line in chosen {
                items.append(AnnotationItem(
                    tool: tool,
                    color: .inkBlack,
                    lineWidth: strokeW,
                    startPoint: CGPoint(x: line.rect.minX, y: line.rect.minY),
                    endPoint: CGPoint(x: line.rect.maxX, y: line.rect.maxY)
                ))
            }
        }
        exitRecognition()
        refreshPreview()
    }

    // MARK: - Transient Feedback

    func showTransientBanner(_ message: String, duration: TimeInterval = 1.5) {
        transientBanner = message
        bannerTask?.cancel()
        bannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.transientBanner = nil
        }
    }

    func showCopiedColorFeedback(_ hex: String) {
        copiedColorHex = hex
        colorCopyTask?.cancel()
        colorCopyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            self?.copiedColorHex = nil
        }
    }
}
