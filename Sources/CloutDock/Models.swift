import Foundation

enum SocialPlatform: String, Codable, CaseIterable, Identifiable {
    case instagram, tiktok, linkedin, youtube, x, threads, twitch, github, telegram

    var id: String { rawValue }
    var name: String {
        switch self {
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .linkedin: return "LinkedIn"
        case .youtube: return "YouTube"
        case .x: return "X"
        case .threads: return "Threads"
        case .twitch: return "Twitch"
        case .github: return "GitHub"
        case .telegram: return "Telegram"
        }
    }
    var initials: String {
        switch self {
        case .instagram: return "ig"
        case .tiktok: return "♪"
        case .linkedin: return "in"
        case .youtube: return "▶"
        case .x: return "𝕏"
        case .threads: return "@"
        case .twitch: return "tw"
        case .github: return "gh"
        case .telegram: return "↗"
        }
    }
    var exampleURL: String {
        switch self {
        case .instagram: return "https://www.instagram.com/deinname/"
        case .tiktok: return "https://www.tiktok.com/@deinname"
        case .linkedin: return "https://www.linkedin.com/in/deinname/"
        case .youtube: return "https://www.youtube.com/@deinkanal"
        case .x: return "https://x.com/deinname"
        case .threads: return "https://www.threads.com/@deinname"
        case .twitch: return "https://www.twitch.tv/deinname"
        case .github: return "https://github.com/deinname"
        case .telegram: return "https://t.me/deinkanal"
        }
    }
    var metric: AudienceMetric {
        self == .youtube || self == .telegram ? .subscribers : .followers
    }

