import Foundation

/// Supported UI language preference (follows macOS system language by default, with optional in-app override).
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: L10n.t("跟随系统", "System Default")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }
}

/// Lightweight, zero-dependency bilingual localization engine (`zh-Hans` / `en`).
/// Thread-safe and zero-I/O per lookup; works identically in app bundles and `swift test`.
public enum L10n {
    public static let defaultsKey = "CaptureAir.appLanguage"

    private final class StateBox: @unchecked Sendable {
        let lock = NSLock()
        var cachedOverride: AppLanguage?
    }

    private static let state = StateBox()

    /// Current user language override (`system` by default).
    public static var currentOverride: AppLanguage {
        state.lock.lock()
        defer { state.lock.unlock() }
        if let cached = state.cachedOverride {
            return cached
        }
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
        let resolved = AppLanguage(rawValue: raw) ?? .system
        state.cachedOverride = resolved
        return resolved
    }

    /// Updates the in-app language override and synchronizes `AppleLanguages` so native macOS dialogs
    /// (`NSSavePanel`, `NSOpenPanel`, permission alerts) match after relaunch.
    public static func setOverride(_ language: AppLanguage, syncAppleLanguages: Bool = true) {
        state.lock.lock()
        state.cachedOverride = language
        state.lock.unlock()

        UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
        if syncAppleLanguages {
            switch language {
            case .system:
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            case .zhHans:
                UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
            case .en:
                UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
            }
        }
    }

    /// Resolves whether English is active right now.
    public static var isEnglish: Bool {
        switch currentOverride {
        case .en:
            return true
        case .zhHans:
            return false
        case .system:
            guard let preferred = Locale.preferredLanguages.first?.lowercased() else {
                return false
            }
            return !preferred.hasPrefix("zh")
        }
    }

    /// Returns the localized string for the active language (`zh-Hans` or `en`).
    @inline(__always)
    public static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }

    /// Localized app display name (`拾屏` in Chinese, `Capture Air` in English).
    public static var appName: String {
        t("拾屏", "Capture Air")
    }
}
