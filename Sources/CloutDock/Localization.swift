import Foundation

enum AppLanguage: String, Codable, CaseIterable, Identifiable, Hashable {
    case system
    case german = "de"
    case english = "en"
    case spanish = "es"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: return L10n.text("Systemsprache")
        case .german: return "Deutsch"
        case .english: return "English"
        case .spanish: return "Español"
        }
    }

    static func resolve(preferredLanguages: [String]) -> AppLanguage {
        for preference in preferredLanguages {
            let code = preference.replacingOccurrences(of: "_", with: "-")
                .split(separator: "-").first.map(String.init)?.lowercased()
            if let code, let language = AppLanguage(rawValue: code), language != .system { return language }
        }
        return .english
    }

    var resolved: AppLanguage {
        self == .system ? Self.resolve(preferredLanguages: Locale.preferredLanguages) : self
    }

    var locale: Locale {
        switch resolved {
        case .german: return Locale(identifier: "de_AT")
        case .spanish: return Locale(identifier: "es_ES")
        case .english, .system: return Locale(identifier: "en_US")
        }
    }
}

/// Explicit resource-bundle lookups let the user change the app language without
/// restarting macOS or replacing global AppleLanguages preferences.
enum L10n {
    private static let lock = NSLock()
    private static var selection = AppLanguage.system
    static var language: AppLanguage {
        get { lock.lock(); defer { lock.unlock() }; return selection }
        set { lock.lock(); defer { lock.unlock() }; selection = newValue }
    }
    static var resolvedLanguage: AppLanguage { language.resolved }
    static var locale: Locale { language.locale }

    private static let bundles: [AppLanguage: Bundle] = Dictionary(uniqueKeysWithValues:
        [AppLanguage.german, .english, .spanish].map { language in
            guard let url = Bundle.module.url(forResource: language.rawValue, withExtension: "lproj"),
                  let bundle = Bundle(url: url) else {
                preconditionFailure("Missing bundled localization: \(language.rawValue)")
            }
            return (language, bundle)
        }
    )

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        translated(key, language: language, arguments: arguments)
    }

    static func translated(_ key: String, language: AppLanguage, arguments: [CVarArg] = []) -> String {
        let bundle = bundles[language.resolved]!
        let format = bundle.localizedString(forKey: key, value: key, table: "Localizable")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: language.locale, arguments: arguments)
    }
}