    /// Same conservative public-profile allowlist as the engine. The engine
    /// revalidates every request independently before doing network I/O.
    func canonicalURL(_ input: String) throws -> String {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count <= 2048, raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !raw.contains("\\"), var url = URLComponents(string: raw),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else {
            throw AppFailure.message("Bitte eine vollständige HTTPS-Profiladresse ohne Zugangsdaten eingeben.")
        }
        guard !url.percentEncodedPath.lowercased().contains("%2f"),
              !url.percentEncodedPath.lowercased().contains("%5c"),
              !url.percentEncodedPath.lowercased().contains("%2e"),
              !url.path.contains("\\") else {
            throw AppFailure.message("Diese Profiladresse enthält ungültige Zeichen.")
        }
        var parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains("."), !parts.contains("..") else {
            throw AppFailure.message("Diese Profiladresse enthält einen ungültigen Pfad.")
        }
        func matches(_ text: String, _ pattern: String) -> Bool {
            text.range(of: pattern, options: .regularExpression) != nil
        }
        var canonicalHost = host
        var valid = false
        switch self {
        case .instagram:
            canonicalHost = "www.instagram.com"
            valid = ["instagram.com", "www.instagram.com"].contains(host)
                && parts.count == 1
                && matches(parts.first ?? "", "^[A-Za-z0-9._]{1,30}$")
                && !["p", "reel", "reels", "tv", "explore", "accounts", "direct", "stories", "about", "developer", "legal"].contains(parts.first?.lowercased() ?? "")
            parts = parts.map { $0.lowercased() }
        case .tiktok:
            canonicalHost = "www.tiktok.com"
            valid = ["tiktok.com", "www.tiktok.com"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^@[A-Za-z0-9._]{1,32}$")
            parts = parts.map { $0.lowercased() }
        case .linkedin:
            canonicalHost = "www.linkedin.com"
            valid = ["linkedin.com", "www.linkedin.com"].contains(host)
                && parts.count == 2 && ["in", "company", "school", "showcase"].contains(parts.first ?? "")
                && matches(parts.last ?? "", "^[A-Za-z0-9._-]+$")
            parts = parts.map { $0.lowercased() }
        case .youtube:
            canonicalHost = "www.youtube.com"
            let handle = parts.count == 1 && matches(parts.first ?? "", "^@[^/?#@%\\s\\p{Cc}]+$")
            let channel = parts.count == 2 && ["channel", "c", "user"].contains(parts.first ?? "")
                && matches(parts.last ?? "", "^[A-Za-z0-9._-]+$")
            valid = ["youtube.com", "www.youtube.com"].contains(host) && (handle || channel)
            if handle { parts = parts.map { $0.lowercased() } }
            if channel && parts.first != "channel" { parts = parts.map { $0.lowercased() } }
        case .x:
            canonicalHost = "x.com"
            valid = ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^[A-Za-z0-9_]{1,15}$")
                && !["home", "explore", "search", "settings", "notifications", "messages", "i", "login", "logout", "signup", "intent", "compose"].contains(parts.first?.lowercased() ?? "")
            parts = parts.map { $0.lowercased() }
        case .threads:
            canonicalHost = "www.threads.com"
            valid = ["threads.com", "www.threads.com", "threads.net", "www.threads.net"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^@[A-Za-z0-9._]{1,30}$")
            parts = parts.map { $0.lowercased() }
        case .twitch:
            canonicalHost = "www.twitch.tv"
            valid = ["twitch.tv", "www.twitch.tv"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^[A-Za-z0-9_]{1,25}$")
                && !["directory", "downloads", "jobs", "p", "videos", "settings", "subscriptions", "inventory", "wallet", "search", "login", "signup"].contains(parts.first?.lowercased() ?? "")
            parts = parts.map { $0.lowercased() }
        case .github:
            canonicalHost = "github.com"
            valid = ["github.com", "www.github.com"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^(?!-)[A-Za-z0-9-]{1,39}(?<!-)$")
                && !["about", "account", "apps", "codespaces", "collections", "contact", "customer-stories", "dashboard", "enterprise", "events", "explore", "features", "issues", "join", "login", "logout", "marketplace", "new", "notifications", "orgs", "organizations", "pricing", "pulls", "search", "security", "settings", "site", "sponsors", "topics", "trending"].contains(parts.first?.lowercased() ?? "")
            parts = parts.map { $0.lowercased() }
        case .telegram:
            canonicalHost = "t.me"
            if parts.count == 2 && parts.first == "s" { parts.removeFirst() }
            valid = ["t.me", "telegram.me", "www.telegram.me"].contains(host)
                && parts.count == 1 && matches(parts.first ?? "", "^[A-Za-z][A-Za-z0-9_]{3,31}$")
                && !["addlist", "addstickers", "addemoji", "boost", "c", "confirmphone", "invoice", "iv", "joinchat", "login", "proxy", "setlanguage", "share", "socks"].contains(parts.first?.lowercased() ?? "")
            parts = parts.map { $0.lowercased() }
        }
        guard valid else {
            throw AppFailure.message("Bitte eine Profil- oder Kanaladresse für \(name) eingeben. Beiträge und Videos werden hier nicht unterstützt.")
        }
        url.host = canonicalHost
        url.scheme = "https"
        url.path = "/" + parts.joined(separator: "/")
        url.query = nil
        url.fragment = nil
        guard let value = url.string else { throw AppFailure.message("Die Profiladresse ist ungültig.") }
        return value
    }
}

enum AudienceMetric: String, Codable {
    case followers, subscribers
    var label: String { self == .subscribers ? "Abonnenten" : "Follower" }
}

enum InsightStatus: String, Codable {
    case available, partial, unavailable, unsupported
    case loginRequired = "login_required"
    case blocked
    case extractionError = "extraction_error"

    var label: String {
        switch self {
        case .available: return "Aktuell"
        case .partial: return "Teilweise verfügbar"
        case .unavailable: return "Nicht abrufbar"
        case .unsupported: return "Nicht unterstützt"
        case .loginRequired: return "Anmeldung erforderlich"
        case .blocked: return "Zugriff eingeschränkt"
        case .extractionError: return "Abruf fehlgeschlagen"
        }
    }
}

struct AudienceSample: Codable, Equatable {
    var date: Date
    var count: Int
    var metric: AudienceMetric
    var approximate: Bool?
    var source: String?
}

struct SocialAccount: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString.lowercased()
    var platform: SocialPlatform
    var url: String
    var label: String = ""
    var enabled: Bool = true
    var useSession: Bool = false
    var samples: [AudienceSample] = []
    var lastAttemptAt: Date?
    var lastStatus: InsightStatus?
    var lastReason: String?
    var lastAttemptProducedCount: Bool = false

    var latest: AudienceSample? { samples.last }
    var reasonDescription: String? {
        guard let reason = lastReason else { return nil }
        switch reason {
        case "not_exposed": return "Die Plattform stellt für dieses Profil keine öffentliche Zahl bereit."
        case "unsupported": return "Diese Profilart wird derzeit nicht unterstützt."
        case "identity_mismatch": return "Die Antwort konnte diesem Profil nicht sicher zugeordnet werden."
        case "login_required": return "Bitte in der Plattform anmelden und die Anmeldung in CloutDock bestätigen."
        case "blocked", "rate_limited": return "Die Plattform schränkt den Zugriff vorübergehend ein. Bitte später erneut versuchen."
        case "network_or_parser_error": return "Die Seite konnte nicht geladen oder gelesen werden. Bitte die Internetverbindung prüfen."
        case "timeout": return "Die Plattform hat innerhalb des Zeitlimits nicht geantwortet."
        case "cancelled": return "Der Abruf wurde abgebrochen."
        case "browser_unavailable": return "Der mitgelieferte Browser konnte nicht gestartet werden."
        case "session_or_configuration_invalid": return "Die lokale Sitzung oder Browserkonfiguration ist ungültig. Bitte erneut anmelden."
        case "invalid_count", "invalid_result": return "Die Plattform hat keine verwendbare Follower- oder Abonnentenzahl geliefert."
        case "extraction_error": return "Die Zahl konnte nicht aus der Plattformantwort gelesen werden."
        default: return reason
        }
    }
    var displayName: String {
        let custom = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        guard let path = URL(string: url)?.lastPathComponent, !path.isEmpty else { return platform.name }
        return path.hasPrefix("@") ? path : "@" + path
    }
    func isStale(interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let sample = latest else { return false }
        return !lastAttemptProducedCount || now.timeIntervalSince(sample.date) > interval
    }
    mutating func record(_ result: FetchedAudience, attemptedAt: Date = Date()) {
        lastAttemptAt = attemptedAt
        lastStatus = result.status
        lastReason = result.reason
        lastAttemptProducedCount = result.count != nil
        guard let count = result.count else { return }
        // The bridge validates these boundaries independently; retain the guard
        // here so only the account's audience metric enters its measurement series.
        guard count >= 0, count <= 9_007_199_254_740_991, result.metric == platform.metric else {
            lastStatus = .extractionError; lastReason = "invalid_count"; lastAttemptProducedCount = false
            return
        }
        samples.append(AudienceSample(date: result.date, count: count, metric: result.metric,
                                      approximate: result.approximate, source: result.source))
        let cutoff = attemptedAt.addingTimeInterval(-365 * 86_400)
        samples.removeAll { $0.date < cutoff }
        if samples.count > 40_000 { samples.removeFirst(samples.count - 40_000) }
    }
    var preciseChange: Int? {
        guard samples.count >= 2 else { return nil }
        let current = samples[samples.count - 1]
        let previous = samples[samples.count - 2]
        guard current.metric == previous.metric,
              current.approximate == false, previous.approximate == false,
              current.date > previous.date else { return nil }
        return current.count - previous.count
    }
}

struct SavedState: Codable {
    var version: Int = 1
    var accounts: [SocialAccount] = []
    var refreshInterval: TimeInterval = 21_600
    var showDockBadge: Bool = true
    var lastRefreshFinishedAt: Date?
}

struct AccountDraft: Identifiable {
    var id = UUID()
    var editingID: String?
    var platform: SocialPlatform = .instagram
    var url: String = ""
    var label: String = ""

    init(account: SocialAccount? = nil) {
        editingID = account?.id
        platform = account?.platform ?? .instagram
        url = account?.url ?? ""
        label = account?.label ?? ""
    }
}

struct LoginFlow: Identifiable {
    var id: String { accountID }
    var accountID: String
    var accountName: String
    var ready: Bool = false
    var confirmed: Bool = false
}

enum AppFailure: LocalizedError {
    case message(String)
    case cancelled
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "Vorgang abgebrochen."
        }
    }
}

enum DisplayFormat {
    static func count(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "de_AT")))
    }
    static func dockCount(_ value: Int) -> String {
        if value >= 1_000_000 {
            return (Double(value) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "de_AT"))) + "M"
        }
        if value >= 10_000 {
            return (Double(value) / 1_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "de_AT"))) + "k"
        }
        return String(value)
    }
    static func timestamp(_ value: Date) -> String {
        value.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "de_AT")))
    }
    static func relative(_ value: Date) -> String {
        if abs(value.timeIntervalSinceNow) < 10 { return "gerade eben" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "de_AT")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: value, relativeTo: Date())
    }
    static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }
}
