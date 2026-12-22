import Foundation
import CoreML
import CoreGraphics

public struct OCRLine: Identifiable, Sendable {
    public let id: UUID
    public let text: String
    public let confidence: Float
    /// Pixel coordinates in top-left origin relative to the input `CGImage`.
    public let rect: CGRect
    public let paragraphIndex: Int

    public init(id: UUID = UUID(), text: String, confidence: Float, rect: CGRect, paragraphIndex: Int = 0) {
        self.id = id
        self.text = text
        self.confidence = confidence
        self.rect = rect
        self.paragraphIndex = paragraphIndex
    }
}

public struct OCRResult: Sendable {
    public let lines: [OCRLine]
    public let paragraphs: [String]
    public let fullText: String
    public let orientationDegrees: Int

    public init(lines: [OCRLine], paragraphs: [String], orientationDegrees: Int = 0) {
        self.lines = lines
        self.paragraphs = paragraphs
        self.fullText = paragraphs.joined(separator: "\n\n")
        self.orientationDegrees = orientationDegrees
    }
}

/// Pure Swift + CoreML offline Chinese/English OCR engine backed by WeChat's
/// `text_det_fp16_v2`, `text_rec_zh13562_fp16_v2`, and `paragraph_det_fp16_v2`.
public final class OCREngine: @unchecked Sendable {
    private let registry: ModelRegistry
    private let detSize = 960
    private let paraSize = 768
    private let recHeight = 32
    private let recWidth = 320

    public init(registry: ModelRegistry = .shared) {
        self.registry = registry
    }

    public func recognize(in cgImage: CGImage, detectParagraphs: Bool = true) throws -> OCRResult {
        let (rawBoxes, orientationDeg) = try detectTextBoxes(in: cgImage)
        guard !rawBoxes.isEmpty else {
            return OCRResult(lines: [], paragraphs: [], orientationDegrees: orientationDeg)
        }

        let sortedBoxes = rawBoxes.sorted { a, b in
            let sameRow = abs(a.midY - b.midY) < min(a.height, b.height) * 0.55
            return sameRow ? a.minX < b.minX : a.minY < b.minY
        }

        var recognized: [(rect: CGRect, text: String, conf: Float)] = []
        recognized.reserveCapacity(sortedBoxes.count)
        for box in sortedBoxes {
            guard let crop = ImageUtils.cropTopLeft(cgImage, rect: box) else { continue }
            let (text, conf) = try recognizeLine(crop)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                recognized.append((box, trimmed, conf))
            }
        }
        guard !recognized.isEmpty else {
            return OCRResult(lines: [], paragraphs: [], orientationDegrees: orientationDeg)
        }

