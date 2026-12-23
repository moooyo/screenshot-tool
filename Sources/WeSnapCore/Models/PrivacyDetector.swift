import Foundation
import CoreML
import CoreGraphics

public enum PrivacyCategory: Int, CaseIterable, Sendable {
    case avatar = 0
    case nickname = 1
    case face = 2
    case codeOrID = 3
    case chatText = 4

    public static let defaultEnabled: Set<PrivacyCategory> = [.avatar, .nickname, .face, .codeOrID]

    public var label: String {
        switch self {
        case .avatar: return L10n.tr("privacy.category.avatar")
        case .nickname: return L10n.tr("privacy.category.nickname")
        case .face: return L10n.tr("privacy.category.face")
        case .codeOrID: return L10n.tr("privacy.category.code_id")
        case .chatText: return L10n.tr("privacy.category.text")
        }
    }
}

public struct PrivacyRegion: Identifiable, Sendable {
    public let id: UUID
    public let category: PrivacyCategory
    public let score: Float
    /// Pixel coordinates in top-left origin relative to the input `CGImage`.
    public var rect: CGRect
    public var enabled: Bool

    public init(id: UUID = UUID(), category: PrivacyCategory, score: Float, rect: CGRect, enabled: Bool = true) {
        self.id = id
        self.category = category
        self.score = score
        self.rect = rect
        self.enabled = enabled
    }
}

/// Pure Swift + CoreML implementation of WeChat's PrivacyDetectV8 model.
public final class PrivacyDetector: @unchecked Sendable {
    private let registry: ModelRegistry
    private let inputSize = 640

    public init(registry: ModelRegistry = .shared) {
        self.registry = registry
    }

    /// Runs `PrivacyDetectV8.0.26` on `cgImage`.
    /// Default categories enable avatars, nicknames, faces, and sensitive codes/IDs (QR, barcodes,
    /// phone numbers, emails) while keeping general chat text off unless explicitly toggled.
    /// Default threshold `0.55` cleanly separates real nicknames/sensitive items from body-text noise.
    public func detect(
        in cgImage: CGImage,
        confidenceThreshold: Float = 0.55,
        iouThreshold: Float = 0.50,
        defaultEnabledCategories: Set<PrivacyCategory> = PrivacyCategory.defaultEnabled
    ) throws -> [PrivacyRegion] {
        let model = try registry.model(for: .privacyDetect)
        guard let lb = ImageUtils.letterboxTopLeftRGBA(cgImage: cgImage, dstSize: inputSize, fillGray: 0) else {
            return []
        }

        let arr = try MLMultiArray(
            shape: [1, 3, NSNumber(value: inputSize), NSNumber(value: inputSize)],
            dataType: .float32
        )
        let ptr = arr.dataPointer.bindMemory(to: Float.self, capacity: 3 * inputSize * inputSize)
        let plane = inputSize * inputSize
        let inv255: Float = 1.0 / 255.0
        for i in 0..<plane {
            let base = i * 4
            ptr[i] = Float(lb.rgba[base]) * inv255
            ptr[plane + i] = Float(lb.rgba[base + 1]) * inv255
            ptr[2 * plane + i] = Float(lb.rgba[base + 2]) * inv255
        }

        let inputName = model.modelDescription.inputDescriptionsByName.keys.first ?? "input"
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: arr)])
        let out = try model.prediction(from: provider)

        guard let outName = model.modelDescription.outputDescriptionsByName.keys.first,
              let outArr = out.featureValue(for: outName)?.multiArrayValue else {
            return []
        }

        let channels = outArr.shape[1].intValue // 9 = 4 box + 5 classes
        let anchors = outArr.shape[2].intValue  // 8400
        let sC = outArr.strides[1].intValue
        let sA = outArr.strides[2].intValue
        let isFP16 = (outArr.dataType == .float16)

        @inline(__always)
        func val(_ c: Int, _ a: Int) -> Float {
            let idx = c * sC + a * sA
            if isFP16 {
                return Float(outArr.dataPointer.bindMemory(to: Float16.self, capacity: idx + 1)[idx])
            } else {
                return outArr.dataPointer.bindMemory(to: Float.self, capacity: idx + 1)[idx]
            }
        }

        let origW = Float(cgImage.width)
        let origH = Float(cgImage.height)
        var candidates: [PrivacyRegion] = []
        candidates.reserveCapacity(64)

        for a in 0..<anchors {
            var bestIdx = 0
            var bestScore: Float = -1
            for c in 4..<channels {
                let sc = val(c, a)
                if sc > bestScore {
                    bestScore = sc
                    bestIdx = c - 4
                }
            }
            guard bestScore >= confidenceThreshold,
                  let cat = PrivacyCategory(rawValue: bestIdx) else { continue }

            let cx = val(0, a)
            let cy = val(1, a)
            let bw = val(2, a)
            let bh = val(3, a)
            let x1 = max(0, min(origW, (cx - 0.5 * bw) * lb.scaleX))
            let y1 = max(0, min(origH, (cy - 0.5 * bh) * lb.scaleY))
            let x2 = max(0, min(origW, (cx + 0.5 * bw) * lb.scaleX))
            let y2 = max(0, min(origH, (cy + 0.5 * bh) * lb.scaleY))
            guard x2 - x1 >= 4, y2 - y1 >= 4 else { continue }

            candidates.append(PrivacyRegion(
                category: cat,
                score: bestScore,
                rect: CGRect(x: CGFloat(x1), y: CGFloat(y1), width: CGFloat(x2 - x1), height: CGFloat(y2 - y1)),
                enabled: defaultEnabledCategories.contains(cat)
            ))
        }

        candidates.sort { $0.score > $1.score }
        var kept: [PrivacyRegion] = []
        for cand in candidates {
            var suppressed = false
            for k in kept {
                let inter = cand.rect.intersection(k.rect)
                if !inter.isNull {
                    let interArea = inter.width * inter.height
                    let unionArea = cand.rect.width * cand.rect.height + k.rect.width * k.rect.height - interArea
                    if unionArea > 0 && Float(interArea / unionArea) > iouThreshold {
                        suppressed = true
                        break
                    }
                }
            }
            if !suppressed { kept.append(cand) }
        }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(origW), height: CGFloat(origH))
        return kept.map { reg in
            var padded = reg
            padded.rect = Self.paddedRect(reg.rect, category: reg.category, imageBounds: bounds)
            return padded
        }
    }

    /// Expands a tight model bounding box slightly after NMS so anti-aliased edges and glyph strokes never leak.
    public static func paddedRect(_ rect: CGRect, category: PrivacyCategory, imageBounds: CGRect) -> CGRect {
        let padX: CGFloat
        let padY: CGFloat
        switch category {
        case .avatar, .face:
            padX = min(10, max(3, rect.width * 0.04))
            padY = min(10, max(3, rect.height * 0.04))
        case .nickname, .codeOrID, .chatText:
            padX = min(14, max(4, rect.width * 0.06))
            padY = min(10, max(3, rect.height * 0.10))
        }
        return rect.insetBy(dx: -padX, dy: -padY).intersection(imageBounds)
    }
}
