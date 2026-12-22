import Foundation
import CoreML
import CoreGraphics
import Vision

public struct QBarDetection: Identifiable, Sendable {
    public let id: UUID
    public let payload: String
    public let symbology: String
    /// Pixel coordinates in top-left origin relative to the input `CGImage`.
    public let rect: CGRect
    public let confidence: Float
    public let usedSuperResolution: Bool

    public init(
        id: UUID = UUID(),
        payload: String,
        symbology: String,
        rect: CGRect,
        confidence: Float,
        usedSuperResolution: Bool = false
    ) {
        self.id = id
        self.payload = payload
        self.symbology = symbology
        self.rect = rect
        self.confidence = confidence
        self.usedSuperResolution = usedSuperResolution
    }
}

/// Pure Swift + CoreML QR/Barcode engine combining WeChat's QBarDet + QBarSeg + DeepSR 2x
/// with native Apple Vision barcode decoding.
public final class QBarEngine: @unchecked Sendable {
    private let registry: ModelRegistry
    private let detSize = 448
    private let srInSize = 224

    public init(registry: ModelRegistry = .shared) {
        self.registry = registry
    }

    /// Detects and decodes all QR codes and barcodes in `cgImage`.
    /// Small or blurry QR candidates found by `QBarDet` are enhanced 2x via `DeepSR` before decoding.
    public func scan(in cgImage: CGImage) throws -> [QBarDetection] {
        var results: [QBarDetection] = []
        var seenPayloads = Set<String>()

        // 1. Fast native Vision pass on the original image (zero-overhead for crisp codes).
        for hit in decodeWithVision(cgImage, offset: .zero, scaleX: 1, scaleY: 1, usedSR: false) {
            if seenPayloads.insert(hit.payload).inserted {
                results.append(hit)
            }
        }

        // 2. QBarDet CoreML localization -> crop -> optional DeepSR 2x -> Vision decode
        //    Catches small, distant, tilted, or low-contrast QR codes missed by standard scanners.
        let candidates = (try? detectCandidateBoxes(in: cgImage)) ?? []
        for cand in candidates {
            let pad = max(12, max(cand.rect.width, cand.rect.height) * 0.25)
            let expanded = CGRect(
                x: cand.rect.minX - pad,
                y: cand.rect.minY - pad,
                width: cand.rect.width + pad * 2,
                height: cand.rect.height + pad * 2
            ).intersection(CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            guard let crop = ImageUtils.cropTopLeft(cgImage, rect: expanded) else { continue }

            // Direct decode on tight crop first
            let directHits = decodeWithVision(crop, offset: expanded.origin, scaleX: 1, scaleY: 1, usedSR: false)
            var foundNew = false
            for hit in directHits {
                if seenPayloads.insert(hit.payload).inserted {
                    results.append(hit)
                    foundNew = true
                }
            }

            // If small or undecoded, run WeChat DeepSR 2x super-resolution and retry decoding!
            if !foundNew, let srImg = try? superResolve2x(crop) {
                let sx = Float(crop.width) / Float(srImg.width)
                let sy = Float(crop.height) / Float(srImg.height)
                for hit in decodeWithVision(srImg, offset: expanded.origin, scaleX: sx, scaleY: sy, usedSR: true) {
                    if seenPayloads.insert(hit.payload).inserted {
                        results.append(hit)
                    }
                }
            }
        }

        return results
    }

    /// Runs `QBarDetV1.7.0.26` (NanoDet GFL 3-stride `[16, 32, 64]` detector on 448x448 grayscale).
    public func detectCandidateBoxes(
        in cgImage: CGImage,
        scoreThreshold: Float = 0.30,
        iouThreshold: Float = 0.45
    ) throws -> [(rect: CGRect, score: Float)] {
        let model = try registry.model(for: .qbarDet)
        guard let lb = ImageUtils.letterboxTopLeftRGBA(cgImage: cgImage, dstSize: detSize, fillGray: 0) else {
            return []
        }

        let arr = try MLMultiArray(shape: [1, 1, NSNumber(value: detSize), NSNumber(value: detSize)], dataType: .float32)
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: detSize * detSize)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<(detSize * detSize) {
            let b = i * 4
            let gray = 0.299 * Float(lb.rgba[b]) + 0.587 * Float(lb.rgba[b + 1]) + 0.114 * Float(lb.rgba[b + 2])
            ptr[i] = gray * inv255
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)

        let origW = Float(cgImage.width)
        let origH = Float(cgImage.height)
        var candidates: [(rect: CGRect, score: Float)] = []

        for stride in [16, 32, 64] {
            guard let clsArr = out.featureValue(for: "cls_pred_stride_\(stride)")?.multiArrayValue,
                  let disArr = out.featureValue(for: "dis_pred_stride_\(stride)")?.multiArrayValue else {
                continue
            }
            let grid = detSize / stride
            let numCells = clsArr.shape[1].intValue // grid * grid
            let numClasses = clsArr.shape[2].intValue // 6
            let numDist = disArr.shape[2].intValue // 44 = 4 * 11
            let regBins = numDist / 4 // 11 (0..10)

            let cS1 = clsArr.strides[1].intValue, cS2 = clsArr.strides[2].intValue
            let dS1 = disArr.strides[1].intValue, dS2 = disArr.strides[2].intValue

            for idx in 0..<numCells {
                var bestScore: Float = 0
                for c in 0..<numClasses {
                    let sc = readFloat(clsArr, idx: idx * cS1 + c * cS2)
                    if sc > bestScore { bestScore = sc }
                }
                guard bestScore >= scoreThreshold else { continue }

                // GFL distribution focal loss expectation across 4 sides (left, top, right, bottom).
                var dists: [Float] = [0, 0, 0, 0]
                for side in 0..<4 {
                    let off = side * regBins
                    var maxLogit: Float = -Float.greatestFiniteMagnitude
                    for b in 0..<regBins {
                        let v = readFloat(disArr, idx: idx * dS1 + (off + b) * dS2)
                        if v > maxLogit { maxLogit = v }
                    }
                    var expSum: Float = 0
                    var weighted: Float = 0
                    for b in 0..<regBins {
                        let e = exp(readFloat(disArr, idx: idx * dS1 + (off + b) * dS2) - maxLogit)
                        expSum += e
                        weighted += e * Float(b)
                    }
                    dists[side] = (weighted / max(expSum, 1e-6)) * Float(stride)
                }

                let gx = Float(idx % grid) + 0.5
                let gy = Float(idx / grid) + 0.5
                let cx = gx * Float(stride)
                let cy = gy * Float(stride)
                let x1 = max(0, min(origW, (cx - dists[0]) * lb.scaleX))
                let y1 = max(0, min(origH, (cy - dists[1]) * lb.scaleY))
                let x2 = max(0, min(origW, (cx + dists[2]) * lb.scaleX))
                let y2 = max(0, min(origH, (cy + dists[3]) * lb.scaleY))
                if x2 - x1 >= 8 && y2 - y1 >= 8 {
                    candidates.append((CGRect(x: CGFloat(x1), y: CGFloat(y1), width: CGFloat(x2 - x1), height: CGFloat(y2 - y1)), bestScore))
                }
            }
        }

        candidates.sort { $0.score > $1.score }
        var kept: [(rect: CGRect, score: Float)] = []
        for c in candidates {
            let overlaps = kept.contains { k in
                let inter = c.rect.intersection(k.rect)
                guard !inter.isNull else { return false }
                let ia = inter.width * inter.height
                let ua = c.rect.width * c.rect.height + k.rect.width * k.rect.height - ia
                return ua > 0 && Float(ia / ua) > iouThreshold
            }
            if !overlaps { kept.append(c) }
        }
        return kept
    }

