import AppKit
import Combine
import Foundation

struct RepositoryDiscoveryState: Identifiable {
    var id: String { accountID }
    var accountID: String
    var repositories: [DiscoveredRepository] = []
    var initialSelectedIDs: Set<String> = []
    var isLoading = true
    var errorCode: String?
    var errorDescription: String? {
        errorCode.flatMap(RepositoryDiscoveryFailure.init(rawValue:))?.errorDescription
    }
}

struct LatestPostState {
    var cache: CachedLatestPost?
    var isLoading: Bool
    var isQueued: Bool
    var error: LatestPostFailure?
    var post: LatestPost? { cache?.post }
    var checkedAt: Date? { cache?.checkedAt }
    var errorDescription: String? { error?.errorDescription }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var accounts: [SocialAccount] = []
    @Published private(set) var repositories: [GitHubRepository] = []
    @Published private(set) var repositoryTotals: [RepositoryRefreshTotal] = []
    @Published private(set) var repositorySort: RepositorySort = .stars
    @Published private(set) var latestPosts: [CachedLatestPost] = []
    @Published private(set) var isFetchingLatestPost = false
    @Published private var pendingPostAccountIDs: [String] = []
    @Published private var activePostAccountID: String?
    @Published private var latestPostErrors: [String: LatestPostFailure] = [:]
    @Published private(set) var accountDetailID: String?
    @Published private(set) var repositoryDiscovery: RepositoryDiscoveryState?
    @Published private(set) var isDiscoveringRepositories = false
    @Published private(set) var refreshInterval: TimeInterval = 21_600
    @Published private(set) var language: AppLanguage = .system
    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingAccountID: String?
    @Published private(set) var refreshingRepositoryID: String?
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
    private var discoveryTask: Task<Void, Never>?
    private var latestPostTask: Task<Void, Never>?
    private var latestPostCancellationRequested = false
    private var refreshRepositoryAccountIDs = Set<String>()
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
    var isBusy: Bool { isRefreshing || loginFlow != nil || isRemovingSession || isDiscoveringRepositories || isFetchingLatestPost }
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

    func repositories(for accountID: String, activeOnly: Bool = true) -> [GitHubRepository] {
        repositorySort.sorted(repositories.filter { $0.accountID == accountID && (!activeOnly || $0.enabled) })
    }

    func repositoryCount(for accountID: String) -> Int { repositories(for: accountID).count }

    var canManageRepositories: Bool { !persistenceBlocked && !shuttingDown }

    func repositorySummary(for accountID: String) -> RepositorySummary {
        RepositorySummary(repositories: repositories.filter { $0.accountID == accountID },
            totals: repositoryTotals.filter { $0.accountID == accountID }, interval: refreshInterval,
            isRefreshing: isRefreshing && refreshRepositoryAccountIDs.contains(accountID))
    }

    func latestPostState(for accountID: String) -> LatestPostState {
        LatestPostState(cache: latestPosts.first(where: { $0.accountID == accountID }),
            isLoading: activePostAccountID == accountID, isQueued: pendingPostAccountIDs.contains(accountID),
            error: latestPostErrors[accountID])
    }

    // Both platform-specific details share this route. Local metrics/cache are
    // visible immediately; only supported post platforms schedule lazy I/O.
    func openAccountDetail(_ account: SocialAccount) {
        guard let current = accounts.first(where: { $0.id == account.id }), current.platform.supportsAccountDetail else { return }
        cancelLatestPostRequests(except: current.id)
        accountDetailID = current.id
        detailDidBecomeVisible()
    }

    // Both row navigation and an actual popover reopening enter through this
    // lifecycle hook. Merely focusing settings or opening GitHub stays local.
    func detailDidBecomeVisible(now: Date = Date()) {
        guard !showingSettings,
              let id = accountDetailID, let account = accounts.first(where: { $0.id == id }),
              account.platform.supportsLatestPost,
              latestPosts.first(where: { $0.accountID == id })?.isFresh(now: now) != true else { return }
        queueLatestPost(account)
    }

