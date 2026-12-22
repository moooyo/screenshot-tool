import Foundation
import CoreGraphics
import Accelerate

public enum StitchStatus: Sendable, Equatable {
    case initial
    case stitched
    case noChange
    case scrollTooFast
    case maxHeightReached
    case invalidFrame
}

public struct StitchStepResult: Sendable {
    public let status: StitchStatus
    public let appendedRows: Int
    public let totalHeight: Int
    public let correlation: Float
    public var accepted: Bool { status == .initial || status == .stitched }
}

/// Pure Swift + Accelerate scrolling long-screenshot stitcher.
/// Automatically excludes fixed top headers and bottom footers by detecting static rows
/// between frames, aligns scrolling content via normalized cross-correlation (NCC),
/// distinguishes idle frames from too-fast scrolling, and supports undo & top/bottom trimming.
public final class LongScreenshotStitcher {
    public private(set) var width: Int = 0
    public private(set) var height: Int = 0
    public private(set) var frameCount: Int = 0
    public var canUndo: Bool { !undoStack.isEmpty }

    private struct UndoSnapshot {
        let canvasByteCount: Int
        let height: Int
        let frameCount: Int
        let lastFrameRGBA: [UInt8]
        let lastFrameGray: [Float]
        let staticHeaderRows: Int
        let staticFooterRows: Int
        let pendingFooterRGBA: [UInt8]
    }

    private var canvasRGBA: [UInt8] = []
    private var lastFrameRGBA: [UInt8] = []
    private var lastFrameGray: [Float] = []
    private var lastFrameHeight: Int = 0
    private var staticHeaderRows: Int = 0
    private var staticFooterRows: Int = 0
    private var pendingFooterRGBA: [UInt8] = []
    private var undoStack: [UndoSnapshot] = []
    private let maxUndoSteps = 20

    /// Maximum output height safeguard (~16,384 px).
    public let maxHeight: Int

    public init(maxHeight: Int = 16384) {
        self.maxHeight = maxHeight
    }

    public func reset() {
        width = 0
        height = 0
        frameCount = 0
        canvasRGBA.removeAll()
        lastFrameRGBA.removeAll()
        lastFrameGray.removeAll()
        lastFrameHeight = 0
        staticHeaderRows = 0
        staticFooterRows = 0
        pendingFooterRGBA.removeAll()
        undoStack.removeAll()
    }

    /// Reverts the most recently stitched scroll step.
    @discardableResult
    public func undoLastStep() -> Bool {
        guard let snap = undoStack.popLast() else { return false }
        if canvasRGBA.count > snap.canvasByteCount {
            canvasRGBA.removeSubrange(snap.canvasByteCount..<canvasRGBA.count)
        }
        // Re-attach previous pending footer if canvas was trimmed during the reverted step.
        let bytesPerRow = width * 4
        let expectedBytes = snap.height * bytesPerRow
        if canvasRGBA.count < expectedBytes && !snap.pendingFooterRGBA.isEmpty {
            canvasRGBA.append(contentsOf: snap.pendingFooterRGBA)
        }
        height = snap.height
        frameCount = snap.frameCount
        lastFrameRGBA = snap.lastFrameRGBA
        lastFrameGray = snap.lastFrameGray
        staticHeaderRows = snap.staticHeaderRows
        staticFooterRows = snap.staticFooterRows
        pendingFooterRGBA = snap.pendingFooterRGBA
        return true
    }

