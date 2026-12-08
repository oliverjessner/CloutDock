import Foundation

enum ProfileKind: String, CaseIterable, Identifiable {
    case profile, person, company, school, showcase, handle, channel, custom, user

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .profile: return L10n.text("Profil")
        case .person: return L10n.text("Person")
        case .company: return L10n.text("Unternehmen")
        case .school: return L10n.text("Hochschule")
        case .showcase: return L10n.text("Fokusseite")
        case .handle: return L10n.text("Benutzername")
        case .channel: return L10n.text("Kanal-ID")
        case .custom: return L10n.text("Benutzerdefinierter Kanal")
        case .user: return L10n.text("Alter Benutzername")
        }
    }
}

enum SocialPlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case instagram, tiktok, linkedin, youtube, x, threads, twitch, github, telegram
    case manual = "static"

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
        case .manual: return L10n.text("Statisch")
        }
    }
    var metric: AudienceMetric {
        self == .youtube || self == .telegram ? .subscribers : .followers
    }

    var profileKinds: [ProfileKind] {
        switch self {
        case .linkedin: return [.person, .company, .school, .showcase]
        case .youtube: return [.handle, .channel, .custom, .user]
        case .manual: return []
        default: return [.profile]
        }
    }
    var defaultProfileKind: ProfileKind { profileKinds.first ?? .profile }

    func exampleProfileName(for kind: ProfileKind) -> String {
        switch (self, kind) {
        case (.manual, _): return L10n.text("Name")
        case (.linkedin, .person): return L10n.text("vorname-nachname")
        case (.linkedin, .company): return L10n.text("dein-unternehmen")
        case (.linkedin, .school): return L10n.text("deine-hochschule")
        case (.linkedin, .showcase): return L10n.text("deine-fokusseite")
        case (.youtube, .channel): return "UCxxxxxxxxxxxxxxxxxxxxxx"
        case (.youtube, _), (.telegram, _): return L10n.text("deinkanal")
        default: return L10n.text("deinname")
        }
    }

    /// Build one profile identity from a name. Saved accounts and the worker
    /// retain the existing canonical HTTPS URL contract.
    func profileURL(for input: String, kind: ProfileKind) throws -> String {
        guard self != .manual else {
            throw AppFailure.message(L10n.text("Statische Einträge haben keine Profiladresse."))
        }
        guard profileKinds.contains(kind) else {
            throw AppFailure.message(L10n.text("Bitte einen passenden Profiltyp für %@ wählen.", name))
        }
        var profileName = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if profileName.hasPrefix("@") { profileName.removeFirst() }
        let forbidden = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters).union(CharacterSet(charactersIn: "/\\?#%:@"))
        guard !profileName.isEmpty, profileName.count <= 2048,
              profileName.rangeOfCharacter(from: forbidden) == nil else {
            throw AppFailure.message(L10n.text("Bitte nur den Benutzer- oder Kanalnamen für %@ eingeben, ohne URL oder Pfad.", name))
        }
        let host: String
        let path: String
        switch self {
        case .instagram: host = "www.instagram.com"; path = "/\(profileName)"
        case .tiktok: host = "www.tiktok.com"; path = "/@\(profileName)"
        case .linkedin:
            host = "www.linkedin.com"
            let route: String
            switch kind {
            case .person: route = "in"
            case .company: route = "company"
            case .school: route = "school"
            case .showcase: route = "showcase"
            default: throw AppFailure.message(L10n.text("Der LinkedIn-Profiltyp ist ungültig."))
            }
            path = "/\(route)/\(profileName)"
        case .youtube:
            host = "www.youtube.com"
            switch kind {
            case .handle: path = "/@\(profileName)"
            case .channel: path = "/channel/\(profileName)"
            case .custom: path = "/c/\(profileName)"
            case .user: path = "/user/\(profileName)"
            default: throw AppFailure.message(L10n.text("Der YouTube-Kanaltyp ist ungültig."))
            }
        case .x: host = "x.com"; path = "/\(profileName)"
        case .threads: host = "www.threads.com"; path = "/@\(profileName)"
        case .twitch: host = "www.twitch.tv"; path = "/\(profileName)"
        case .github: host = "github.com"; path = "/\(profileName)"
        case .telegram: host = "t.me"; path = "/\(profileName)"
        case .manual: throw AppFailure.message(L10n.text("Statische Einträge haben keine Profiladresse."))
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        guard let url = components.string else {
            throw AppFailure.message(L10n.text("Der Benutzer- oder Kanalname ist ungültig."))
        }
        do { return try canonicalURL(url) }
        catch { throw AppFailure.message(L10n.text("Bitte einen gültigen Benutzer- oder Kanalnamen für %@ eingeben.", name)) }
    }

    /// Recover the editor fields without changing the identity of an existing
    /// LinkedIn company, legacy YouTube channel or case-sensitive channel ID.
    func profileIdentity(from input: String) throws -> (name: String, kind: ProfileKind) {
        let canonical = try canonicalURL(input)
        guard let components = URLComponents(string: canonical) else {
            throw AppFailure.message(L10n.text("Die gespeicherte Profiladresse ist ungültig."))
        }
        let parts = components.path.split(separator: "/").map(String.init)
        guard let last = parts.last else {
            throw AppFailure.message(L10n.text("Die gespeicherte Profiladresse ist ungültig."))
        }
        switch self {
        case .linkedin:
            let kinds: [String: ProfileKind] = ["in": .person, "company": .company, "school": .school, "showcase": .showcase]
            guard let kind = kinds[parts[0]] else { throw AppFailure.message(L10n.text("Der LinkedIn-Profiltyp ist ungültig.")) }
            return (last, kind)
        case .youtube:
            if last.hasPrefix("@") { return (String(last.dropFirst()), .handle) }
            let kinds: [String: ProfileKind] = ["channel": .channel, "c": .custom, "user": .user]
            guard let kind = kinds[parts[0]] else { throw AppFailure.message(L10n.text("Der YouTube-Kanaltyp ist ungültig.")) }
            return (last, kind)
        case .tiktok, .threads: return (String(last.dropFirst()), .profile)
        default: return (last, .profile)
        }
    }

    /// Same conservative public-profile allowlist as the engine. The engine
    /// revalidates every request independently before doing network I/O.
    func canonicalURL(_ input: String) throws -> String {
        guard self != .manual else {
            throw AppFailure.message(L10n.text("Statische Einträge haben keine Profiladresse."))
        }
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count <= 2048, raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !raw.contains("\\"), var url = URLComponents(string: raw),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil else {
            throw AppFailure.message(L10n.text("Bitte eine vollständige HTTPS-Profiladresse ohne Zugangsdaten eingeben."))
        }
        guard !url.percentEncodedPath.lowercased().contains("%2f"),
              !url.percentEncodedPath.lowercased().contains("%5c"),
              !url.percentEncodedPath.lowercased().contains("%2e"),
              !url.path.contains("\\") else {
            throw AppFailure.message(L10n.text("Diese Profiladresse enthält ungültige Zeichen."))
        }
        var parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains("."), !parts.contains("..") else {
            throw AppFailure.message(L10n.text("Diese Profiladresse enthält einen ungültigen Pfad."))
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
        case .manual:
            throw AppFailure.message(L10n.text("Statische Einträge haben keine Profiladresse."))
        }
        guard valid else {
            throw AppFailure.message(L10n.text("Bitte eine Profil- oder Kanaladresse für %@ eingeben. Beiträge und Videos werden hier nicht unterstützt.", name))
        }
        url.host = canonicalHost
        url.scheme = "https"
        url.path = "/" + parts.joined(separator: "/")
        url.query = nil
        url.fragment = nil
        guard let value = url.string else { throw AppFailure.message(L10n.text("Die Profiladresse ist ungültig.")) }
        return value
    }
}