    // AppKit and the visible SwiftUI refresh buttons use the same route-aware
    // intent, keeping post extraction separate from follower refresh cycles.
    func refreshVisibleContent() {
        guard !showingSettings, loginFlow == nil,
              repositoryDiscovery == nil || repositoryDiscovery?.accountID != accountDetailID,
              !isRemovingSession, !persistenceBlocked, !shuttingDown else { return }
        if let id = accountDetailID, let account = accounts.first(where: { $0.id == id }) {
            if account.platform.supportsLatestPost { refreshLatestPost(account); return }
            if account.platform == .github {
                if account.enabled { requestRefresh(account: account) }
                return
            }
        }
        requestRefresh()
    }

    func closeAccountDetail() {
        cancelRepositoryDiscovery()
        cancelLatestPostRequests()
        accountDetailID = nil
    }

    func refreshLatestPost(_ account: SocialAccount) {
        guard let current = accounts.first(where: { $0.id == account.id }), current.platform.supportsLatestPost else { return }
        queueLatestPost(current)
    }

    private func queueLatestPost(_ account: SocialAccount) {
        guard !persistenceBlocked, !shuttingDown,
              activePostAccountID != account.id || latestPostCancellationRequested,
              !pendingPostAccountIDs.contains(account.id) else { return }
        latestPostErrors[account.id] = nil
        pendingPostAccountIDs.append(account.id)
        drainLatestPostQueue()
    }

    private func cancelLatestPostRequests(except accountID: String? = nil) {
        pendingPostAccountIDs.removeAll { $0 != accountID }
        if activePostAccountID != nil, activePostAccountID != accountID {
            latestPostCancellationRequested = true
            latestPostTask?.cancel()
        }
    }

