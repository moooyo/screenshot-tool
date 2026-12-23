import Foundation
import CoreGraphics
import UniformTypeIdentifiers

public enum SaveImageFormat: String, CaseIterable, Identifiable, Sendable {
    case png
    case jpg

    public var id: String { rawValue }
    public var displayName: String { self == .png ? "PNG" : "JPEG" }
    public var fileExtension: String { rawValue }
    public var contentType: UTType { self == .png ? .png : .jpeg }
}

public extension Notification.Name {
    static let weSnapHotKeysDidChange = Notification.Name("com.moooyo.wesnap.hotKeysDidChange")
    static let weSnapLanguageDidChange = Notification.Name("com.moooyo.wesnap.languageDidChange")
}

/// Centralized persistent settings for WeSnap backed by `UserDefaults`.
public final class WeSnapSettings: @unchecked Sendable {
    public static let shared = WeSnapSettings()

    private enum Keys {
        static let captureHotKey = "weSnap.captureHotKey"
        static let longScreenshotHotKey = "weSnap.longScreenshotHotKey"
        static let defaultSaveDirectoryPath = "weSnap.defaultSaveDirectoryPath"
        static let autoSaveWithoutDialog = "weSnap.autoSaveWithoutDialog"
        static let saveFormat = "weSnap.saveFormat"
        static let privacyThreshold = "privacyConfidenceThreshold"
        static let privacyCategories = "weSnap.privacyCategories"
        static let redactionStyle = "weSnap.redactionStyle"
        static let showMagnifier = "weSnap.showMagnifier"
        static let appLanguage = "weSnap.appLanguage"
        static let hasRequestedScreenRecordingPermission = "weSnap.hasRequestedScreenRecordingPermission"
        static let hasRequestedAccessibilityPermission = "weSnap.hasRequestedAccessibilityPermission"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hasRequestedScreenRecordingPermission: Bool {
        get { defaults.bool(forKey: Keys.hasRequestedScreenRecordingPermission) }
        set { defaults.set(newValue, forKey: Keys.hasRequestedScreenRecordingPermission) }
    }

    public var hasRequestedAccessibilityPermission: Bool {
        get { defaults.bool(forKey: Keys.hasRequestedAccessibilityPermission) }
        set { defaults.set(newValue, forKey: Keys.hasRequestedAccessibilityPermission) }
    }

    public var appLanguage: AppLanguage {
        get {
            guard let raw = defaults.string(forKey: Keys.appLanguage),
                  let lang = AppLanguage(rawValue: raw) else { return .system }
            return lang
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.appLanguage)
            NotificationCenter.default.post(name: .weSnapLanguageDidChange, object: nil)
        }
    }

    public var captureHotKey: HotKeyDescriptor {
        get { loadHotKey(forKey: Keys.captureHotKey) ?? .defaultCapture }
        set {
            saveHotKey(newValue, forKey: Keys.captureHotKey)
            NotificationCenter.default.post(name: .weSnapHotKeysDidChange, object: nil)
        }
    }

    public var longScreenshotHotKey: HotKeyDescriptor {
        get { loadHotKey(forKey: Keys.longScreenshotHotKey) ?? .defaultLongScreenshot }
        set {
            saveHotKey(newValue, forKey: Keys.longScreenshotHotKey)
            NotificationCenter.default.post(name: .weSnapHotKeysDidChange, object: nil)
        }
    }

    public var defaultSaveDirectory: URL {
        get {
            if let path = defaults.string(forKey: Keys.defaultSaveDirectoryPath), !path.isEmpty {
                let expanded = (path as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                    return URL(fileURLWithPath: expanded, isDirectory: true)
                }
            }
            return Self.fallbackDesktopDirectory
        }
        set {
            defaults.set(newValue.path, forKey: Keys.defaultSaveDirectoryPath)
        }
    }

    public static var fallbackDesktopDirectory: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public var autoSaveWithoutDialog: Bool {
        get { defaults.bool(forKey: Keys.autoSaveWithoutDialog) }
        set { defaults.set(newValue, forKey: Keys.autoSaveWithoutDialog) }
    }