enum AudienceMetric: String, Codable, Sendable {
    case followers, subscribers, stars
    var label: String {
        switch self {
        case .followers: return L10n.text("Follower")
        case .subscribers: return L10n.text("Abonnenten")
        case .stars: return L10n.text("Stars")
        }
    }
}

enum InsightStatus: String, Codable, Sendable {
    case available, partial, unavailable, unsupported
    case loginRequired = "login_required"
    case blocked
    case extractionError = "extraction_error"

    var label: String {
        switch self {
        case .available: return L10n.text("Aktuell")
        case .partial: return L10n.text("Teilweise verfügbar")
        case .unavailable: return L10n.text("Nicht abrufbar")
        case .unsupported: return L10n.text("Nicht unterstützt")
        case .loginRequired: return L10n.text("Anmeldung erforderlich")
        case .blocked: return L10n.text("Zugriff eingeschränkt")
        case .extractionError: return L10n.text("Abruf fehlgeschlagen")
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
    var isStatic: Bool { platform == .manual }
    var reasonDescription: String? {
        guard let reason = lastReason else { return nil }
        switch reason {
        case "not_exposed": return L10n.text("Die Plattform stellt für dieses Profil keine öffentliche Zahl bereit.")
        case "unsupported": return L10n.text("Diese Profilart wird derzeit nicht unterstützt.")
        case "identity_mismatch": return L10n.text("Die Antwort konnte diesem Profil nicht sicher zugeordnet werden.")
        case "login_required": return L10n.text("Bitte in der Plattform anmelden und die Anmeldung in CloutDock bestätigen.")
        case "blocked", "rate_limited": return L10n.text("Die Plattform schränkt den Zugriff vorübergehend ein. Bitte später erneut versuchen.")
        case "network_or_parser_error": return L10n.text("Die Seite konnte nicht geladen oder gelesen werden. Bitte die Internetverbindung prüfen.")
        case "browser_capture_failed": return L10n.text("Der Browser konnte die Plattformseite nicht vollständig lesen. Der letzte Messwert bleibt erhalten.")
        case "timeout": return L10n.text("Die Plattform hat innerhalb des Zeitlimits nicht geantwortet.")
        case "cancelled": return L10n.text("Der Abruf wurde abgebrochen.")
        case "browser_unavailable": return L10n.text("Der mitgelieferte Browser konnte nicht gestartet werden.")
        case "session_or_configuration_invalid": return L10n.text("Die lokale Sitzung oder Browserkonfiguration ist ungültig. Bitte erneut anmelden.")
        case "invalid_count", "invalid_result": return L10n.text("Die Plattform hat keine verwendbare Follower- oder Abonnentenzahl geliefert.")
        case "extraction_error": return L10n.text("Die Zahl konnte nicht aus der Plattformantwort gelesen werden.")
        case "engine_error": return L10n.text("Die Verbindung zur lokalen Engine ist fehlgeschlagen. Der letzte Messwert bleibt erhalten.")
        // Older versions persisted free-form error text. Keep that historical
        // data on disk, but present a translated, bounded description.
        default: return L10n.text("Die Zahl konnte nicht aus der Plattformantwort gelesen werden.")
        }
    }
    var displayName: String {
        let custom = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        guard let path = URL(string: url)?.lastPathComponent, !path.isEmpty else { return platform.name }
        return path.hasPrefix("@") ? path : "@" + path
    }
    func isStale(interval: TimeInterval, now: Date = DisplayClock.now) -> Bool {
        guard !isStatic else { return false }
        guard let sample = latest else { return false }
        return !lastAttemptProducedCount || now.timeIntervalSince(sample.date) > interval
    }
    mutating func record(_ result: FetchedAudience, attemptedAt: Date = Date()) {
        // Static entries are authored by the user. An automatic fetch can never
        // replace their fixed value or change their local success state.
        guard !isStatic || result.source == "manual" else { return }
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
        guard !isStatic, samples.count >= 2 else { return nil }
        let current = samples[samples.count - 1]
        let previous = samples[samples.count - 2]
        guard current.metric == previous.metric,
              current.approximate == false, previous.approximate == false,
              current.date > previous.date else { return nil }
        return current.count - previous.count
    }
}

struct SavedState {
    var version: Int = 1
    var accounts: [SocialAccount] = []
    var refreshInterval: TimeInterval = 21_600
    // Legacy schema-1 value. Menu-bar visibility is always enabled.
    var showDockBadge: Bool = true
    var lastRefreshFinishedAt: Date?
    // An unset selection follows the supported system language.
    var language: AppLanguage? = nil
    var repositories: [GitHubRepository] = []
    var repositoryTotals: [RepositoryRefreshTotal] = []
    var repositorySort: RepositorySort = .stars
    var latestPosts: [CachedLatestPost] = []
}

struct AccountDraft: Identifiable {
    var id = UUID()
    var editingID: String?
    var platform: SocialPlatform = .instagram
    var profileName: String = ""
    var profileKind: ProfileKind = .profile
    var label: String = ""
    var staticCount: String = ""

    init(account: SocialAccount? = nil) {
        editingID = account?.id
        platform = account?.platform ?? .instagram
        profileKind = platform.defaultProfileKind
        if let account, !account.isStatic, let identity = try? platform.profileIdentity(from: account.url) {
            profileName = identity.name
            profileKind = identity.kind
        }
        label = account?.label ?? ""
        if let account, account.isStatic, let count = account.latest?.count {
            staticCount = String(count)
        }
    }

    func validatedStaticCount() throws -> Int {
        let value = staticCount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(value), count <= 9_007_199_254_740_991 else {
            throw AppFailure.message(L10n.text("Bitte eine ganze Zahl zwischen 0 und 9.007.199.254.740.991 ohne Trennzeichen eingeben."))
        }
        return count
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
        case .cancelled: return L10n.text("Vorgang abgebrochen.")
        }
    }

    static func description(for error: Error) -> String {
        if let failure = error as? AppFailure { return failure.errorDescription! }
        return L10n.text("Der Vorgang konnte nicht abgeschlossen werden. Bitte später erneut versuchen.")
    }
}

/// A stable menu-bar presentation independent of window visibility and the
/// legacy Dock-badge preference. Unknown values never become reported zeros.
struct MenuBarSummary {
    let enabledCount: Int
    let measuredCount: Int
    let staleCount: Int
    let total: Int?
    let uncertainPrecision: Bool

