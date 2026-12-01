import AppKit
import Combine
import Foundation

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var accounts: [SocialAccount] = []
    @Published private(set) var refreshInterval: TimeInterval = 21_600
    @Published private(set) var language: AppLanguage = .system
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingAccountID: String?
    @Published private(set) var isRemovingSession = false
    @Published private(set) var lastRefreshFinishedAt: Date?
    @Published private(set) var nextRefreshAt: Date?
    @Published private(set) var refreshTotals: [RefreshTotal] = []
    @Published private(set) var loginFlow: LoginFlow?
    @Published private(set) var storageIssue: String?
    @Published var showingSettings = false
    @Published var message: String?

    let supportDirectory: URL
    let sessionDirectory: URL
    private let persistence: StatePersistence
    private let engine = EngineBridge()
    private var refreshTask: Task<Void, Never>?
    private var loginTask: Task<Void, Never>?
    private var timer: Timer?
    private var persistenceBlocked = false
    private var shuttingDown = false
    // Retained only for reading/writing schema-1 files created by the Dock prototype.
    private var legacyShowDockBadge = true

    static var intervals: [(label: String, seconds: TimeInterval)] { [
        (L10n.text("Alle 30 Minuten"), 1_800), (L10n.text("Jede Stunde"), 3600),
        (L10n.text("Alle 6 Stunden"), 21_600), (L10n.text("Einmal täglich"), 86_400)
    ] }

    init(supportDirectory override: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let configured = ProcessInfo.processInfo.environment["CLOUTDOCK_DATA_DIR"]
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
        supportDirectory = override ?? configured ?? base.appendingPathComponent("CloutDock", isDirectory: true)
        sessionDirectory = supportDirectory.appendingPathComponent("sessions", isDirectory: true)
        persistence = StatePersistence(directory: supportDirectory)
        load()
    }

    var enabledAccounts: [SocialAccount] { accounts.filter(\.enabled) }
    var fetchableAccounts: [SocialAccount] { enabledAccounts.filter { !$0.isStatic } }
    var isBusy: Bool { isRefreshing || loginFlow != nil || isRemovingSession }
    var hasRecordedCounts: Bool { enabledAccounts.contains { $0.latest != nil } }
    var total: Int? {
        let values = enabledAccounts.compactMap { $0.latest?.count }
        guard !values.isEmpty else { return nil }
        // Counts were bounded to JS safe integers and there are at most 20 accounts.
        return values.reduce(0, +)
    }
    var totalHasUncertainPrecision: Bool {
        enabledAccounts.contains { account in
            guard let sample = account.latest else { return false }
            return sample.approximate != false
        }
    }
    var measuredCount: Int { enabledAccounts.filter { $0.latest != nil }.count }
    var staleCount: Int { enabledAccounts.filter { $0.isStale(interval: refreshInterval) }.count }
    var totalText: String {
        guard let total else { return "—" }
        return (totalHasUncertainPrecision ? "≈ " : "") + DisplayFormat.count(total)
    }
    var totalTrend: TotalTrend? {
        guard !persistenceBlocked, storageIssue == nil else { return nil }
        return TotalTrend.evaluate(totals: refreshTotals, accounts: accounts,
                                   interval: refreshInterval, isRefreshing: isRefreshing)
    }

    private var menuBarSummary: MenuBarSummary {
        MenuBarSummary(accounts: accounts, refreshInterval: refreshInterval)
    }
    var menuBarTitle: String {
        guard !persistenceBlocked else { return "—" }
        return menuBarSummary.title + (totalTrend.map { " " + $0.symbol } ?? "")
    }
    var menuBarAccessibilityLabel: String {
        persistenceBlocked ? L10n.text("CloutDock: gespeicherte Daten nicht lesbar") :
            menuBarSummary.accessibilityLabel + (totalTrend.map { ", " + $0.localizedDescription } ?? "")
    }
    var menuBarToolTip: String {
        persistenceBlocked ? L10n.text("CloutDock · Gespeicherte Daten nicht lesbar\nKlicken für die Übersicht") :
            menuBarSummary.toolTip + (totalTrend.map { "\n" + $0.localizedDescription + "\n" + $0.help } ?? "")
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.objectWillChange.send() // Relative ages/stale labels advance.
                self?.refreshIfDue()
            }
        }
        if !fetchableAccounts.isEmpty && !persistenceBlocked { requestRefresh() }
    }

    func refreshIfDue() {
        guard !isBusy, !fetchableAccounts.isEmpty, !persistenceBlocked else { return }
        if nextRefreshAt == nil || nextRefreshAt! <= Date() { requestRefresh() }
    }

    func setInterval(_ value: TimeInterval) {
        guard Self.intervals.contains(where: { $0.seconds == value }), !persistenceBlocked else { return }
        let oldValue = refreshInterval, oldNext = nextRefreshAt
        refreshInterval = value
        nextRefreshAt = Date().addingTimeInterval(value)
        if !persist() { refreshInterval = oldValue; nextRefreshAt = oldNext }
    }

    func setLanguage(_ value: AppLanguage) {
        guard value != language, !persistenceBlocked else { return }
        let old = language
        L10n.language = value
        language = value
        if !persist() {
            L10n.language = old
            language = old
            storageIssue = L10n.text("Änderungen konnten nicht dauerhaft gespeichert werden. Bitte freien Speicherplatz und Zugriffsrechte im Datenordner prüfen.")
        }
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard !isBusy, !persistenceBlocked, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let oldValue = accounts[index].enabled
        accounts[index].enabled = enabled
        guard persist() else { accounts[index].enabled = oldValue; return }
        if enabled && !accounts[index].isStatic { requestRefresh() }
    }

    func save(_ draft: AccountDraft) async throws {
        guard !isBusy else { throw AppFailure.message(L10n.text("Bitte zuerst den laufenden Vorgang abschließen.")) }
        guard !persistenceBlocked else { throw AppFailure.message(L10n.text("Einstellungen können gerade nicht gespeichert werden.")) }
        let isStatic = draft.platform == .manual
        let canonical = isStatic ? "" : try draft.platform.profileURL(for: draft.profileName, kind: draft.profileKind)
        let fixedCount = isStatic ? try draft.validatedStaticCount() : nil
        guard isStatic || !accounts.contains(where: { $0.id != draft.editingID && $0.platform == draft.platform && $0.url == canonical }) else {
            throw AppFailure.message(L10n.text("Dieser Account ist bereits hinzugefügt."))
        }
        let label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isStatic || !label.isEmpty else { throw AppFailure.message(L10n.text("Bitte einen Namen eingeben.")) }
        guard label.count <= 80 else { throw AppFailure.message(L10n.text("Die Bezeichnung darf höchstens 80 Zeichen enthalten.")) }
        let previousAccounts = accounts
        if let id = draft.editingID, let index = accounts.firstIndex(where: { $0.id == id }) {
            // An identity change starts a new account, without reusing cookies
            // or another person's recorded counts. Rename-only edits retain data.
            if accounts[index].url != canonical || accounts[index].platform != draft.platform {
                let old = accounts[index]
                isRemovingSession = true
                do { if !old.isStatic { try await engine.logout(old, sessionDirectory: sessionDirectory) } }
                catch { isRemovingSession = false; throw error }
                isRemovingSession = false
                guard let current = accounts.firstIndex(where: { $0.id == id }) else {
                    throw AppFailure.message(L10n.text("Der Account ist nicht mehr vorhanden."))
                }
                var replacement = SocialAccount(platform: draft.platform, url: canonical, label: label)
                replacement.enabled = old.enabled
                if let fixedCount { setStaticValue(fixedCount, on: &replacement) }
                accounts[current] = replacement
            } else {
                accounts[index].label = label
                if let fixedCount { setStaticValue(fixedCount, on: &accounts[index]) }
            }
        } else {
            guard accounts.count < 20 else { throw AppFailure.message(L10n.text("Du kannst bis zu 20 Accounts hinzufügen.")) }
            var account = SocialAccount(platform: draft.platform, url: canonical, label: label)
            if let fixedCount { setStaticValue(fixedCount, on: &account) }
            accounts.append(account)
        }
        guard persist() else {
            accounts = previousAccounts
            throw AppFailure.message(storageIssue ?? L10n.text("Der Account konnte nicht gespeichert werden."))
        }
        if !isStatic { requestRefresh() }
    }

    private func setStaticValue(_ count: Int, on account: inout SocialAccount) {
        guard account.latest?.count != count else { return }
        account.record(FetchedAudience(count: count, metric: .followers, approximate: false,
            status: .available, reason: nil, date: Date(), source: "manual"))
    }

    func remove(_ account: SocialAccount) {
        guard !isBusy, !persistenceBlocked else { return }
        isRemovingSession = true
        Task {
            defer { isRemovingSession = false }
            do {
                // Also remove a session that may have been written just before
                // an interrupted login confirmed completion to this process.
                if !account.isStatic { try await engine.logout(account, sessionDirectory: sessionDirectory) }
                let previousAccounts = accounts
                accounts.removeAll { $0.id == account.id }
                if !persist() { accounts = previousAccounts }
            } catch {
                message = L10n.text("Der Account wurde beibehalten, weil seine lokale Anmeldung nicht entfernt werden konnte. %@", AppFailure.description(for: error))
            }
        }
    }

    func forgetSession(_ account: SocialAccount) {
        guard !account.isStatic, !isBusy, !persistenceBlocked else { return }
        isRemovingSession = true
        Task {
            defer { isRemovingSession = false }
            do {
                try await engine.logout(account, sessionDirectory: sessionDirectory)
                if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                    accounts[index].useSession = false
                    persist()
                }
            } catch { message = AppFailure.description(for: error) }
        }
    }

    func requestRefresh() {
        guard !isBusy, !persistenceBlocked, !shuttingDown else { return }
        let selected = fetchableAccounts
        guard !selected.isEmpty else { return }
        isRefreshing = true
        refreshTask = Task { [weak self] in
            guard let self else { return }
            var failedToSave = false
            var completedAccounts = 0
            var completeValues = self.enabledAccounts.allSatisfy { !$0.isStatic || $0.latest != nil }
            var reportedTotal = self.enabledAccounts.filter(\.isStatic).reduce(0) { $0 + ($1.latest?.count ?? 0) }
            let cohortKey = TotalTrend.cohortKey(accounts: self.accounts)
            defer {
                self.isRefreshing = false
                self.refreshingAccountID = nil
                self.refreshTask = nil
                if !failedToSave, !Task.isCancelled, !self.shuttingDown, completedAccounts == selected.count {
                    let oldFinished = self.lastRefreshFinishedAt, oldNext = self.nextRefreshAt
                    let finished = Date()
                    let snapshot = RefreshTotal(completedAt: finished, cohortKey: cohortKey,
                                                count: completeValues ? reportedTotal : nil)
                    self.lastRefreshFinishedAt = finished
                    self.nextRefreshAt = finished.addingTimeInterval(self.refreshInterval)
                    if self.persist(refreshTotal: snapshot) {
                        self.refreshTotals = Array((self.refreshTotals + [snapshot]).suffix(2))
                    } else {
                        self.lastRefreshFinishedAt = oldFinished
                        self.nextRefreshAt = oldNext
                    }
                }
            }
            for account in selected {
                guard !Task.isCancelled, !self.shuttingDown else { break }
                self.refreshingAccountID = account.id
                let requestedInterval = self.refreshInterval
                let previous = self.accounts.first(where: { $0.id == account.id })
                let result: FetchedAudience
                do {
                    result = try await self.engine.fetch(account, sessionDirectory: self.sessionDirectory)
                    guard !Task.isCancelled, !self.shuttingDown else { break }
                } catch {
                    guard !Task.isCancelled, !self.shuttingDown else { break }
                    result = FetchedAudience(count: nil, metric: account.platform.metric, approximate: nil,
                        status: .extractionError, reason: "engine_error", date: Date(), source: nil)
                }
                guard let index = self.accounts.firstIndex(where: { $0.id == account.id }) else { continue }
                let completedAt = Date()
                self.accounts[index].record(result, attemptedAt: completedAt)
                let attempt = FetchAttempt(accountID: account.id, attemptedAt: completedAt,
                    interval: requestedInterval, count: result.count, metric: result.metric,
                    approximate: result.approximate, status: result.status, reason: result.reason,
                    source: result.source, measuredAt: result.count == nil ? nil : result.date)
                // The observation and account state commit together before the
                // next account starts. Never claim an unsaved measurement.
                guard self.persist(attempt: attempt) else {
                    if let previous { self.accounts[index] = previous }
                    failedToSave = true
                    break
                }
                completedAccounts += 1
                if let count = result.count { reportedTotal += count }
                else { completeValues = false }
            }
        }
    }

    func beginLogin(_ account: SocialAccount) {
        guard !account.isStatic, !isBusy, !persistenceBlocked, !shuttingDown else { return }
        loginFlow = LoginFlow(accountID: account.id, accountName: account.displayName)
        loginTask = Task { [weak self] in
            guard let self else { return }
            var completed = false
            do {
                try await self.engine.login(account, sessionDirectory: self.sessionDirectory) { [weak self] in
                    guard self?.loginFlow?.accountID == account.id else { return }
                    self?.loginFlow?.ready = true
                }
                if !Task.isCancelled, let index = self.accounts.firstIndex(where: { $0.id == account.id }) {
                    self.accounts[index].useSession = true
                    self.persist()
                    completed = true
                }
            } catch {
                if !Task.isCancelled && self.loginFlow != nil && !self.shuttingDown {
                    self.message = AppFailure.description(for: error)
                }
            }
            self.loginFlow = nil
            self.loginTask = nil
            if completed { self.requestRefresh() }
        }
    }

    func confirmLogin() {
        guard loginFlow?.ready == true, loginFlow?.confirmed == false else { return }
        loginFlow?.confirmed = true
        engine.confirmLogin()
    }

    func cancelLogin() {
        loginTask?.cancel()
        engine.cancel()
        // The task owns clearing the sheet after the bridge has unwound.
    }

    func shutdown() {
        shuttingDown = true
        timer?.invalidate()
        refreshTask?.cancel()
        loginTask?.cancel()
        engine.cancel()
        persist()
    }

    func openDataFolder() { NSWorkspace.shared.open(supportDirectory) }

    func accountDetail(_ account: SocialAccount) -> String {
        if refreshingAccountID == account.id { return L10n.text("Wird aktualisiert …") }
        if !account.enabled { return L10n.text("Pausiert") }
        if account.isStatic { return L10n.text("Fester Wert") }
        if account.lastStatus == .unavailable && account.lastReason == "not_exposed" { return L10n.text("Keine öffentliche Zahl") }
        if account.lastStatus == .extractionError {
            if account.lastReason == "network_or_parser_error" { return L10n.text("Netzwerk- oder Lesefehler") }
            if account.lastReason == "browser_capture_failed" { return L10n.text("Seite nicht vollständig lesbar") }
            if account.lastReason == "timeout" { return L10n.text("Zeitüberschreitung") }
            if account.lastReason == "browser_unavailable" { return L10n.text("Browser nicht verfügbar") }
        }
        if let status = account.lastStatus, [.loginRequired, .blocked, .extractionError, .unsupported, .unavailable].contains(status) {
            return status.label
        }
        if let latest = account.latest {
            if account.isStale(interval: refreshInterval) { return L10n.text("Letzter bekannter Stand") }
            return L10n.text("Aktualisiert %@", DisplayFormat.relative(latest.date))
        }
        return L10n.text("Noch keine Messung")
    }

    private func load() {
        do {
            let saved = try persistence.load()
            L10n.language = saved.language ?? .system
            language = saved.language ?? .system
            accounts = saved.accounts
            refreshInterval = saved.refreshInterval
            legacyShowDockBadge = saved.showDockBadge
            lastRefreshFinishedAt = saved.lastRefreshFinishedAt
            nextRefreshAt = saved.lastRefreshFinishedAt?.addingTimeInterval(refreshInterval)
            refreshTotals = try persistence.loadRefreshTotals()
        } catch {
            persistenceBlocked = true
            storageIssue = L10n.text("Die gespeicherten Daten konnten nicht geöffnet werden. Vorhandene Dateien bleiben unverändert. Bitte den Datenordner prüfen und die App neu starten.")
        }
    }

    @discardableResult
    private func persist(attempt: FetchAttempt? = nil, refreshTotal: RefreshTotal? = nil) -> Bool {
        guard !persistenceBlocked else { return false }
        do {
            let saved = SavedState(accounts: accounts, refreshInterval: refreshInterval,
                                   showDockBadge: legacyShowDockBadge, lastRefreshFinishedAt: lastRefreshFinishedAt,
                                   language: language)
            try persistence.save(saved, attempt: attempt, refreshTotal: refreshTotal)
            storageIssue = nil
            return true
        } catch {
            storageIssue = L10n.text("Änderungen konnten nicht dauerhaft gespeichert werden. Bitte freien Speicherplatz und Zugriffsrechte im Datenordner prüfen.")
            return false
        }
    }
}
