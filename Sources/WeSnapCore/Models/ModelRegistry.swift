import Foundation
import CoreML

public enum WeSnapModelKind: String, CaseIterable, Sendable {
    case privacyDetect = "PrivacyDetectV8.0.26"
    case textDet = "text_det_fp16_v2"
    case textRec = "text_rec_zh13562_fp16_v2"
    case paragraphDet = "paragraph_det_fp16_v2"
    case qbarDet = "QBarDetV1.7.0.26"
    case qbarSeg = "QBarSegV1.1.0.26"
    case deepSR = "DeepSR_REPSR_R_M4C16_Flip_ep24"

    public var displayName: String {
        switch self {
        case .privacyDetect: return "Privacy Detect (Auto Mosaic)"
        case .textDet: return "OCR Text Detection"
        case .textRec: return "OCR Chinese Recognition"
        case .paragraphDet: return "OCR Paragraph Layout"
        case .qbarDet: return "QBar QR Detection"
        case .qbarSeg: return "QBar QR Segmentation"
        case .deepSR: return "QBar 2x Super-Resolution"
        }
    }
}

public enum ModelRegistryError: Error, LocalizedError {
    case modelsDirectoryNotFound
    case modelNotFound(WeSnapModelKind, URL)
    case charsetNotFound(URL)

    public var errorDescription: String? {
        switch self {
        case .modelsDirectoryNotFound:
            return "WeSnap CoreML models directory not found. Run scripts/prepare_models.sh first."
        case .modelNotFound(let kind, let dir):
            return "Compiled CoreML model \(kind.rawValue).mlmodelc not found in \(dir.path)."
        case .charsetNotFound(let url):
            return "OCR charset file not found at \(url.path)."
        }
    }
}

/// Locates, lazily loads, and caches all compiled CoreML models and OCR charset.
public final class ModelRegistry: @unchecked Sendable {
    public static let shared = ModelRegistry()

    private let lock = NSLock()
    private var explicitDirectory: URL?
    private var cache: [WeSnapModelKind: MLModel] = [:]
    private var cachedCharset: [String]?

    public init(modelsDirectory: URL? = nil) {
        self.explicitDirectory = modelsDirectory
    }

    public func setModelsDirectory(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        explicitDirectory = url
        cache.removeAll()
        cachedCharset = nil
    }

    public func resolveModelsDirectory() -> URL? {
        lock.lock()
        let explicit = explicitDirectory
        lock.unlock()

        if let explicit, FileManager.default.fileExists(atPath: explicit.path) {
            return explicit
        }
        if let env = ProcessInfo.processInfo.environment["WESNAP_MODELS_DIR"] {
            let url = URL(fileURLWithPath: env)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("Models"),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let cwdModels = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models")
        if FileManager.default.fileExists(atPath: cwdModels.path) {
            return cwdModels
        }
        return nil
    }

    public func availableModels() -> [WeSnapModelKind: Bool] {
        guard let dir = resolveModelsDirectory() else {
            return Dictionary(uniqueKeysWithValues: WeSnapModelKind.allCases.map { ($0, false) })
        }
        var status: [WeSnapModelKind: Bool] = [:]
        for kind in WeSnapModelKind.allCases {
            let mlc = dir.appendingPathComponent("\(kind.rawValue).mlmodelc")
            status[kind] = FileManager.default.fileExists(atPath: mlc.path)
        }
        return status
    }

    public func model(for kind: WeSnapModelKind) throws -> MLModel {
        lock.lock()
        if let existing = cache[kind] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let dir = resolveModelsDirectory() else {
            throw ModelRegistryError.modelsDirectoryNotFound
        }
        let compiledURL = dir.appendingPathComponent("\(kind.rawValue).mlmodelc")
        guard FileManager.default.fileExists(atPath: compiledURL.path) else {
            throw ModelRegistryError.modelNotFound(kind, dir)
        }

        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let loaded = try MLModel(contentsOf: compiledURL, configuration: cfg)

        lock.lock()
        cache[kind] = loaded
        lock.unlock()
        return loaded
    }

    public func ocrCharset() throws -> [String] {
        lock.lock()
        if let existing = cachedCharset {
            lock.unlock()
            return existing
        }
        lock.unlock()

        guard let dir = resolveModelsDirectory() else {
            throw ModelRegistryError.modelsDirectoryNotFound
        }
        let url = dir.appendingPathComponent("charset_zh13562.txt")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ModelRegistryError.charsetNotFound(url)
        }
        let content = try String(contentsOf: url, encoding: .utf8)
        let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let trimmed = lines.last == "" ? Array(lines.dropLast()) : lines

        lock.lock()
        cachedCharset = trimmed
        lock.unlock()
        return trimmed
    }
}
