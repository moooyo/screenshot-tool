import Foundation
import CoreGraphics
import Observation
import WeSnapCore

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

@MainActor
@Observable
final class CaptureSessionState {
    let display: CapturedDisplay
    let autoStartLongScreenshot: Bool

    // Selection in display-local top-left points
    var hoveredWindow: WindowCandidate?
    var selectionRect: CGRect?
    var isSelectionConfirmed: Bool = false

    // Annotation state
    var activeTool: AnnotationTool = .none
    var strokeColor: RGBAColor = .wechatRed
    var lineWidth: CGFloat = 4.0
    var nextCounter: Int = 1
    var annotations: [AnnotationItem] = []
    var redoStack: [AnnotationItem] = []

    // Auto Privacy (PrivacyDetectV8)
    var privacyActive: Bool = false
    var isRunningPrivacy: Bool = false
    var privacyStyle: RedactionStyle = .mosaic
    var privacyRegions: [PrivacyRegion] = []
    var privacyThreshold: Float = 0.55

    // Offline OCR
    var isRunningOCR: Bool = false
    var ocrResult: OCRResult?
    var selectedOCRLineIDs: Set<UUID> = []
    var ocrViewMode: OCRViewMode = .paragraphs

    // QBar QR / Barcode
    var isRunningQR: Bool = false
    var qrDetections: [QBarDetection] = []
    var qrChecked: Bool = false

    // Cached rendered preview for pixel-level redactions inside selection
    var renderedSelectionPreview: CGImage?
    var statusMessage: String?

    private let privacyDetector = PrivacyDetector()
    private let ocrEngine = OCREngine()
    private let qbarEngine = QBarEngine()

    init(display: CapturedDisplay, privacyThreshold: Float = 0.55, autoStartLongScreenshot: Bool = false) {
        self.display = display
        self.privacyThreshold = privacyThreshold
        self.autoStartLongScreenshot = autoStartLongScreenshot
    }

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

    func rawSelectionImage() -> CGImage? {
        guard let px = selectionPixelRect else { return nil }
        return ImageUtils.cropTopLeft(display.image, rect: px)
    }

    func finalRenderedImage() -> CGImage? {
        guard let raw = rawSelectionImage() else { return nil }
        let activePrivacy = privacyActive ? privacyRegions : []
        if annotations.isEmpty && !activePrivacy.contains(where: \.enabled) {
            return raw
        }
        return AnnotationRenderer.render(
            baseImage: raw,
            annotations: annotations,
            privacyRegions: activePrivacy,
            privacyStyle: privacyStyle
        )
    }

    func refreshPreview() {
        renderedSelectionPreview = finalRenderedImage()
    }

    func addAnnotation(_ item: AnnotationItem) {
        annotations.append(item)
        redoStack.removeAll()
        if item.tool == .counter {
            nextCounter += 1
        }
        refreshPreview()
    }

    func undo() {
        guard let last = annotations.popLast() else { return }
        redoStack.append(last)
        if last.tool == .counter {
            nextCounter = max(1, nextCounter - 1)
        }
        refreshPreview()
    }

    func redo() {
        guard let item = redoStack.popLast() else { return }
        annotations.append(item)
        if item.tool == .counter {
            nextCounter += 1
        }
        refreshPreview()
    }

    func resetSelectionDerivedState() {
        annotations.removeAll()
        redoStack.removeAll()
        nextCounter = 1
        privacyActive = false
        privacyRegions.removeAll()
        ocrResult = nil
        selectedOCRLineIDs.removeAll()
        qrDetections.removeAll()
        qrChecked = false
        renderedSelectionPreview = nil
        statusMessage = nil
    }

