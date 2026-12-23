import Foundation
import CoreGraphics
import AppKit

public enum CaptureHistoryKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case screenshot
    case longScreenshot

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .screenshot: return "Screenshot"
        case .longScreenshot: return "Long"
        }
    }
}

public struct CaptureHistoryItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let kind: CaptureHistoryKind
    public let width: Int
    public let height: Int
    public let imageFilename: String
    public let thumbFilename: String

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        kind: CaptureHistoryKind,
        width: Int,
        height: Int,
        imageFilename: String,
        thumbFilename: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.width = width
        self.height = height
        self.imageFilename = imageFilename
        self.thumbFilename = thumbFilename
    }
}

public extension Notification.Name {
    static let weSnapHistoryDidChange = Notification.Name("com.moooyo.wesnap.historyDidChange")
}

/// Persistent local capture history store saving full-resolution PNGs + lightweight thumbnails.
public final class CaptureHistoryStore: @unchecked Sendable {
    public static let shared = CaptureHistoryStore()

    public let directory: URL
    public let maxItems: Int

    private let lock = NSLock()
    private var items: [CaptureHistoryItem] = []
    private let indexURL: URL

    public init(directory: URL? = nil, maxItems: Int = 50) {
        let base = directory ?? Self.defaultDirectory
        self.directory = base
        self.maxItems = max(1, maxItems)
        self.indexURL = base.appendingPathComponent("index.json")
        loadIndex()
    }

    public static var defaultDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("WeSnap/History", isDirectory: true)
    }

    public func allItems() -> [CaptureHistoryItem] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }

    /// Saves `image` into the history store synchronously and returns the created metadata item.
    @discardableResult
    public func record(image: CGImage, kind: CaptureHistoryKind) throws -> CaptureHistoryItem {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let id = UUID()
        let imgName = "\(id.uuidString).png"
        let thumbName = "\(id.uuidString)_thumb.jpg"
        let imgURL = directory.appendingPathComponent(imgName)
        let thumbURL = directory.appendingPathComponent(thumbName)

        try ImageUtils.save(image, to: imgURL)
        if let thumb = makeThumbnail(from: image, kind: kind),
           let jpg = ImageUtils.jpegData(from: thumb, quality: 0.84) {
            try? jpg.write(to: thumbURL, options: .atomic)
        }

        let item = CaptureHistoryItem(
            id: id,
            createdAt: Date(),
            kind: kind,
            width: image.width,
            height: image.height,
            imageFilename: imgName,
            thumbFilename: thumbName
        )

        var evicted: [CaptureHistoryItem] = []
        lock.lock()
        items.insert(item, at: 0)
        if items.count > maxItems {
            evicted = Array(items[maxItems...])
            items.removeSubrange(maxItems...)
        }
        saveIndexLocked()
        lock.unlock()

        for old in evicted {
            removeFiles(for: old)
        }
        notifyChanged()
        return item
    }

    /// Convenience fire-and-forget async recorder so UI capture dismissal stays instantaneous.
    public func recordAsync(image: CGImage, kind: CaptureHistoryKind) {
        let store = self
        Task.detached(priority: .utility) {
            _ = try? store.record(image: image, kind: kind)
        }
    }

    public func imageURL(for item: CaptureHistoryItem) -> URL {
        directory.appendingPathComponent(item.imageFilename)
    }

    public func thumbnailURL(for item: CaptureHistoryItem) -> URL {
        directory.appendingPathComponent(item.thumbFilename)
    }

    public func loadCGImage(for item: CaptureHistoryItem) -> CGImage? {
        guard let ns = NSImage(contentsOf: imageURL(for: item)) else { return nil }
        return ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    public func loadThumbnailNSImage(for item: CaptureHistoryItem) -> NSImage? {
        let tURL = thumbnailURL(for: item)
        if FileManager.default.fileExists(atPath: tURL.path),
           let img = NSImage(contentsOf: tURL) {
            if !needsThumbnailUpgrade(existingThumb: img, item: item) {
                return img
            }
            if let orig = loadCGImage(for: item),
               let upgraded = makeThumbnail(from: orig, kind: item.kind) {
                if let jpg = ImageUtils.jpegData(from: upgraded, quality: 0.84) {
                    try? jpg.write(to: tURL, options: .atomic)
                }
                return NSImage(cgImage: upgraded, size: NSSize(width: upgraded.width, height: upgraded.height))
            }
            return img
        }
        return NSImage(contentsOf: imageURL(for: item))
    }

    public func delete(id: UUID) {
        lock.lock()
        guard let idx = items.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        let removed = items.remove(at: idx)
        saveIndexLocked()
        lock.unlock()

        removeFiles(for: removed)
        notifyChanged()
    }

    public func clearAll() {
        lock.lock()
        let snapshot = items
        items.removeAll()
        saveIndexLocked()
        lock.unlock()

        for item in snapshot {
            removeFiles(for: item)
        }
        notifyChanged()
    }

    private func removeFiles(for item: CaptureHistoryItem) {
        try? FileManager.default.removeItem(at: imageURL(for: item))
        try? FileManager.default.removeItem(at: thumbnailURL(for: item))
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([CaptureHistoryItem].self, from: data) else {
            return
        }
        // Keep only entries whose backing image still exists on disk.
        let valid = decoded.filter { FileManager.default.fileExists(atPath: imageURL(for: $0).path) }
        lock.lock()
        items = valid
        lock.unlock()
    }

    private func saveIndexLocked() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func notifyChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .weSnapHistoryDidChange, object: nil)
        }
    }

    private func expectedThumbnailPixelSize(origW: Int, origH: Int, kind: CaptureHistoryKind) -> (width: Int, height: Int) {
        let targetH = 344.0
        let maxW = 1376.0
        if kind == .longScreenshot {
            let cropH = min(origH, max(1, Int((Double(origW) / 0.74).rounded())))
            let scale = min(1.0, targetH / Double(cropH))
            return (max(1, Int((Double(origW) * scale).rounded())), max(1, Int((Double(cropH) * scale).rounded())))
        } else {
            let scale = min(1.0, min(targetH / Double(origH), maxW / Double(origW)))
            return (max(1, Int((Double(origW) * scale).rounded())), max(1, Int((Double(origH) * scale).rounded())))
        }
    }

    private func needsThumbnailUpgrade(existingThumb: NSImage, item: CaptureHistoryItem) -> Bool {
        guard item.width > 0, item.height > 0,
              let cg = existingThumb.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }
        let expected = expectedThumbnailPixelSize(origW: item.width, origH: item.height, kind: item.kind)
        return cg.width + 2 < expected.width || cg.height + 2 < expected.height
    }

    /// Generates high-DPI history thumbnails (05-menubar-history.md):
    /// - Normal: height 344px, width <= 1376px, no upscaling.
    /// - Long: top-cropped to 0.74 aspect ratio, then scaled to height 344px.
    /// - Pre-fills white so transparent rounded window corners never turn black.
    private func makeThumbnail(from cgImage: CGImage, kind: CaptureHistoryKind) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        let source: CGImage
        if kind == .longScreenshot {
            let cropH = min(h, max(1, Int((Double(w) / 0.74).rounded())))
            if cropH < h, let cropped = cgImage.cropping(to: CGRect(x: 0, y: 0, width: w, height: cropH)) {
                source = cropped
            } else {
                source = cgImage
            }
        } else {
            source = cgImage
        }

        let target = expectedThumbnailPixelSize(origW: w, origH: h, kind: kind)
        let nw = target.width
        let nh = target.height
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: nw * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: nw, height: nh))
        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage()
    }
}