    /// Appends a newly captured frame (must match initial frame width).
    public func append(frame cgImage: CGImage) -> StitchStepResult {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 16, h >= 16, let rgba = ImageUtils.renderRGBA(cgImage: cgImage, width: w, height: h) else {
            return StitchStepResult(status: .invalidFrame, appendedRows: 0, totalHeight: height, correlation: 0)
        }

        let gray = makeDownsampledGray(rgba: rgba, width: w, height: h)

        if frameCount == 0 {
            width = w
            height = h
            frameCount = 1
            canvasRGBA = rgba
            lastFrameRGBA = rgba
            lastFrameGray = gray
            lastFrameHeight = h
            return StitchStepResult(status: .initial, appendedRows: h, totalHeight: h, correlation: 1.0)
        }

        guard w == width, h == lastFrameHeight else {
            return StitchStepResult(status: .invalidFrame, appendedRows: 0, totalHeight: height, correlation: 0)
        }

        let dsW = downsampleWidth(w)
        let overallDiff = meanAbsDiff(lastFrameGray, gray)
        if overallDiff < 1.2 {
            return StitchStepResult(status: .noChange, appendedRows: 0, totalHeight: height, correlation: 1.0)
        }

        // Detect static header/footer rows (fixed app bars / input bars that did not scroll).
        let (hdr, ftr) = detectStaticMargins(prev: lastFrameGray, curr: gray, width: dsW, height: h)
        let effHeader = frameCount == 1 ? hdr : min(staticHeaderRows, hdr)
        let effFooter = frameCount == 1 ? ftr : min(staticFooterRows, ftr)

        let scrollTop = min(effHeader, h / 3)
        let scrollBottom = max(scrollTop + 24, h - min(effFooter, h / 3))
        let scrollH = scrollBottom - scrollTop
        guard scrollH >= 24 else {
            return StitchStepResult(status: .noChange, appendedRows: 0, totalHeight: height, correlation: 0)
        }

        let (bestDy, bestScore) = findBestVerticalShift(
            prev: lastFrameGray,
            curr: gray,
            dsW: dsW,
            scrollTop: scrollTop,
            scrollBottom: scrollBottom
        )

        if bestDy < 4 {
            return StitchStepResult(status: .noChange, appendedRows: 0, totalHeight: height, correlation: bestScore)
        }
        if bestScore < 0.78 {
            return StitchStepResult(status: .scrollTooFast, appendedRows: 0, totalHeight: height, correlation: bestScore)
        }
        if height + bestDy > maxHeight {
            return StitchStepResult(status: .maxHeightReached, appendedRows: 0, totalHeight: height, correlation: bestScore)
        }

        // Save undo snapshot before mutating canvas.
        let bytesPerRow = width * 4
        let prevFooterBytes = (frameCount > 1 ? staticFooterRows : 0) * bytesPerRow
        let snap = UndoSnapshot(
            canvasByteCount: max(0, canvasRGBA.count - prevFooterBytes),
            height: height,
            frameCount: frameCount,
            lastFrameRGBA: lastFrameRGBA,
            lastFrameGray: lastFrameGray,
            staticHeaderRows: staticHeaderRows,
            staticFooterRows: staticFooterRows,
            pendingFooterRGBA: pendingFooterRGBA
        )
        undoStack.append(snap)
        if undoStack.count > maxUndoSteps { undoStack.removeFirst() }

        // Trim previously appended static footer before appending the new scroll slice.
        if frameCount == 1 {
            staticHeaderRows = hdr
            staticFooterRows = ftr
            if staticFooterRows > 0 && height > staticFooterRows {
                canvasRGBA.removeLast(staticFooterRows * bytesPerRow)
                height -= staticFooterRows
            }
        } else {
            let oldFooter = staticFooterRows
            staticHeaderRows = effHeader
            staticFooterRows = effFooter
            if oldFooter > 0 && height > oldFooter {
                canvasRGBA.removeLast(oldFooter * bytesPerRow)
                height -= oldFooter
            }
        }

        // Append newly revealed rows [scrollBottom - bestDy ..< scrollBottom] from current frame.
        let newStartRow = max(scrollTop, scrollBottom - bestDy)
        let newEndRow = scrollBottom
        let appended = newEndRow - newStartRow
        if appended > 0 {
            let startByte = newStartRow * bytesPerRow
            let endByte = newEndRow * bytesPerRow
            canvasRGBA.append(contentsOf: rgba[startByte..<endByte])
            height += appended
        }

        // Re-attach the latest static footer at the bottom so the live preview stays complete.
        if staticFooterRows > 0 {
            let ftrStart = (h - staticFooterRows) * bytesPerRow
            let ftrEnd = h * bytesPerRow
            pendingFooterRGBA = Array(rgba[ftrStart..<ftrEnd])
            canvasRGBA.append(contentsOf: pendingFooterRGBA)
            height += staticFooterRows
        } else {
            pendingFooterRGBA.removeAll()
        }

        lastFrameRGBA = rgba
        lastFrameGray = gray
        frameCount += 1
        return StitchStepResult(status: .stitched, appendedRows: appended, totalHeight: height, correlation: bestScore)
    }