    /// Runs `DeepSR_REPSR_R_M4C16_Flip_ep24` (224x224 grayscale `[0, 255]` -> 448x448 2x super-resolved grayscale).
    public func superResolve2x(_ cgImage: CGImage) throws -> CGImage? {
        let model = try registry.model(for: .deepSR)
        guard let gray = ImageUtils.renderGray(cgImage: cgImage, width: srInSize, height: srInSize) else {
            return nil
        }

        let arr = try MLMultiArray(shape: [1, 1, NSNumber(value: srInSize), NSNumber(value: srInSize)], dataType: .float32)
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: srInSize * srInSize)
        for i in 0..<(srInSize * srInSize) {
            ptr[i] = Float(gray[i])
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)
        guard let outName = model.modelDescription.outputDescriptionsByName.keys.first,
              let outArr = out.featureValue(for: outName)?.multiArrayValue else {
            return nil
        }

        let outH = outArr.shape[2].intValue // 448
        let outW = outArr.shape[3].intValue // 448
        let sH = outArr.strides[2].intValue
        let sW = outArr.strides[3].intValue
        var bytes = [UInt8](repeating: 0, count: outW * outH)
        for y in 0..<outH {
            for x in 0..<outW {
                let v = readFloat(outArr, idx: y * sH + x * sW)
                bytes[y * outW + x] = UInt8(max(0, min(255, v.rounded())))
            }
        }
        return ImageUtils.makeGrayCGImage(bytes: bytes, width: outW, height: outH)
    }

    private func decodeWithVision(
        _ cgImage: CGImage,
        offset: CGPoint,
        scaleX: Float,
        scaleY: Float,
        usedSR: Bool
    ) -> [QBarDetection] {
        let req = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([req])) != nil,
              let obs = req.results else {
            return []
        }

        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        return obs.compactMap { item in
            guard let payload = item.payloadStringValue, !payload.isEmpty else { return nil }
            let bb = item.boundingBox // Vision normalized bottom-left origin
            let rx = offset.x + bb.minX * w * CGFloat(scaleX)
            let ry = offset.y + (1.0 - bb.maxY) * h * CGFloat(scaleY)
            let rw = bb.width * w * CGFloat(scaleX)
            let rh = bb.height * h * CGFloat(scaleY)
            return QBarDetection(
                payload: payload,
                symbology: item.symbology.rawValue.replacingOccurrences(of: "VNBarcodeSymbology", with: ""),
                rect: CGRect(x: rx, y: ry, width: rw, height: rh),
                confidence: item.confidence,
                usedSuperResolution: usedSR
            )
        }
    }

    @inline(__always)
    private func readFloat(_ arr: MLMultiArray, idx: Int) -> Float {
        if arr.dataType == .float16 {
            return Float(arr.dataPointer.bindMemory(to: Float16.self, capacity: idx + 1)[idx])
        } else {
            return arr.dataPointer.bindMemory(to: Float.self, capacity: idx + 1)[idx]
        }
    }
}