    func toggleAutoPrivacy() {
        if privacyActive {
            privacyActive = false
            refreshPreview()
            statusMessage = L10n.tr("status.privacy.off")
            return
        }
        if !privacyRegions.isEmpty {
            privacyActive = true
            refreshPreview()
            statusMessage = L10n.tr("status.privacy.restored")
            return
        }
        guard let raw = rawSelectionImage(), !isRunningPrivacy else { return }
        isRunningPrivacy = true
        statusMessage = L10n.tr("status.privacy.detecting")
        let threshold = privacyThreshold
        let detector = privacyDetector
        Task.detached(priority: .userInitiated) {
            do {
                let regions = try detector.detect(in: raw, confidenceThreshold: threshold)
                await MainActor.run {
                    self.privacyRegions = regions
                    self.privacyActive = true
                    self.isRunningPrivacy = false
                    let enabledCount = regions.filter(\.enabled).count
                    self.statusMessage = enabledCount > 0
                        ? L10n.tr("status.privacy.masked", enabledCount)
                        : L10n.tr("status.privacy.none", regions.count)
                    self.refreshPreview()
                }
            } catch {
                await MainActor.run {
                    self.isRunningPrivacy = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    func togglePrivacyRegion(at selectionPixelPoint: CGPoint) -> Bool {
        guard privacyActive else { return false }
        for idx in privacyRegions.indices {
            if privacyRegions[idx].rect.insetBy(dx: -4, dy: -4).contains(selectionPixelPoint) {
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

    func runOCR() {
        guard let raw = rawSelectionImage(), !isRunningOCR else { return }
        if ocrResult != nil {
            ocrResult = nil
            selectedOCRLineIDs.removeAll()
            return
        }
        isRunningOCR = true
        activeTool = .none
        statusMessage = L10n.tr("status.ocr.running")
        let engine = ocrEngine
        Task.detached(priority: .userInitiated) {
            do {
                let res = try engine.recognize(in: raw, detectParagraphs: true)
                await MainActor.run {
                    self.ocrResult = res
                    self.selectedOCRLineIDs = Set(res.lines.map(\.id))
                    self.isRunningOCR = false
                    self.statusMessage = res.lines.isEmpty
                        ? L10n.tr("status.ocr.none")
                        : L10n.tr("status.ocr.recognized", res.lines.count)
                }
            } catch {
                await MainActor.run {
                    self.isRunningOCR = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    /// Selects all OCR lines intersecting `rectPx` (in selection-local pixel coordinates).
    func selectOCRLines(inSelectionPixelRect rectPx: CGRect, additive: Bool) {
        guard let ocr = ocrResult else { return }
        var next = additive ? selectedOCRLineIDs : Set<UUID>()
        for line in ocr.lines {
            if line.rect.intersects(rectPx) {
                next.insert(line.id)
            }
        }
        selectedOCRLineIDs = next
        statusMessage = L10n.tr("status.ocr.selected_count", next.count, ocr.lines.count)
    }

    /// Formats currently selected OCR lines preserving paragraph breaks.
    func selectedOCRText() -> String? {
        guard let ocr = ocrResult else { return nil }
        let chosen = ocr.lines.filter { selectedOCRLineIDs.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        var out: [String] = []
        var lastPara: Int?
        for line in chosen {
            if let lp = lastPara {
                out.append(line.paragraphIndex == lp ? "\n" : "\n\n")
            }
            out.append(line.text)
            lastPara = line.paragraphIndex
        }
        return out.joined()
    }

    /// Converts all currently selected OCR text lines into redaction blocks (Mosaic/Blur/Solid).
    func maskSelectedOCRLines(style: RedactionStyle? = nil) {
        guard let ocr = ocrResult else { return }
        let chosen = ocr.lines.filter { selectedOCRLineIDs.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let redactionStyle = style ?? privacyStyle
        let tool: AnnotationTool
        switch redactionStyle {
        case .mosaic: tool = .mosaic
        case .blur:   tool = .blur
        case .solid:  tool = .solidMask
        }
        for line in chosen {
            let item = AnnotationItem(
                tool: tool,
                color: .darkInk,
                lineWidth: 4,
                startPoint: CGPoint(x: line.rect.minX, y: line.rect.minY),
                endPoint: CGPoint(x: line.rect.maxX, y: line.rect.maxY)
            )
            annotations.append(item)
        }
        redoStack.removeAll()
        ocrResult = nil
        selectedOCRLineIDs.removeAll()
        refreshPreview()
        statusMessage = L10n.tr("status.ocr.masked", chosen.count)
    }

    func runQBarScan() {
        guard let raw = rawSelectionImage(), !isRunningQR else { return }
        isRunningQR = true
        statusMessage = L10n.tr("status.qr.scanning")
        let engine = qbarEngine
        Task.detached(priority: .userInitiated) {
            do {
                let hits = try engine.scan(in: raw)
                await MainActor.run {
                    self.qrDetections = hits
                    self.qrChecked = true
                    self.isRunningQR = false
                    self.statusMessage = hits.isEmpty
                        ? L10n.tr("status.qr.none")
                        : L10n.tr("status.qr.found", hits.count)
                }
            } catch {
                await MainActor.run {
                    self.isRunningQR = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }
}