        let paraBoxes: [CGRect] = detectParagraphs ? ((try? detectParagraphBoxes(in: cgImage)) ?? []) : []
        return assembleParagraphs(recognized: recognized, paraBoxes: paraBoxes, orientationDeg: orientationDeg)
    }

    /// Runs `text_det_fp16_v2` (ImageNet RGB normalized, 960x960 top-left letterbox).
    public func detectTextBoxes(in cgImage: CGImage) throws -> (boxes: [CGRect], orientationDegrees: Int) {
        let model = try registry.model(for: .textDet)
        guard let lb = ImageUtils.letterboxTopLeftRGBA(cgImage: cgImage, dstSize: detSize, fillGray: 0) else {
            return ([], 0)
        }

        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: detSize), NSNumber(value: detSize)], dataType: .float32)
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: 3 * detSize * detSize)
        let plane = detSize * detSize

        // Exact ImageNet RGB constants from libwxocr.dylib TextDetection::OnInput
        let meanR: Float = 2.11790395, scaleR: Float = 0.0171247534
        let meanG: Float = 2.03571415, scaleG: Float = 0.0175070018
        let meanB: Float = 1.80444443, scaleB: Float = 0.0174291953
        for i in 0..<plane {
            let base = i * 4
            ptr[i] = Float(lb.rgba[base]) * scaleR - meanR
            ptr[plane + i] = Float(lb.rgba[base + 1]) * scaleG - meanG
            ptr[2 * plane + i] = Float(lb.rgba[base + 2]) * scaleB - meanB
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)

        // Orientation head: ori_map [1, 4] -> 0, 90, 180, 270
        var oriDeg = 0
        if let oriArr = out.featureValue(for: "ori_map")?.multiArrayValue {
            var bestIdx = 0
            var bestVal: Float = -Float.greatestFiniteMagnitude
            for i in 0..<min(4, oriArr.count) {
                let v = readFloat(oriArr, linearIndex: i)
                if v > bestVal { bestVal = v; bestIdx = i }
            }
            oriDeg = bestIdx * 90
        }

        guard let scoreArr = out.featureValue(for: "score_map")?.multiArrayValue,
              let kernelArr = out.featureValue(for: "kernel_map")?.multiArrayValue else {
            return ([], oriDeg)
        }

        let kH = kernelArr.shape[1].intValue // 240
        let kW = kernelArr.shape[2].intValue // 240
        let sH = scoreArr.shape[1].intValue  // 960
        let sW = scoreArr.shape[2].intValue  // 960

        let validKW = min(kW, Int(ceil(Double(lb.newW) * Double(kW) / Double(detSize))))
        let validKH = min(kH, Int(ceil(Double(lb.newH) * Double(kH) / Double(detSize))))

        // Connected components on kernel_map (binary > 0.5) cleanly separates tight text lines.
        var mask = [UInt8](repeating: 0, count: kW * kH)
        let kS1 = kernelArr.strides[1].intValue
        let kS2 = kernelArr.strides[2].intValue
        for y in 0..<validKH {
            let rowOff = y * kW
            for x in 0..<validKW {
                if readFloat(kernelArr, linearIndex: y * kS1 + x * kS2) > 0.5 {
                    mask[rowOff + x] = 1
                }
            }
        }

        let comps = connectedComponentBoxes(mask: mask, width: kW, height: kH, minPixels: 4)
        let ratioX = Float(sW) / Float(kW)
        let ratioY = Float(sH) / Float(kH)
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        let sS1 = scoreArr.strides[1].intValue
        let sS2 = scoreArr.strides[2].intValue

        var boxes: [CGRect] = []
        boxes.reserveCapacity(comps.count)
        for c in comps {
            // Convert kernel box to 960x960 space and apply DBNet/PSE-style unclip padding.
            let bx1 = Float(c.minX) * ratioX
            let by1 = Float(c.minY) * ratioY
            let bx2 = Float(c.maxX + 1) * ratioX
            let by2 = Float(c.maxY + 1) * ratioY
            let bh = by2 - by1

            // Validate average score inside core box on score_map.
            let ix1 = max(0, Int(bx1)), iy1 = max(0, Int(by1))
            let ix2 = min(sW - 1, Int(bx2)), iy2 = min(sH - 1, Int(by2))
            var sum: Float = 0
            var cnt = 0
            let stepY = max(1, (iy2 - iy1) / 8)
            let stepX = max(1, (ix2 - ix1) / 16)
            var yy = iy1
            while yy <= iy2 {
                var xx = ix1
                while xx <= ix2 {
                    sum += readFloat(scoreArr, linearIndex: yy * sS1 + xx * sS2)
                    cnt += 1
                    xx += stepX
                }
                yy += stepY
            }
            if cnt == 0 || (sum / Float(cnt)) < 0.35 { continue }

            // Unclip expansion: proportional to line height so ascenders/descenders/margins are preserved.
            let padY = max(2.5, bh * 0.28)
            let padX = max(3.5, bh * 0.35)
            let ox1 = max(0, CGFloat((bx1 - padX) * lb.scaleX))
            let oy1 = max(0, CGFloat((by1 - padY) * lb.scaleY))
            let ox2 = min(origW, CGFloat((bx2 + padX) * lb.scaleX))
            let oy2 = min(origH, CGFloat((by2 + padY) * lb.scaleY))
            if ox2 - ox1 >= 6 && oy2 - oy1 >= 6 {
                boxes.append(CGRect(x: ox1, y: oy1, width: ox2 - ox1, height: oy2 - oy1))
            }
        }
        return (boxes, oriDeg)
    }

    /// Runs `text_rec_zh13562_fp16_v2` on a single cropped text line image.
    /// Wide lines whose 32px-normalized width exceeds `320px` are automatically tiled into
    /// overlapping 320px chunks and merged cleanly so long code/prose lines stay sharp.
    public func recognizeLine(_ lineImage: CGImage) throws -> (text: String, confidence: Float) {
        let w = lineImage.width
        let h = lineImage.height
        guard w > 0, h > 0 else { return ("", 0) }

        let scaledW = max(1, Int((Double(w) * (Double(recHeight) / Double(h))).rounded()))
        if scaledW <= recWidth {
            return try recognizeLineChunk(lineImage, targetW: scaledW)
        }

        // Split wide line into overlapping source slices that each scale to <= 320px wide.
        // Use a generous 72px (in 32px-normalized space, ~3-4 CJK chars) overlap so both
        // chunks contain multiple intact characters away from their crop edges.
        let scaleToSrc = Double(h) / Double(recHeight)
        let chunkSrcW = max(16, Int((Double(recWidth) * scaleToSrc).rounded(.down)))
        let overlapSrcW = max(16, min(chunkSrcW / 2, Int((72.0 * scaleToSrc).rounded())))
        let snapWindowSrcW = max(4, Int((20.0 * scaleToSrc).rounded()))
        let colInk = columnInkProfile(lineImage)

        var merged = ""
        var confSum: Float = 0
        var chunkCount = 0
        var x = 0
        while x < w {
            var endX = min(w, x + chunkSrcW)
            // Snap non-final cut edges to the cleanest inter-character gap nearby to avoid bisecting a glyph.
            if endX < w, !colInk.isEmpty {
                let searchStart = max(x + overlapSrcW + 8, endX - snapWindowSrcW)
                if searchStart < endX {
                    var bestCol = endX
                    var bestInk = Float.greatestFiniteMagnitude
                    for col in searchStart..<endX {
                        let ink = colInk[col]
                        if ink < bestInk {
                            bestInk = ink
                            bestCol = col
                        }
                    }
                    endX = bestCol
                }
            }
            let cw = max(1, endX - x)
            let cropRect = CGRect(x: x, y: 0, width: cw, height: h)
            if let slice = lineImage.cropping(to: cropRect) {
                let tw = min(recWidth, max(1, Int((Double(cw) * (Double(recHeight) / Double(h))).rounded())))
                let (part, conf) = try recognizeLineChunk(slice, targetW: tw)
                if !part.isEmpty {
                    merged = Self.mergeOverlappingText(merged, part)
                    confSum += conf
                    chunkCount += 1
                }
            }
            if endX >= w { break }
            let nextX = max(x + 16, endX - overlapSrcW)
            if nextX <= x { break }
            x = nextX
        }
        return (merged, chunkCount > 0 ? confSum / Float(chunkCount) : 0)
    }

    /// Computes per-column ink energy (mean deviation from background luminance) for gap snapping.
    private func columnInkProfile(_ img: CGImage) -> [Float] {
        let w = img.width
        let h = img.height
        guard w > 0, h > 0 else { return [] }
        guard let gray = ImageUtils.renderGray(cgImage: img, width: w, height: h) else { return [] }

        // Estimate background luminance from the top and bottom border rows.
        var bgSum: Int = 0
        for x in 0..<w {
            bgSum += Int(gray[x]) + Int(gray[(h - 1) * w + x])
        }
        let bg = Float(bgSum) / Float(max(1, 2 * w))

        var profile = [Float](repeating: 0, count: w)
        let invH = 1.0 / Float(h)
        for x in 0..<w {
            var acc: Float = 0
            for y in 0..<h {
                acc += abs(Float(gray[y * w + x]) - bg)
            }
            profile[x] = acc * invH
        }
        return profile
    }

    /// Merges two overlapping OCR chunk strings while tolerating up to 2 corrupted edge glyphs
    /// caused by a crop boundary cutting through a character.
    public static func mergeOverlappingText(_ left: String, _ right: String) -> String {
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        let lChars = Array(left)
        let rChars = Array(right)

        // Exact boundary suffix-prefix match first (covers short 1-char overlaps when clean).
        let maxExact = min(16, lChars.count, rChars.count)
        var bestScore = Int.min
        var bestTrimL = 0
        var bestTrimR = 0
        var bestK = 0

        let maxTrim = 2
        for trimL in 0...min(maxTrim, max(0, lChars.count - 1)) {
            let lEnd = lChars.count - trimL
            for trimR in 0...min(maxTrim, max(0, rChars.count - 1)) {
                let rAvail = rChars.count - trimR
                let maxK = min(maxExact, lEnd, rAvail)
                let minK = (trimL == 0 && trimR == 0) ? 1 : 2
                guard maxK >= minK else { continue }
                for k in stride(from: maxK, through: minK, by: -1) {
                    if lChars[(lEnd - k)..<lEnd].elementsEqual(rChars[trimR..<(trimR + k)]) {
                        // Prefer longer exact anchors and penalize edge trims.
                        let score = k * 10 - (trimL + trimR) * 3
                        if score > bestScore {
                            bestScore = score
                            bestTrimL = trimL
                            bestTrimR = trimR
                            bestK = k
                        }
                        break
                    }
                }
            }
        }

        if bestK > 0 {
            let prefix = String(lChars[..<(lChars.count - bestTrimL)])
            let suffix = String(rChars[(bestTrimR + bestK)...])
            return prefix + suffix
        }
        return left + right
    }

    private func recognizeLineChunk(_ lineImage: CGImage, targetW: Int) throws -> (text: String, confidence: Float) {
        let model = try registry.model(for: .textRec)
        let charset = try registry.ocrCharset()

        var rgba = [UInt8](repeating: 0, count: recWidth * recHeight * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: recWidth,
            height: recHeight,
            bitsPerComponent: 8,
            bytesPerRow: recWidth * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return ("", 0)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(lineImage, in: CGRect(x: 0, y: 0, width: targetW, height: recHeight))

        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: recHeight), NSNumber(value: recWidth)], dataType: .float32)
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: 3 * recHeight * recWidth)
        let plane = recHeight * recWidth
        let scale: Float = 2.0 / 255.0
        for i in 0..<plane {
            let base = i * 4
            ptr[i] = Float(rgba[base]) * scale - 1.0
            ptr[plane + i] = Float(rgba[base + 1]) * scale - 1.0
            ptr[2 * plane + i] = Float(rgba[base + 2]) * scale - 1.0
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)
        guard let outName = model.modelDescription.outputDescriptionsByName.keys.first,
              let outArr = out.featureValue(for: outName)?.multiArrayValue else {
            return ("", 0)
        }

        let steps = outArr.shape[1].intValue   // 80
        let classes = outArr.shape[2].intValue // 13564
        let sT = outArr.strides[1].intValue
        let sC = outArr.strides[2].intValue
        let isFP16 = (outArr.dataType == .float16)

        var text = ""
        var prevIdx = -1
        var confSum: Float = 0
        var confCount = 0

        for t in 0..<steps {
            let base = t * sT
            var bestIdx = 0
            var bestVal: Float = -Float.greatestFiniteMagnitude
            if isFP16 {
                let p = outArr.dataPointer.bindMemory(to: Float16.self, capacity: base + classes * sC)
                for c in 0..<classes {
                    let v = Float(p[base + c * sC])
                    if v > bestVal { bestVal = v; bestIdx = c }
                }
            } else {
                let p = outArr.dataPointer.bindMemory(to: Float.self, capacity: base + classes * sC)
                for c in 0..<classes {
                    let v = p[base + c * sC]
                    if v > bestVal { bestVal = v; bestIdx = c }
                }
            }
            if bestIdx != 0 && bestIdx != prevIdx {
                if bestIdx >= 1 && bestIdx <= charset.count {
                    text.append(charset[bestIdx - 1])
                    confSum += bestVal
                    confCount += 1
                } else if bestIdx == charset.count + 1 {
                    text.append(" ")
                }
            }
            prevIdx = bestIdx
        }

        let avgConf = confCount > 0 ? (confSum / Float(confCount)) : 0
        return (text, avgConf)
    }

    /// Runs `paragraph_det_fp16_v2` (raw `[0, 255]` float RGB, 768x768 top-left letterbox).
    public func detectParagraphBoxes(in cgImage: CGImage) throws -> [CGRect] {
        let model = try registry.model(for: .paragraphDet)
        guard let lb = ImageUtils.letterboxTopLeftRGBA(cgImage: cgImage, dstSize: paraSize, fillGray: 0) else {
            return []
        }

        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: paraSize), NSNumber(value: paraSize)], dataType: .float32)
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: 3 * paraSize * paraSize)
        let plane = paraSize * paraSize
        for i in 0..<plane {
            let base = i * 4
            ptr[i] = Float(lb.rgba[base])
            ptr[plane + i] = Float(lb.rgba[base + 1])
            ptr[2 * plane + i] = Float(lb.rgba[base + 2])
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)
        guard let outName = model.modelDescription.outputDescriptionsByName.keys.first,
              let probArr = out.featureValue(for: outName)?.multiArrayValue else {
            return []
        }

        let pH = probArr.shape[1].intValue // 768
        let pW = probArr.shape[2].intValue // 768
        let step = 4 // Downsample 4x (192x192) for fast connected components
        let dW = pW / step
        let dH = pH / step
        let s1 = probArr.strides[1].intValue
        let s2 = probArr.strides[2].intValue
        var mask = [UInt8](repeating: 0, count: dW * dH)
        for y in 0..<dH {
            for x in 0..<dW {
                if readFloat(probArr, linearIndex: (y * step) * s1 + (x * step) * s2) > 0.3 {
                    mask[y * dW + x] = 1
                }
            }
        }
        let comps = connectedComponentBoxes(mask: mask, width: dW, height: dH, minPixels: 6)
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        return comps.map { c in
            let x1 = max(0, CGFloat(Float(c.minX * step) * lb.scaleX))
            let y1 = max(0, CGFloat(Float(c.minY * step) * lb.scaleY))
            let x2 = min(origW, CGFloat(Float((c.maxX + 1) * step) * lb.scaleX))
            let y2 = min(origH, CGFloat(Float((c.maxY + 1) * step) * lb.scaleY))
            return CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
        }
    }

    private func assembleParagraphs(
        recognized: [(rect: CGRect, text: String, conf: Float)],
        paraBoxes: [CGRect],
        orientationDeg: Int
    ) -> OCRResult {
        var assigned: [Int] = Array(repeating: -1, count: recognized.count)
        var nextPara = 0

        if !paraBoxes.isEmpty {
            let sortedParas = paraBoxes.sorted { a, b in
                abs(a.minY - b.minY) < 20 ? a.minX < b.minX : a.minY < b.minY
            }
            for (idx, item) in recognized.enumerated() {
                let center = CGPoint(x: item.rect.midX, y: item.rect.midY)
                if let pIdx = sortedParas.firstIndex(where: { $0.insetBy(dx: -8, dy: -8).contains(center) }) {
                    assigned[idx] = pIdx
                }
            }
            nextPara = sortedParas.count
        }

        // Fallback vertical-gap grouping for any lines not matched by paragraph_det.
        for i in 0..<recognized.count where assigned[i] == -1 {
            if i > 0 {
                let prev = recognized[i - 1].rect
                let cur = recognized[i].rect
                let vGap = cur.minY - prev.maxY
                let hOverlap = min(prev.maxX, cur.maxX) - max(prev.minX, cur.minX)
                if vGap < max(prev.height, cur.height) * 0.9 && hOverlap > 0 {
                    assigned[i] = assigned[i - 1]
                    continue
                }
            }
            assigned[i] = nextPara
            nextPara += 1
        }

        // Compact paragraph indices in reading order.
        var remap: [Int: Int] = [:]
        var groups: [[OCRLine]] = []
        var allLines: [OCRLine] = []
        for (i, item) in recognized.enumerated() {
            let rawP = assigned[i]
            let pIdx: Int
            if let mapped = remap[rawP] {
                pIdx = mapped
            } else {
                pIdx = groups.count
                remap[rawP] = pIdx
                groups.append([])
            }
            let line = OCRLine(text: item.text, confidence: item.conf, rect: item.rect, paragraphIndex: pIdx)
            groups[pIdx].append(line)
            allLines.append(line)
        }

        let paragraphs = groups.map { g in
            g.map(\.text).joined(separator: "\n")
        }
        return OCRResult(lines: allLines, paragraphs: paragraphs, orientationDegrees: orientationDeg)
    }

    private struct IntBox {
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int
        var count: Int
    }

    private func connectedComponentBoxes(mask: [UInt8], width: Int, height: Int, minPixels: Int) -> [IntBox] {
        var visited = [UInt8](repeating: 0, count: width * height)
        var queue = [Int]()
        queue.reserveCapacity(256)
        var result: [IntBox] = []

        for y in 0..<height {
            for x in 0..<width {
                let start = y * width + x
                if mask[start] == 0 || visited[start] != 0 { continue }
                visited[start] = 1
                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                var head = 0
                var minX = x, maxX = x, minY = y, maxY = y

                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cx = cur % width
                    let cy = cur / width
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    let neighbors = [
                        (cx - 1, cy), (cx + 1, cy),
                        (cx, cy - 1), (cx, cy + 1)
                    ]
                    for (nx, ny) in neighbors {
                        guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                        let nIdx = ny * width + nx
                        if mask[nIdx] != 0 && visited[nIdx] == 0 {
                            visited[nIdx] = 1
                            queue.append(nIdx)
                        }
                    }
                }

                if queue.count >= minPixels {
                    result.append(IntBox(minX: minX, minY: minY, maxX: maxX, maxY: maxY, count: queue.count))
                }
            }
        }
        return result
    }

    @inline(__always)
    private func readFloat(_ arr: MLMultiArray, linearIndex idx: Int) -> Float {
        switch arr.dataType {
        case .float16:
            return Float(arr.dataPointer.bindMemory(to: Float16.self, capacity: idx + 1)[idx])
        case .int32:
            return Float(arr.dataPointer.bindMemory(to: Int32.self, capacity: idx + 1)[idx])
        default:
            return arr.dataPointer.bindMemory(to: Float.self, capacity: idx + 1)[idx]
        }
    }
}
