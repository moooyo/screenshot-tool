import Foundation
import CoreGraphics
import Accelerate

public struct StitchStepResult: Sendable {
    public let appendedRows: Int
    public let totalHeight: Int
    public let correlation: Float
    public let accepted: Bool
}

/// Pure Swift + Accelerate scrolling long-screenshot stitcher.
/// Automatically excludes fixed top headers and bottom footers by detecting static rows
/// between frames, then aligns scrolling content via normalized cross-correlation (NCC).
public final class LongScreenshotStitcher {
    public private(set) var width: Int = 0
    public private(set) var height: Int = 0
    public private(set) var frameCount: Int = 0

    private var canvasRGBA: [UInt8] = []
    private var lastFrameRGBA: [UInt8] = []
    private var lastFrameGray: [Float] = []
    private var lastFrameHeight: Int = 0
    private var staticHeaderRows: Int = 0
    private var staticFooterRows: Int = 0
    private var pendingFooterRGBA: [UInt8] = []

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
    }

    /// Appends a newly captured frame (must match initial frame width).
    public func append(frame cgImage: CGImage) -> StitchStepResult {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 16, h >= 16, let rgba = ImageUtils.renderRGBA(cgImage: cgImage, width: w, height: h) else {
            return StitchStepResult(appendedRows: 0, totalHeight: height, correlation: 0, accepted: false)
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
            return StitchStepResult(appendedRows: h, totalHeight: h, correlation: 1.0, accepted: true)
        }

        guard w == width, h == lastFrameHeight else {
            return StitchStepResult(appendedRows: 0, totalHeight: height, correlation: 0, accepted: false)
        }

        // Detect static header/footer rows (fixed app bars / input bars that did not scroll).
        let (hdr, ftr) = detectStaticMargins(prev: lastFrameGray, curr: gray, width: downsampleWidth(w), height: h)
        if frameCount == 1 {
            staticHeaderRows = hdr
            staticFooterRows = ftr
        } else {
            staticHeaderRows = min(staticHeaderRows, hdr)
            staticFooterRows = min(staticFooterRows, ftr)
        }

        let scrollTop = min(staticHeaderRows, h / 3)
        let scrollBottom = max(scrollTop + 24, h - min(staticFooterRows, h / 3))
        let scrollH = scrollBottom - scrollTop
        guard scrollH >= 24 else {
            return StitchStepResult(appendedRows: 0, totalHeight: height, correlation: 0, accepted: false)
        }

        let dsW = downsampleWidth(w)
        let (bestDy, bestScore) = findBestVerticalShift(
            prev: lastFrameGray,
            curr: gray,
            dsW: dsW,
            scrollTop: scrollTop,
            scrollBottom: scrollBottom
        )

        // Ignore duplicate/no-scroll frames or low-confidence mismatches.
        guard bestDy >= 4, bestScore >= 0.80, height + bestDy <= maxHeight else {
            return StitchStepResult(appendedRows: 0, totalHeight: height, correlation: bestScore, accepted: false)
        }

        // Trim previously appended static footer before appending the new scroll slice.
        let bytesPerRow = width * 4
        if staticFooterRows > 0 && height > staticFooterRows {
            canvasRGBA.removeLast(staticFooterRows * bytesPerRow)
            height -= staticFooterRows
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
        }

        lastFrameRGBA = rgba
        lastFrameGray = gray
        frameCount += 1
        return StitchStepResult(appendedRows: appended, totalHeight: height, correlation: bestScore, accepted: true)
    }

    /// Exports the current stitched RGBA canvas as a `CGImage`.
    public func makeImage() -> CGImage? {
        guard width > 0, height > 0, canvasRGBA.count == width * height * 4 else { return nil }
        let data = Data(canvasRGBA)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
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

    /// Horizontal downsampling to <=160 columns of luminance floats (keeping full vertical resolution!).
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
        // If entire frame is identical, treat margins as 0 (no scroll occurred).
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

        // Anchor template near bottom of `prev`'s scrollable zone: [anchorY ..< anchorY + templateH].
        let anchorY = scrollBottom - templateH
        let count = templateH * dsW

        // Prepare zero-mean template vector.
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

        // Coarse pass (step 4 px)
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

        // Fine pass around coarse peak (±5 px at 1 px precision)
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
