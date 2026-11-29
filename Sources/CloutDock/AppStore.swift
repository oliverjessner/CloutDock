import AppKit
import Combine
import Foundation

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var accounts: [SocialAccount] = []
    @Published private(set) var refreshInterval: TimeInterval = 21_600
    @Published private(set) var showDockBadge = true
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingAccountID: String?
    @Published private(set) var isRemovingSession = false
    @Published private(set) var lastRefreshFinishedAt: Date?
    @Published private(set) var nextRefreshAt: Date?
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

    static let intervals: [(label: String, seconds: TimeInterval)] = [
        ("Alle 15 Minuten", 900), ("Jede Stunde", 3600),
        ("Alle 6 Stunden", 21_600), ("Einmal täglich", 86_400)
    ]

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

    func start() {
        updateBadge()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.objectWillChange.send() // Relative ages/stale labels advance.
                self?.updateBadge()
                self?.refreshIfDue()
            }
        }
        if !enabledAccounts.isEmpty && !persistenceBlocked { requestRefresh() }
    }

    func refreshIfDue() {
        guard !isBusy, !enabledAccounts.isEmpty, !persistenceBlocked else { return }
        if nextRefreshAt == nil || nextRefreshAt! <= Date() { requestRefresh() }
    }

    func setInterval(_ value: TimeInterval) {
        guard Self.intervals.contains(where: { $0.seconds == value }), !persistenceBlocked else { return }
        let oldValue = refreshInterval, oldNext = nextRefreshAt
        refreshInterval = value
        nextRefreshAt = Date().addingTimeInterval(value)
        if !persist() { refreshInterval = oldValue; nextRefreshAt = oldNext }
        updateBadge()
    }

    func setDockBadge(_ value: Bool) {
        guard !persistenceBlocked else { return }
        let oldValue = showDockBadge
        showDockBadge = value
        if !persist() { showDockBadge = oldValue }
        updateBadge()
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard !isBusy, !persistenceBlocked, let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        let oldValue = accounts[index].enabled
        accounts[index].enabled = enabled
        guard persist() else { accounts[index].enabled = oldValue; updateBadge(); return }
        updateBadge()
        if enabled { requestRefresh() }
    }

    func save(_ draft: AccountDraft) async throws {
        guard !isBusy else { throw AppFailure.message("Bitte zuerst den laufenden Vorgang abschließen.") }
        guard !persistenceBlocked else { throw AppFailure.message("Einstellungen können gerade nicht gespeichert werden.") }
        let canonical = try draft.platform.canonicalURL(draft.url)
        guard !accounts.contains(where: { $0.id != draft.editingID && $0.platform == draft.platform && $0.url == canonical }) else {
            throw AppFailure.message("Dieser Account ist bereits hinzugefügt.")
        }
        let label = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 80 else { throw AppFailure.message("Die Bezeichnung darf höchstens 80 Zeichen enthalten.") }
        let previousAccounts = accounts
        if let id = draft.editingID, let index = accounts.firstIndex(where: { $0.id == id }) {
            // An identity change starts a new account, without reusing cookies
            // or another person's recorded counts. Rename-only edits retain data.
            if accounts[index].url != canonical || accounts[index].platform != draft.platform {
                let old = accounts[index]
                isRemovingSession = true
                do { try await engine.logout(old, sessionDirectory: sessionDirectory) }
                catch { isRemovingSession = false; throw error }
                isRemovingSession = false
                guard let current = accounts.firstIndex(where: { $0.id == id }) else {
                    throw AppFailure.message("Der Account ist nicht mehr vorhanden.")
                }
                var replacement = SocialAccount(platform: draft.platform, url: canonical, label: label)
                replacement.enabled = old.enabled
                accounts[current] = replacement
            } else {
                accounts[index].label = label
            }
        } else {
            guard accounts.count < 20 else { throw AppFailure.message("Du kannst bis zu 20 Accounts hinzufügen.") }
            accounts.append(SocialAccount(platform: draft.platform, url: canonical, label: label))
        }
        guard persist() else {
            accounts = previousAccounts
            throw AppFailure.message(storageIssue ?? "Der Account konnte nicht gespeichert werden.")
        }
        updateBadge()
        requestRefresh()
    }

    func remove(_ account: SocialAccount) {
        guard !isBusy, !persistenceBlocked else { return }
        isRemovingSession = true
        Task {
            defer { isRemovingSession = false }
            do {
                // Also remove a session that may have been written just before
                // an interrupted login confirmed completion to this process.
                try await engine.logout(account, sessionDirectory: sessionDirectory)
                let previousAccounts = accounts
                accounts.removeAll { $0.id == account.id }
                if !persist() { accounts = previousAccounts }
                updateBadge()
            } catch {
                message = "Der Account wurde beibehalten, weil seine lokale Anmeldung nicht entfernt werden konnte. \(error.localizedDescription)"
            }
        }
    }

    func forgetSession(_ account: SocialAccount) {
        guard !isBusy, !persistenceBlocked else { return }
        isRemovingSession = true
        Task {
            defer { isRemovingSession = false }
            do {
                try await engine.logout(account, sessionDirectory: sessionDirectory)
                if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                    accounts[index].useSession = false
                    persist()
                }
            } catch { message = error.localizedDescription }
        }
    }

    func requestRefresh() {
        guard !isBusy, !persistenceBlocked, !shuttingDown else { return }
        let selected = enabledAccounts
        guard !selected.isEmpty else { return }
        isRefreshing = true
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshing = false
                self.refreshingAccountID = nil
                self.refreshTask = nil
                self.lastRefreshFinishedAt = Date()
                self.nextRefreshAt = Date().addingTimeInterval(self.refreshInterval)
                self.persist()
                self.updateBadge()
            }
            for account in selected {
                guard !Task.isCancelled, !self.shuttingDown else { break }
                self.refreshingAccountID = account.id
                do {
                    let result = try await self.engine.fetch(account, sessionDirectory: self.sessionDirectory)
                    guard !Task.isCancelled, let index = self.accounts.firstIndex(where: { $0.id == account.id }) else { continue }
                    self.accounts[index].record(result)
                } catch {
                    guard !Task.isCancelled, let index = self.accounts.firstIndex(where: { $0.id == account.id }) else { continue }
                    self.accounts[index].lastAttemptAt = Date()
                    self.accounts[index].lastStatus = .extractionError
                    self.accounts[index].lastReason = error.localizedDescription
                    self.accounts[index].lastAttemptProducedCount = false
                }
                self.persist()
                self.updateBadge()
            }
        }
    }

    func beginLogin(_ account: SocialAccount) {
        guard !isBusy, !persistenceBlocked, !shuttingDown else { return }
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
                    self.message = error.localizedDescription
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
        if refreshingAccountID == account.id { return "Wird aktualisiert …" }
        if !account.enabled { return "Pausiert" }
        if account.lastStatus == .extractionError {
            if account.lastReason == "network_or_parser_error" { return "Netzwerk- oder Lesefehler" }
            if account.lastReason == "timeout" { return "Zeitüberschreitung" }
            if account.lastReason == "browser_unavailable" { return "Browser nicht verfügbar" }
        }
        if let status = account.lastStatus, [.loginRequired, .blocked, .extractionError, .unsupported, .unavailable].contains(status) {
            return status.label
        }
        if let latest = account.latest {
            if account.isStale(interval: refreshInterval) { return "Letzter bekannter Stand" }
            return "Aktualisiert \(DisplayFormat.relative(latest.date))"
        }
        return "Noch keine Messung"
    }

    private func load() {
        do {
            let saved = try persistence.load()
            accounts = saved.accounts
            refreshInterval = saved.refreshInterval
            showDockBadge = saved.showDockBadge
            lastRefreshFinishedAt = saved.lastRefreshFinishedAt
            nextRefreshAt = saved.lastRefreshFinishedAt?.addingTimeInterval(refreshInterval)
        } catch {
            persistenceBlocked = true
            storageIssue = "Die gespeicherten Daten konnten nicht geöffnet werden. state.json bleibt unverändert. Bitte den Datenordner prüfen und die App neu starten."
        }
    }

    @discardableResult
    private func persist() -> Bool {
        guard !persistenceBlocked else { return false }
        do {
            let saved = SavedState(accounts: accounts, refreshInterval: refreshInterval,
                                   showDockBadge: showDockBadge, lastRefreshFinishedAt: lastRefreshFinishedAt)
            try persistence.save(saved)
            storageIssue = nil
            return true
        } catch {
            storageIssue = "Änderungen konnten nicht dauerhaft gespeichert werden. Bitte freien Speicherplatz und Zugriffsrechte im Datenordner prüfen."
            return false
        }
    }

    private func updateBadge() {
        guard let app = NSApp else { return }
        guard showDockBadge, !enabledAccounts.isEmpty else {
            app.dockTile.badgeLabel = nil
            return
        }
        guard let total else {
            app.dockTile.badgeLabel = "?"
            app.dockTile.display()
            return
        }
        let prefix = totalHasUncertainPrecision ? "≈" : ""
        let suffix = staleCount > 0 || measuredCount < enabledAccounts.count ? "·" : ""
        app.dockTile.badgeLabel = prefix + DisplayFormat.dockCount(total) + suffix
        app.dockTile.display()
    }
}
