import AppKit
import SwiftUI
import Observation
import UniformTypeIdentifiers
import WeSnapCore

@MainActor
@Observable
final class LongScreenshotState {
    var frameCount: Int = 0
    var totalHeight: Int = 0
    var lastCorrelation: Float = 1.0
    var isCapturing: Bool = true
    var previewImage: NSImage?
}

/// Manages scrolling long-screenshot capture:
/// 1) Click-through green frame window outlining the scroll capture region.
/// 2) Floating SwiftUI live-preview panel beside the region with Copy / Pin / Save / Stop controls.
@MainActor
final class LongScreenshotController {
    private let display: CapturedDisplay
    private let captureRectDisplayLocal: CGRect
    private let state = LongScreenshotState()
    private let stitcher = LongScreenshotStitcher()

    private let borderPanel: NSPanel
    private let previewPanel: KeyablePanel
    private var captureTask: Task<Void, Never>?

    var onFinish: (() -> Void)?
    var onPinImage: ((CGImage, CGRect) -> Void)?

    init(display: CapturedDisplay, selectionRectInDisplayPoints: CGRect) {
        self.display = display
        self.captureRectDisplayLocal = selectionRectInDisplayPoints

        let sf = display.screenFrame
        let appKitRegion = CGRect(
            x: sf.minX + selectionRectInDisplayPoints.minX,
            y: sf.maxY - selectionRectInDisplayPoints.maxY,
            width: selectionRectInDisplayPoints.width,
            height: selectionRectInDisplayPoints.height
        )

        // Click-through border indicator around the scrolling area
        let bp = NSPanel(
            contentRect: appKitRegion.insetBy(dx: -3, dy: -3),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bp.level = .floating
        bp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bp.backgroundColor = .clear
        bp.isOpaque = false
        bp.hasShadow = false
        bp.ignoresMouseEvents = true
        let borderView = NSView(frame: CGRect(origin: .zero, size: bp.frame.size))
        borderView.wantsLayer = true
        borderView.layer?.borderColor = NSColor(srgbRed: 0.03, green: 0.76, blue: 0.38, alpha: 0.95).cgColor
        borderView.layer?.borderWidth = 2.5
        borderView.layer?.cornerRadius = 4
        bp.contentView = borderView
        self.borderPanel = bp

        // Floating live-preview & controls panel beside the scroll area
        let previewW: CGFloat = 230
        let previewH: CGFloat = min(560, max(320, appKitRegion.height))
        var px = appKitRegion.maxX + 14
        if px + previewW > sf.maxX - 10 {
            px = max(sf.minX + 10, appKitRegion.minX - previewW - 14)
        }
        let py = max(sf.minY + 10, min(sf.maxY - previewH - 10, appKitRegion.maxY - previewH))

        let pp = KeyablePanel(
            contentRect: CGRect(x: px, y: py, width: previewW, height: previewH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pp.level = .floating
        pp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pp.backgroundColor = .clear
        pp.isOpaque = false
        pp.hasShadow = true
        pp.isMovableByWindowBackground = true
        self.previewPanel = pp
    }

    func start() {
        let view = LongScreenshotPreviewView(
            state: state,
            onTogglePause: { [weak self] in self?.state.isCapturing.toggle() },
            onCopy: { [weak self] in self?.finishCopy() },
            onPin: { [weak self] in self?.finishPin() },
            onSave: { [weak self] in self?.finishSave() },
            onCancel: { [weak self] in self?.stopAndClose() }
        )
        previewPanel.contentView = NSHostingView(rootView: view)
        borderPanel.orderFrontRegardless()
        previewPanel.orderFrontRegardless()

        let dispID = display.displayID
        let srcRect = captureRectDisplayLocal
        let scale = display.scaleFactor

        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                if self.state.isCapturing {
                    if let cg = try? await ScreenCaptureService.captureRegion(
                        displayID: dispID,
                        sourceRectInDisplayPoints: srcRect,
                        scaleFactor: scale,
                        excludingOwnPID: true
                    ) {
                        let step = self.stitcher.append(frame: cg)
                        if step.accepted, let stitched = self.stitcher.makeImage() {
                            self.state.frameCount = self.stitcher.frameCount
                            self.state.totalHeight = step.totalHeight
                            self.state.lastCorrelation = step.correlation
                            self.state.previewImage = NSImage(
                                cgImage: stitched,
                                size: NSSize(width: stitched.width, height: stitched.height)
                            )
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 220_000_000) // ~4.5 fps scroll polling
            }
        }
    }

    private func finishCopy() {
        if let img = stitcher.makeImage() {
            ImageUtils.copyToPasteboard(img)
        }
        stopAndClose()
    }

    private func finishPin() {
        let img = stitcher.makeImage()
        let sf = display.screenFrame
        let pinW = min(captureRectDisplayLocal.width, 460)
        let pinH = img.map { min(680, pinW * CGFloat($0.height) / max(1, CGFloat($0.width))) } ?? 400
        let frame = CGRect(x: sf.midX - pinW / 2, y: sf.midY - pinH / 2, width: pinW, height: pinH)
        stopAndClose()
        if let img {
            onPinImage?(img, frame)
        }
    }

    private func finishSave() {
        state.isCapturing = false
        guard let img = stitcher.makeImage() else { stopAndClose(); return }
        let sp = NSSavePanel()
        sp.allowedContentTypes = [.png, .jpeg]
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        sp.nameFieldStringValue = "WeSnap_Long_\(f.string(from: Date())).png"
        if sp.runModal() == .OK, let url = sp.url {
            try? ImageUtils.save(img, to: url)
        }
        stopAndClose()
    }

    func stopAndClose() {
        captureTask?.cancel()
        captureTask = nil
        borderPanel.orderOut(nil)
        previewPanel.orderOut(nil)
        onFinish?()
    }
}

private struct LongScreenshotPreviewView: View {
    @Bindable var state: LongScreenshotState
    let onTogglePause: () -> Void
    let onCopy: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Circle()
                    .fill(state.isCapturing ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(state.isCapturing ? "Scroll Slowly..." : "Paused")
                    .font(.caption.bold())
                Spacer()
                Text("\(state.totalHeight)px · \(state.frameCount)f")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    if let img = state.previewImage {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .id("bottom")
                    } else {
                        Text("Capturing first frame...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(height: 180)
                    }
                }
                .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: state.frameCount) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }

            HStack(spacing: 6) {
                Button(state.isCapturing ? "Pause" : "Resume", action: onTogglePause)
                    .controlSize(.small)
                Button("Pin", action: onPin)
                    .controlSize(.small)
                Button("Save", action: onSave)
                    .controlSize(.small)
                Spacer(minLength: 0)
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .controlSize(.small)
                Button("Copy", action: onCopy)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.03, green: 0.76, blue: 0.38))
            }
        }
        .padding(10)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.18), lineWidth: 1))
    }
}