    public var saveFormat: SaveImageFormat {
        get {
            guard let raw = defaults.string(forKey: Keys.saveFormat),
                  let fmt = SaveImageFormat(rawValue: raw) else { return .png }
            return fmt
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.saveFormat) }
    }

    public var privacyConfidenceThreshold: Double {
        get {
            let v = defaults.double(forKey: Keys.privacyThreshold)
            return v > 0 ? v : 0.55
        }
        set { defaults.set(newValue, forKey: Keys.privacyThreshold) }
    }

    /// Distinguishes "never set" (returns default `[0, 1, 2, 3]`) from an explicitly saved empty array `[]`.
    public var privacyCategories: Set<PrivacyCategory> {
        get {
            guard defaults.object(forKey: Keys.privacyCategories) != nil,
                  let raw = defaults.array(forKey: Keys.privacyCategories) as? [Int] else {
                return PrivacyCategory.defaultEnabled
            }
            return Set(raw.compactMap(PrivacyCategory.init(rawValue:)))
        }
        set {
            let sorted = newValue.map(\.rawValue).sorted()
            defaults.set(sorted, forKey: Keys.privacyCategories)
        }
    }

    public var redactionStyle: RedactionStyle {
        get {
            guard let raw = defaults.string(forKey: Keys.redactionStyle),
                  let style = RedactionStyle(rawValue: raw) else {
                return .mosaic
            }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.redactionStyle) }
    }

    public var showMagnifier: Bool {
        get { defaults.bool(forKey: Keys.showMagnifier) }
        set { defaults.set(newValue, forKey: Keys.showMagnifier) }
    }

    public static var desktopDirectory: URL { fallbackDesktopDirectory }
    public static var picturesDirectory: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first ?? fallbackDesktopDirectory
    }
    public static var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fallbackDesktopDirectory
    }

    /// Localized display name for a save folder (Desktop / Pictures / Downloads / folder display name).
    public static func displayName(forFolder url: URL) -> String {
        let std = url.standardizedFileURL.path
        if std == desktopDirectory.standardizedFileURL.path {
            return L10n.tr("prefs.saving.desktop")
        }
        if std == picturesDirectory.standardizedFileURL.path {
            return L10n.tr("prefs.saving.pictures")
        }
        if std == downloadsDirectory.standardizedFileURL.path {
            return L10n.tr("prefs.saving.downloads")
        }
        return FileManager.default.displayName(atPath: std)
    }

    public func suggestedFilename(prefix: String = "WeSnap", date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        return "\(prefix)_\(f.string(from: date)).\(saveFormat.fileExtension)"
    }

    /// Saves `image` directly into `defaultSaveDirectory` with a unique timestamped filename.
    @discardableResult
    public func quickSave(_ image: CGImage, prefix: String = "WeSnap") throws -> URL {
        let dir = defaultSaveDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var candidate = dir.appendingPathComponent(suggestedFilename(prefix: prefix))
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let stem = (suggestedFilename(prefix: prefix) as NSString).deletingPathExtension
            candidate = dir.appendingPathComponent("\(stem)_\(suffix).\(saveFormat.fileExtension)")
            suffix += 1
        }
        try ImageUtils.save(image, to: candidate)
        return candidate
    }

    public func resetHotKeysToDefault() {
        defaults.removeObject(forKey: Keys.captureHotKey)
        defaults.removeObject(forKey: Keys.longScreenshotHotKey)
        NotificationCenter.default.post(name: .weSnapHotKeysDidChange, object: nil)
    }

    public func resetSaveDirectoryToDefault() {
        defaults.removeObject(forKey: Keys.defaultSaveDirectoryPath)
    }

    private func loadHotKey(forKey key: String) -> HotKeyDescriptor? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(HotKeyDescriptor.self, from: data)
    }

    private func saveHotKey(_ hk: HotKeyDescriptor, forKey key: String) {
        if let data = try? JSONEncoder().encode(hk) {
            defaults.set(data, forKey: key)
        }
    }
}
