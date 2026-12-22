import Foundation
import CoreGraphics
import Observation
import WeSnapCore

@MainActor
@Observable
final class CaptureSessionState {
    let display: CapturedDisplay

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
    var privacyThreshold: Float = 0.45

    // Offline OCR
    var isRunningOCR: Bool = false
    var ocrResult: OCRResult?
    var selectedOCRLineIDs: Set<UUID> = []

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

    init(display: CapturedDisplay, privacyThreshold: Float = 0.45) {
        self.display = display
        self.privacyThreshold = privacyThreshold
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
            statusMessage = "Auto privacy off"
            return
        }
        if !privacyRegions.isEmpty {
            privacyActive = true
            refreshPreview()
            statusMessage = "Privacy masks restored"
            return
        }
        guard let raw = rawSelectionImage(), !isRunningPrivacy else { return }
        isRunningPrivacy = true
        statusMessage = "Detecting avatars & nicknames..."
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
                        ? "Masked \(enabledCount) privacy areas (click any box to toggle)"
                        : "No avatars/nicknames detected (detected \(regions.count) total)"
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
        statusMessage = "Running offline OCR..."
        let engine = ocrEngine
        Task.detached(priority: .userInitiated) {
            do {
                let res = try engine.recognize(in: raw, detectParagraphs: true)
                await MainActor.run {
                    self.ocrResult = res
                    self.selectedOCRLineIDs = Set(res.lines.map(\.id))
                    self.isRunningOCR = false
                    self.statusMessage = res.lines.isEmpty ? "No text detected" : "Recognized \(res.lines.count) lines"
                }
            } catch {
                await MainActor.run {
                    self.isRunningOCR = false
                    self.statusMessage = error.localizedDescription
                }
            }
        }
    }

    func runQBarScan() {
        guard let raw = rawSelectionImage(), !isRunningQR else { return }
        isRunningQR = true
        statusMessage = "Scanning QR / barcodes..."
        let engine = qbarEngine
        Task.detached(priority: .userInitiated) {
            do {
                let hits = try engine.scan(in: raw)
                await MainActor.run {
                    self.qrDetections = hits
                    self.qrChecked = true
                    self.isRunningQR = false
                    self.statusMessage = hits.isEmpty ? "No QR / barcode found" : "Found \(hits.count) code(s)"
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