    /// Exports the current stitched RGBA canvas as a `CGImage`, optionally trimming rows from top and bottom.
    public func makeImage(trimTopPx: Int = 0, trimBottomPx: Int = 0) -> CGImage? {
        guard width > 0, height > 0, canvasRGBA.count == width * height * 4 else { return nil }
        let safeTop = max(0, min(height - 16, trimTopPx))
        let safeBot = max(0, min(height - safeTop - 16, trimBottomPx))
        let outH = height - safeTop - safeBot
        guard outH >= 16 else { return nil }

        let bytesPerRow = width * 4
        let startByte = safeTop * bytesPerRow
        let endByte = (safeTop + outH) * bytesPerRow
        let data = Data(canvasRGBA[startByte..<endByte])
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: outH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private func downsampleWidth(_ w: Int) -> Int {
        min(w, 160)
    }

    private func meanAbsDiff(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        var diff = [Float](repeating: 0, count: a.count)
        vDSP_vsub(b, 1, a, 1, &diff, 1, vDSP_Length(a.count))
        var absDiff = [Float](repeating: 0, count: a.count)
        vDSP_vabs(diff, 1, &absDiff, 1, vDSP_Length(a.count))
        var mean: Float = 0
        vDSP_meanv(absDiff, 1, &mean, vDSP_Length(a.count))
        return mean
    }

    /// Horizontal downsampling to <=160 columns of luminance floats (keeping full vertical resolution).
    private func makeDownsampledGray(rgba: [UInt8], width: Int, height: Int) -> [Float] {
        let dsW = downsampleWidth(width)
        var out = [Float](repeating: 0, count: dsW * height)
        let strideX = Float(width) / Float(dsW)
        for y in 0..<height {
            let rowBase = y * width * 4
            let outBase = y * dsW
            for dx in 0..<dsW {
                let sx = min(width - 1, Int(Float(dx) * strideX))
                let p = rowBase + sx * 4
                out[outBase + dx] = 0.299 * Float(rgba[p]) + 0.587 * Float(rgba[p + 1]) + 0.114 * Float(rgba[p + 2])
            }
        }
        return out
    }

    /// Finds how many leading and trailing rows are pixel-identical between `prev` and `curr`.
    private func detectStaticMargins(prev: [Float], curr: [Float], width dsW: Int, height h: Int) -> (Int, Int) {
        func rowDiff(_ y: Int) -> Float {
            let off = y * dsW
            var sum: Float = 0
            for x in 0..<dsW {
                sum += abs(prev[off + x] - curr[off + x])
            }
            return sum / Float(dsW)
        }
        var top = 0
        while top < h / 3 && rowDiff(top) < 1.5 { top += 1 }
        var bot = 0
        while bot < h / 3 && rowDiff(h - 1 - bot) < 1.5 { bot += 1 }
        if top + bot >= h - 8 { return (0, 0) }
        return (top, bot)
    }

    /// Searches downward scroll delta `dy` where `prev[y]` aligns with `curr[y - dy]`.
    private func findBestVerticalShift(
        prev: [Float],
        curr: [Float],
        dsW: Int,
        scrollTop: Int,
        scrollBottom: Int
    ) -> (bestDy: Int, bestScore: Float) {
        let scrollH = scrollBottom - scrollTop
        let templateH = max(24, min(96, scrollH / 3))
        let maxDy = scrollH - templateH - 2
        guard maxDy >= 4 else { return (0, 0) }

        let anchorY = scrollBottom - templateH
        let count = templateH * dsW

        var tmpl = Array(prev[(anchorY * dsW)..<((anchorY + templateH) * dsW)])
        var tmplMean: Float = 0
        vDSP_meanv(tmpl, 1, &tmplMean, vDSP_Length(count))
        var negMean = -tmplMean
        vDSP_vsadd(tmpl, 1, &negMean, &tmpl, 1, vDSP_Length(count))
        var tmplNormSq: Float = 0
        vDSP_dotpr(tmpl, 1, tmpl, 1, &tmplNormSq, vDSP_Length(count))
        let tmplNorm = sqrt(tmplNormSq)
        guard tmplNorm > 1e-3 else { return (0, 0) }

        func scoreFor(dy: Int) -> Float {
            let cy = anchorY - dy
            guard cy >= scrollTop, cy + templateH <= scrollBottom else { return -1 }
            let sliceStart = cy * dsW
            var cand = Array(curr[sliceStart..<(sliceStart + count)])
            var cMean: Float = 0
            vDSP_meanv(cand, 1, &cMean, vDSP_Length(count))
            var negC = -cMean
            vDSP_vsadd(cand, 1, &negC, &cand, 1, vDSP_Length(count))
            var cNormSq: Float = 0
            vDSP_dotpr(cand, 1, cand, 1, &cNormSq, vDSP_Length(count))
            let cNorm = sqrt(cNormSq)
            guard cNorm > 1e-3 else { return 0 }
            var dot: Float = 0
            vDSP_dotpr(tmpl, 1, cand, 1, &dot, vDSP_Length(count))
            return dot / (tmplNorm * cNorm)
        }

        var coarseDy = 0
        var coarseBest: Float = -1
        var dy = 4
        while dy <= maxDy {
            let sc = scoreFor(dy: dy)
            if sc > coarseBest {
                coarseBest = sc
                coarseDy = dy
            }
            dy += 4
        }

        var bestDy = coarseDy
        var bestScore = coarseBest
        let lo = max(1, coarseDy - 5)
        let hi = min(maxDy, coarseDy + 5)
        for candDy in lo...hi {
            let sc = scoreFor(dy: candDy)
            if sc > bestScore {
                bestScore = sc
                bestDy = candDy
            }
        }
        return (bestDy, bestScore)
    }
}
