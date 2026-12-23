import Foundation

/// User-selectable application display language.
/// `.system` follows macOS preferred languages automatically.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("language.system")
        case .zhHans: return "简体中文"
        case .en:     return "English"
        }
    }
}

/// Lightweight localization resolver shared by `WeSnapCore` and `WeSnap`.
/// Resolves `.lproj` bundles from `Bundle.main` (for `WeSnap.app`) and falls back to `Bundle.module` (for `swift test` / `swift run`).
public enum L10n {
    private static let supportedLanguages = ["en", "zh-Hans"]

    public static func effectiveLanguageCode(
        for language: AppLanguage = WeSnapSettings.shared.appLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch language {
        case .en:
            return "en"
        case .zhHans:
            return "zh-Hans"
        case .system:
            if let matched = Bundle.preferredLocalizations(
                from: supportedLanguages,
                forPreferences: preferredLanguages
            ).first {
                return matched
            }
            if let first = preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
                return "zh-Hans"
            }
            return "en"
        }
    }

    public static var currentLocale: Locale {
        Locale(identifier: effectiveLanguageCode())
    }

    public static func bundle(
        for language: AppLanguage = WeSnapSettings.shared.appLanguage,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bundle {
        let code = effectiveLanguageCode(for: language, preferredLanguages: preferredLanguages)
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        if let path = Bundle.module.path(forResource: code, ofType: "lproj"),
           let localized = Bundle(path: path) {
            return localized
        }
        return Bundle.main
    }

    public static func tr(
        _ key: String,
        language: AppLanguage = WeSnapSettings.shared.appLanguage
    ) -> String {
        let b = bundle(for: language)
        return b.localizedString(forKey: key, value: key, table: "Localizable")
    }

    public static func tr(
        _ key: String,
        language: AppLanguage = WeSnapSettings.shared.appLanguage,
        _ args: CVarArg...
    ) -> String {
        let format = tr(key, language: language)
        let locale = Locale(identifier: effectiveLanguageCode(for: language))
        return String(format: format, locale: locale, arguments: args)
    }
}