    private func drainLatestPostQueue() {
        guard !isBusy, latestPostTask == nil, !persistenceBlocked, !shuttingDown else { return }
        while let id = pendingPostAccountIDs.first {
            pendingPostAccountIDs.removeFirst()
            guard let account = accounts.first(where: { $0.id == id }), account.platform.supportsLatestPost else { continue }
            activePostAccountID = id
            latestPostCancellationRequested = false
            isFetchingLatestPost = true
            latestPostTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.isFetchingLatestPost = false
                    self.activePostAccountID = nil
                    self.latestPostTask = nil
                    self.drainLatestPostQueue()
                }
                do {
                    let cache = try await self.engine.fetchLatestPost(account, sessionDirectory: self.sessionDirectory)
                    guard !Task.isCancelled, !self.shuttingDown,
                          self.accounts.contains(where: { $0.id == account.id && $0.platform == account.platform && $0.url == account.url }) else { return }
                    let previous = self.latestPosts
                    self.latestPosts.removeAll { $0.accountID == account.id }
                    self.latestPosts.append(cache)
                    if !self.persist() {
                        self.latestPosts = previous
                        self.latestPostErrors[account.id] = .failed
                    } else { self.latestPostErrors[account.id] = nil }
                } catch {
                    guard !Task.isCancelled, !self.shuttingDown,
                          self.accounts.contains(where: { $0.id == account.id && $0.url == account.url }) else { return }
                    self.latestPostErrors[account.id] = (error as? LatestPostFailure) ?? .failed
                }
            }
            return
        }
    }

    func setRepositorySort(_ sort: RepositorySort) {
        guard !persistenceBlocked, repositorySort != sort else { return }
        let previous = repositorySort
        repositorySort = sort
        if !persist() { repositorySort = previous }
    }

    func beginRepositoryDiscovery(_ account: SocialAccount) {
        guard !isBusy, !persistenceBlocked, !shuttingDown,
              let current = accounts.first(where: { $0.id == account.id }), current.platform == .github else { return }
        accountDetailID = current.id
        repositoryDiscovery = RepositoryDiscoveryState(accountID: current.id)
        isDiscoveringRepositories = true
        discoveryTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isDiscoveringRepositories = false; self.discoveryTask = nil; self.drainLatestPostQueue() }
            do {
                var candidates = try await self.engine.discoverRepositories(current, sessionDirectory: self.sessionDirectory)
                guard !Task.isCancelled, !self.shuttingDown, self.repositoryDiscovery?.accountID == current.id,
                      self.accounts.contains(where: { $0.id == current.id }) else { return }
                let existing = self.repositories.filter { $0.accountID == current.id }
                // A repository absent from today's public listing remains an
                // explicit option, so saving never silently stops old tracking.
                for repository in existing where !candidates.contains(where: {
                    ($0.githubID != nil && $0.githubID == repository.githubID) || $0.url == repository.url
                }) {
                    candidates.append(DiscoveredRepository(githubID: repository.githubID, owner: repository.owner,
                        name: repository.name, url: repository.url))
                }
                let selected = Set(candidates.filter { candidate in
                    existing.contains { repository in
                        repository.enabled && ((candidate.githubID != nil && candidate.githubID == repository.githubID)
                            || candidate.url == repository.url)
                    }
                }.map(\.id))
                self.repositoryDiscovery = RepositoryDiscoveryState(accountID: current.id,
                    repositories: candidates, initialSelectedIDs: selected, isLoading: false)
            } catch {
                guard !Task.isCancelled, !self.shuttingDown, self.repositoryDiscovery?.accountID == current.id else { return }
                self.repositoryDiscovery?.isLoading = false
                self.repositoryDiscovery?.errorCode = (error as? RepositoryDiscoveryFailure)?.rawValue
                    ?? RepositoryDiscoveryFailure.failed.rawValue
            }
        }
    }

    func cancelRepositoryDiscovery() {
        if let discoveryTask { discoveryTask.cancel(); engine.cancel() }
        repositoryDiscovery = nil
    }

    func saveRepositorySelection(accountID: String, selectedIDs: Set<String>) throws {
        guard !isBusy, !persistenceBlocked, !shuttingDown,
              let account = accounts.first(where: { $0.id == accountID }),
              let discovery = repositoryDiscovery, discovery.accountID == accountID,
              !discovery.isLoading, discovery.errorCode == nil else {
            throw AppFailure.message(L10n.text("Die Repository-Auswahl konnte nicht gespeichert werden."))
        }
        let previous = repositories, previousTotals = repositoryTotals
        let oldActive = Set(previous.filter { $0.accountID == accountID && $0.enabled }.map(\.id))
        repositories = try RepositoryTracking.applyingSelection(discovered: discovery.repositories,
            selectedIDs: selectedIDs, account: account, to: repositories)
        let active = repositories.filter { $0.accountID == accountID && $0.enabled }
        if oldActive != Set(active.map(\.id)) { repositoryTotals.removeAll { $0.accountID == accountID } }
        guard persist() else {
            repositories = previous; repositoryTotals = previousTotals
            throw AppFailure.message(storageIssue ?? L10n.text("Die Repository-Auswahl konnte nicht gespeichert werden."))
        }
        repositoryDiscovery = nil
        let firstFetch = active.filter { repository in
            !previous.contains(where: { $0.id == repository.id && $0.enabled && $0.url == repository.url })
        }
        if !firstFetch.isEmpty { beginRefresh(.repositories(Set(firstFetch.map(\.id)))) }
    }

    func deactivateRepository(_ repository: GitHubRepository) {
        guard !isBusy, !persistenceBlocked, let index = repositories.firstIndex(where: { $0.id == repository.id }) else { return }
        let previous = repositories, previousTotals = repositoryTotals
        repositories[index].enabled = false
        repositoryTotals.removeAll { $0.accountID == repository.accountID }
        if !persist() { repositories = previous; repositoryTotals = previousTotals }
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
        defer { drainLatestPostQueue() }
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
        let previousRepositories = repositories, previousRepositoryTotals = repositoryTotals
        let previousLatestPosts = latestPosts
        var replacedAccountID: String?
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
                repositories.removeAll { $0.accountID == old.id }
                repositoryTotals.removeAll { $0.accountID == old.id }
                latestPosts.removeAll { $0.accountID == old.id }
                replacedAccountID = old.id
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
            repositories = previousRepositories; repositoryTotals = previousRepositoryTotals
            latestPosts = previousLatestPosts
            throw AppFailure.message(storageIssue ?? L10n.text("Der Account konnte nicht gespeichert werden."))
        }
        if accountDetailID == replacedAccountID, replacedAccountID != nil { closeAccountDetail() }
        if let replacedAccountID { latestPostErrors[replacedAccountID] = nil }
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
            defer { isRemovingSession = false; drainLatestPostQueue() }
            do {
                // Also remove a session that may have been written just before
                // an interrupted login confirmed completion to this process.
                if !account.isStatic { try await engine.logout(account, sessionDirectory: sessionDirectory) }
                let previousAccounts = accounts
                let previousRepositories = repositories, previousRepositoryTotals = repositoryTotals
                let previousLatestPosts = latestPosts
                accounts.removeAll { $0.id == account.id }
                repositories.removeAll { $0.accountID == account.id }
                repositoryTotals.removeAll { $0.accountID == account.id }
                latestPosts.removeAll { $0.accountID == account.id }
                if !persist() {
                    accounts = previousAccounts; repositories = previousRepositories; repositoryTotals = previousRepositoryTotals
                    latestPosts = previousLatestPosts
                } else {
                    latestPostErrors[account.id] = nil
                    if accountDetailID == account.id { closeAccountDetail() }
                }
            } catch {
                message = L10n.text("Der Account wurde beibehalten, weil seine lokale Anmeldung nicht entfernt werden konnte. %@", AppFailure.description(for: error))
            }
        }
    }

    func forgetSession(_ account: SocialAccount) {
        guard !account.isStatic, !isBusy, !persistenceBlocked else { return }
        isRemovingSession = true
        Task {
            defer { isRemovingSession = false; drainLatestPostQueue() }
            do {
                try await engine.logout(account, sessionDirectory: sessionDirectory)
                if let index = accounts.firstIndex(where: { $0.id == account.id }) {
                    accounts[index].useSession = false
                    persist()
                }
            } catch { message = AppFailure.description(for: error) }
        }
    }

    private enum RefreshScope {
        case global
        case account(String)
        case repositories(Set<String>)
    }

    func requestRefresh() { beginRefresh(.global) }
    func requestRefresh(account: SocialAccount) { beginRefresh(.account(account.id)) }
    func requestRefresh(repository: GitHubRepository) { beginRefresh(.repositories([repository.id])) }

    private func beginRefresh(_ scope: RefreshScope) {
        guard !isBusy, !persistenceBlocked, !shuttingDown else { return }
        let selected: [SocialAccount], selectedRepositories: [GitHubRepository], isGlobal: Bool
        switch scope {
        case .global:
            selected = fetchableAccounts
            let parents = Set(selected.filter { $0.platform == .github }.map(\.id))
            selectedRepositories = repositories.filter { $0.enabled && parents.contains($0.accountID) }
            isGlobal = true
        case .account(let id):
            selected = accounts.filter { $0.id == id && !$0.isStatic }
            selectedRepositories = selected.first?.platform == .github
                ? repositories.filter { $0.accountID == id && $0.enabled } : []
            isGlobal = false
        case .repositories(let ids):
            selected = []
            let parents = Set(accounts.filter { $0.platform == .github }.map(\.id))
            selectedRepositories = repositories.filter { ids.contains($0.id) && $0.enabled && parents.contains($0.accountID) }
            isGlobal = false
        }
        guard !selected.isEmpty || !selectedRepositories.isEmpty else { return }
        isRefreshing = true
        refreshRepositoryAccountIDs = Set(selectedRepositories.map(\.accountID))
        refreshTask = Task { [weak self] in
            guard let self else { return }
            var failedToSave = false
            var completedAccounts = 0
            var repositoryResults: [String: FetchedAudience] = [:]
            var completeValues = self.enabledAccounts.allSatisfy { !$0.isStatic || $0.latest != nil }
            var reportedTotal = self.enabledAccounts.filter(\.isStatic).reduce(0) { $0 + ($1.latest?.count ?? 0) }
            let cohortKey = TotalTrend.cohortKey(accounts: self.accounts)
            defer {
                self.isRefreshing = false
                self.refreshingAccountID = nil
                self.refreshingRepositoryID = nil
                self.refreshRepositoryAccountIDs.removeAll()
                self.refreshTask = nil
                if !failedToSave, !Task.isCancelled, !self.shuttingDown,
                   completedAccounts == selected.count, repositoryResults.count == selectedRepositories.count {
                    let finished = Date()
                    let oldFinished = self.lastRefreshFinishedAt, oldNext = self.nextRefreshAt
                    let oldTotals = self.repositoryTotals
                    var addedRepositoryTotal = false
                    for accountID in Set(selectedRepositories.map(\.accountID)).sorted() {
                        let active = self.repositories.filter { $0.accountID == accountID && $0.enabled }
                        let measured = selectedRepositories.filter { $0.accountID == accountID }
                        // A single-row update is not a measurement of siblings.
                        // Only an entire unchanged cohort forms a new baseline.
                        guard Set(active.map(\.id)) == Set(measured.map(\.id)) else { continue }
                        let results = measured.compactMap { repositoryResults[$0.id] }
                        let complete = results.allSatisfy { $0.count != nil }
                        let count: Int? = complete ? results.reduce(0) { $0 + ($1.count ?? 0) } : nil
                        let approximate: Bool?
                        if !complete { approximate = nil }
                        else if results.allSatisfy({ $0.approximate == false }) { approximate = false }
                        else if results.contains(where: { $0.approximate == true }) { approximate = true }
                        else { approximate = nil }
                        let snapshot = RepositoryRefreshTotal(accountID: accountID, completedAt: finished,
                            cohortKey: RepositoryTracking.cohortKey(repositories: active), count: count, approximate: approximate)
                        let history = self.repositoryTotals.filter { $0.accountID == accountID }
                        self.repositoryTotals.removeAll { $0.accountID == accountID }
                        self.repositoryTotals.append(contentsOf: (history + [snapshot]).suffix(2))
                        addedRepositoryTotal = true
                    }
                    var followerSnapshot: RefreshTotal?
                    if isGlobal {
                        followerSnapshot = RefreshTotal(completedAt: finished, cohortKey: cohortKey,
                            count: completeValues ? reportedTotal : nil)
                        self.lastRefreshFinishedAt = finished
                        self.nextRefreshAt = finished.addingTimeInterval(self.refreshInterval)
                    }
                    if isGlobal || addedRepositoryTotal {
                        if self.persist(refreshTotal: followerSnapshot) {
                            if let followerSnapshot { self.refreshTotals = Array((self.refreshTotals + [followerSnapshot]).suffix(2)) }
                        } else {
                            self.repositoryTotals = oldTotals
                            self.lastRefreshFinishedAt = oldFinished
                            self.nextRefreshAt = oldNext
                        }
                    }
                }
                self.drainLatestPostQueue()
            }
            // Account audience and child stars share this one serial task and
            // EngineBridge slot. A platform failure never prevents later work.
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
                guard self.persist(attempt: attempt) else {
                    if let previous { self.accounts[index] = previous }
                    failedToSave = true
                    break
                }
                completedAccounts += 1
                if let count = result.count { reportedTotal += count }
                else { completeValues = false }
            }
            self.refreshingAccountID = nil
            if !failedToSave {
                for repository in selectedRepositories {
                    guard !Task.isCancelled, !self.shuttingDown else { break }
                    self.refreshingRepositoryID = repository.id
                    let previous = self.repositories.first(where: { $0.id == repository.id })
                    let result: FetchedAudience
                    do {
                        result = try await self.engine.fetch(repository, sessionDirectory: self.sessionDirectory)
                        guard !Task.isCancelled, !self.shuttingDown else { break }
                    } catch {
                        guard !Task.isCancelled, !self.shuttingDown else { break }
                        result = FetchedAudience(count: nil, metric: .stars, approximate: nil,
                            status: .extractionError, reason: "engine_error", date: Date(), source: nil)
                    }
                    guard let index = self.repositories.firstIndex(where: { $0.id == repository.id }) else { continue }
                    self.repositories[index].record(result, attemptedAt: Date())
                    guard self.persist() else {
                        if let previous { self.repositories[index] = previous }
                        failedToSave = true
                        break
                    }
                    repositoryResults[repository.id] = result
                }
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
            self.drainLatestPostQueue()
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
        discoveryTask?.cancel()
        latestPostTask?.cancel()
        pendingPostAccountIDs.removeAll()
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
            repositories = saved.repositories
            repositoryTotals = saved.repositoryTotals
            repositorySort = saved.repositorySort
            latestPosts = saved.latestPosts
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
                                   language: language, repositories: repositories, repositoryTotals: repositoryTotals,
                                   repositorySort: repositorySort, latestPosts: latestPosts)
            try persistence.save(saved, attempt: attempt, refreshTotal: refreshTotal)
            storageIssue = nil
            return true
        } catch {
            storageIssue = L10n.text("Änderungen konnten nicht dauerhaft gespeichert werden. Bitte freien Speicherplatz und Zugriffsrechte im Datenordner prüfen.")
            return false
        }
    }
}