    init(accounts: [SocialAccount], refreshInterval: TimeInterval, now: Date = DisplayClock.now) {
        let enabled = accounts.filter(\.enabled)
        let samples = enabled.compactMap(\.latest)
        enabledCount = enabled.count
        measuredCount = samples.count
        staleCount = enabled.filter { $0.isStale(interval: refreshInterval, now: now) }.count
        total = samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.count }
        uncertainPrecision = samples.contains { $0.approximate != false }
    }

    private var incomplete: Bool { measuredCount < enabledCount }
    var title: String {
        guard enabledCount > 0 else { return "0" }
        guard let total else { return "—" }
        let suffix = incomplete || staleCount > 0 ? "·" : ""
        return DisplayFormat.count(total) + suffix
    }
    var accessibilityLabel: String {
        guard enabledCount > 0 else { return L10n.text("CloutDock: 0, keine aktiven Accounts") }
        guard let total else { return L10n.text("CloutDock: noch keine Messwerte verfügbar") }
        let value = uncertainPrecision ? L10n.text("ungefähr %@", DisplayFormat.count(total)) : DisplayFormat.count(total)
        var label = L10n.text("CloutDock: %@ Follower und Abonnenten", value)
        if incomplete { label += L10n.text(", unvollständig") }
        if staleCount > 0 { label += L10n.text(", veraltete Messwerte") }
        return label
    }
    var toolTip: String {
        guard enabledCount > 0 else { return L10n.text("CloutDock · Keine aktiven Accounts\nKlicken für die Übersicht") }
        guard total != nil else { return L10n.text("CloutDock · Noch keine Messwerte verfügbar\nKlicken für die Übersicht") }
        var details = ["CloutDock"]
        if incomplete { details.append(L10n.text("Messwerte fehlen")) }
        if uncertainPrecision { details.append(L10n.text("Genauigkeit teilweise unbekannt oder gerundet")) }
        if staleCount > 0 { details.append(L10n.text("%lld veraltet", Int64(staleCount))) }
        return details.joined(separator: " · ") + L10n.text("\nKlicken für die Übersicht")
    }
}

/// Scoped rendering time for deterministic native captures; ordinary app work
/// continues to use the system clock. This never changes the macOS clock.
enum DisplayClock {
    @TaskLocal static var referenceDate: Date? = nil
    @TaskLocal static var timeZone: TimeZone? = nil
    static var now: Date { referenceDate ?? Date() }
}

enum DisplayFormat {
    static func count(_ value: Int) -> String {
        // German audience counts use dots, including when the app language
        // follows an Austrian or Swiss system preference. Dates keep their locale.
        let locale = L10n.resolvedLanguage == .german ? Locale(identifier: "de_DE") : L10n.locale
        return value.formatted(.number.grouping(.automatic).locale(locale))
    }
    static func timestamp(_ value: Date) -> String {
        var format = Date.FormatStyle.dateTime.day().month().hour().minute().locale(L10n.locale)
        if let timeZone = DisplayClock.timeZone { format.timeZone = timeZone }
        return value.formatted(format)
    }
    static func relative(_ value: Date) -> String {
        let now = DisplayClock.now
        if abs(value.timeIntervalSince(now)) < 10 { return L10n.text("gerade eben") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = L10n.locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: value, relativeTo: now)
    }
    static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }
}
