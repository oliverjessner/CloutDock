import CSQLite
import Darwin
import Foundation

/// Native, normalized storage. Every snapshot and its optional fetch attempt
/// commit together; unchanged measurement rows are retained rather than rewritten.
struct StatePersistence {
    static let intervals: [TimeInterval] = [1_800, 3_600, 21_600, 86_400]
    private static let applicationID = 0x434C4454 // CLDT
    private static let databaseVersion = 4
    let directory: URL
    var databaseURL: URL { directory.appendingPathComponent("cloutdock.sqlite") }

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    func load() throws -> SavedState {
        try ensureDatabase()
        let database = try openValidatedDatabase()
        return try database.transaction(immediate: false) {
            let saved = try readState(database)
            try Self.validate(saved)
            return saved
        }
    }

    func save(_ saved: SavedState, attempt: FetchAttempt? = nil, refreshTotal: RefreshTotal? = nil) throws {
        try Self.validate(saved)
        if let attempt { try Self.validate(attempt, accounts: saved.accounts) }
        if let refreshTotal { try Self.validate(refreshTotal) }
        try ensureDatabase()
        let database = try openValidatedDatabase()
        try database.transaction {
            let previous = try readState(database)
            try Self.validate(previous)
            try writeSnapshot(saved, previous: previous, database: database)
            if let attempt { try insertAttempt(attempt, database: database) }
            if let refreshTotal { try insertRefreshTotal(refreshTotal, database: database) }
        }
    }

    func loadAttempts(accountID: String) throws -> [FetchAttempt] {
        guard UUID(uuidString: accountID) != nil else { throw Self.invalidState() }
        try ensureDatabase()
        let database = try openValidatedDatabase()
        return try database.transaction(immediate: false) {
            let saved = try readState(database)
            try Self.validate(saved)
            let attempts = try readAttempts(accountID: accountID, database: database)
            for attempt in attempts { try Self.validate(attempt, accounts: saved.accounts) }
            return attempts
        }
    }

    func loadRefreshTotals() throws -> [RefreshTotal] {
        try ensureDatabase()
        let database = try openValidatedDatabase()
        return try database.transaction(immediate: false) {
            try readRefreshTotals(database)
        }
    }

    static func validate(_ saved: SavedState) throws {
        guard saved.version == 1, saved.accounts.count <= 20,
              Set(saved.accounts.map { $0.id.lowercased() }).count == saved.accounts.count,
              intervals.contains(saved.refreshInterval), finite(saved.lastRefreshFinishedAt) else {
            throw invalidState()
        }
        var identities = Set<String>()
        for account in saved.accounts {
            guard UUID(uuidString: account.id) != nil, account.label.count <= 80,
                  account.samples.count <= 40_000, finite(account.lastAttemptAt),
                  account.samples.allSatisfy({ $0.count >= 0 && $0.count <= 9_007_199_254_740_991
                      && $0.metric == account.platform.metric && finite($0.date) }) else { throw invalidState() }
            if account.platform.rawValue == "static" {
                guard account.url.isEmpty, !account.useSession,
                      !account.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !account.samples.isEmpty,
                      account.samples.allSatisfy({ $0.approximate == false && $0.source == "manual" }) else {
                    throw invalidState()
                }
            } else {
                guard try account.platform.canonicalURL(account.url) == account.url,
                      identities.insert(account.platform.rawValue + ":" + account.url).inserted else {
                    throw invalidState()
                }
            }
        }
        guard saved.repositories.count <= RepositoryTracking.maximumRepositories,
              Set(saved.repositories.map { $0.id.lowercased() }).count == saved.repositories.count,
              Set(saved.repositoryTotals.map(\.id)).count == saved.repositoryTotals.count else { throw invalidState() }
        var repositoryURLs = Set<String>(), repositoryIDs = Set<String>()
        for repository in saved.repositories {
            guard UUID(uuidString: repository.id) != nil,
                  let account = saved.accounts.first(where: { $0.id == repository.accountID }), account.platform == .github,
                  RepositoryTracking.validGitHubID(repository.githubID), finite(repository.createdAt), finite(repository.lastAttemptAt),
                  try RepositoryTracking.canonicalURL(repository.url) == repository.url,
                  try RepositoryTracking.canonicalURL("https://github.com/\(repository.owner)/\(repository.name)") == repository.url,
                  URL(string: account.url)?.lastPathComponent == repository.owner.lowercased(),
                  repository.samples.count <= 40_000,
                  repository.samples.allSatisfy({ $0.count >= 0 && $0.count <= RepositoryTracking.maximumCount
                      && $0.metric == .stars && finite($0.date) }),
                  repositoryURLs.insert(repository.accountID + ":" + repository.url).inserted else { throw invalidState() }
            if let githubID = repository.githubID, !repositoryIDs.insert(repository.accountID + ":" + githubID).inserted { throw invalidState() }
        }
        var totalsPerAccount: [String: Int] = [:]
        for total in saved.repositoryTotals {
            guard UUID(uuidString: total.id) != nil, finite(total.completedAt), total.cohortKey.utf8.count <= 64_000,
                  saved.accounts.contains(where: { $0.id == total.accountID && $0.platform == .github }),
                  total.count.map({ $0 >= 0 && $0 <= 9_007_199_254_740_991_000 }) ?? true else { throw invalidState() }
            totalsPerAccount[total.accountID, default: 0] += 1
            guard totalsPerAccount[total.accountID, default: 0] <= 2 else { throw invalidState() }
        }
        guard saved.latestPosts.count <= saved.accounts.count,
              Set(saved.latestPosts.map(\.accountID)).count == saved.latestPosts.count else { throw invalidState() }
        for cached in saved.latestPosts {
            guard finite(cached.checkedAt), let account = saved.accounts.first(where: { $0.id == cached.accountID }),
                  account.platform.supportsLatestPost else { throw invalidState() }
            if let post = cached.post {
                guard try post.validated(for: account) == post,
                      try JSONEncoder().encode(post).count <= 262_144 else { throw invalidState() }
            }
        }
    }

    private static func validate(_ attempt: FetchAttempt, accounts: [SocialAccount]) throws {
        guard UUID(uuidString: attempt.id) != nil, finite(attempt.attemptedAt), finite(attempt.measuredAt),
              attempt.interval.map(intervals.contains) ?? true,
              attempt.count.map({ $0 >= 0 && $0 <= 9_007_199_254_740_991 }) ?? true,
              let account = accounts.first(where: { $0.id == attempt.accountID }),
              account.platform.rawValue != "static", account.platform.metric == attempt.metric,
              attempt.count == nil || attempt.measuredAt != nil else { throw invalidState() }
    }

    private static func validate(_ total: RefreshTotal) throws {
        guard UUID(uuidString: total.id) != nil, finite(total.completedAt),
              !total.cohortKey.isEmpty, total.cohortKey.utf8.count <= 16_384,
              total.count.map({ $0 >= 0 && $0 <= 180_143_985_094_819_820 }) ?? true else {
            throw invalidState()
        }
    }

    private static func finite(_ date: Date?) -> Bool { date?.timeIntervalSince1970.isFinite != false }
    private static func invalidState() -> AppFailure {
        .message(L10n.text("Die gespeicherte Version oder ihre Einstellungen sind ungültig."))
    }

    /// Only create an empty database when none exists. An existing database is
    /// authoritative, including when its schema or contents cannot be opened.
    private func ensureDatabase() throws {
        try prepareDirectory()
        guard !FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        let staging = directory.appendingPathComponent(".cloutdock-create-\(UUID().uuidString).sqlite")
        let descriptor = Darwin.open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        Darwin.close(descriptor)
        defer {
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(atPath: staging.path + "-journal")
        }
        do {
            let database = try SQLiteDatabase(url: staging)
            try database.transaction {
                try database.execute(Self.schema)
                try writeSnapshot(SavedState(), previous: SavedState(), database: database)
            }
            database.close()
        }
        // A hard link publishes a fully committed DB without ever overwriting
        // another instance's database, unlike a replacing rename.
        if Darwin.link(staging.path, databaseURL.path) != 0 && errno != EEXIST {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private func openValidatedDatabase() throws -> SQLiteDatabase {
        let database = try SQLiteDatabase(url: databaseURL)
        guard try database.scalarInt("PRAGMA application_id") == Int64(Self.applicationID),
              try database.rows("PRAGMA quick_check(1)") == [[.text("ok")]],
              try database.rows("PRAGMA foreign_key_check").isEmpty else { throw Self.invalidState() }
        let version = try database.scalarInt("PRAGMA user_version")
        guard (1...Int64(Self.databaseVersion)).contains(version) else { throw Self.invalidState() }
        if version < Int64(Self.databaseVersion) {
            // Validate the existing app state before making the additive schema
            // upgrade. No per-account attempt identifies an earlier whole batch.
            try Self.validate(readState(database, includingRepositories: version >= 3, includingLatestPosts: false))
            if version >= 2 { _ = try readRefreshTotals(database) }
            try database.transaction {
                let currentVersion = try database.scalarInt("PRAGMA user_version")
                if currentVersion == 1 {
                    try database.execute(Self.refreshTotalsSchema)
                }
                if currentVersion == 1 || currentVersion == 2 {
                    try database.execute(Self.repositorySchema)
                }
                if (1...3).contains(currentVersion) {
                    try database.execute(Self.latestPostSchema)
                    try database.execute("PRAGMA user_version = 4")
                    try Self.validate(readState(database))
                } else if currentVersion != Int64(Self.databaseVersion) { throw Self.invalidState() }
            }
        }
        _ = try readRefreshTotals(database)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: databaseURL.path)
        return database
    }

    private func readState(_ database: SQLiteDatabase, includingRepositories: Bool = true, includingLatestPosts: Bool = true) throws -> SavedState {
        let settings = try database.rows("SELECT state_version, refresh_interval, show_dock_badge, last_refresh_at, language FROM settings WHERE singleton = 1")
        guard settings.count == 1 else { throw Self.invalidState() }
        let setting = settings[0]
        let languageValue = try setting[4].optionalText()
        let language = languageValue.flatMap(AppLanguage.init(rawValue:))
        guard languageValue == nil || language != nil else { throw Self.invalidState() }
        var saved = SavedState(version: try setting[0].int(), accounts: [], refreshInterval: try setting[1].double(),
            showDockBadge: try setting[2].bool(), lastRefreshFinishedAt: try setting[3].optionalDate(), language: language)
        let rows = try database.rows("SELECT id, platform, url, label, enabled, use_session, last_attempt_at, last_status, last_reason, last_attempt_produced_count, sort_order FROM accounts ORDER BY sort_order")
        for (index, row) in rows.enumerated() {
            guard let platform = SocialPlatform(rawValue: try row[1].text()), try row[10].int() == index else { throw Self.invalidState() }
            let statusValue = try row[7].optionalText()
            let status = statusValue.flatMap(InsightStatus.init(rawValue:))
            guard statusValue == nil || status != nil else { throw Self.invalidState() }
            let id = try row[0].text()
            let account = SocialAccount(id: id, platform: platform, url: try row[2].text(), label: try row[3].text(),
                enabled: try row[4].bool(), useSession: try row[5].bool(), samples: try readSamples(id, database: database).map(\.sample),
                lastAttemptAt: try row[6].optionalDate(), lastStatus: status, lastReason: try row[8].optionalText(),
                lastAttemptProducedCount: try row[9].bool())
            saved.accounts.append(account)
        }
        if includingRepositories {
            let repositorySettings = try database.rows("SELECT sort FROM repository_settings WHERE singleton = 1")
            guard repositorySettings.count == 1,
                  let sort = RepositorySort(rawValue: try repositorySettings[0][0].text()) else { throw Self.invalidState() }
            saved.repositorySort = sort
            saved.repositories = try readRepositories(database)
            saved.repositoryTotals = try readRepositoryTotals(database)
        }
        if includingLatestPosts {
            saved.latestPosts = try database.rows("SELECT account_id, checked_at, post_json, sort_order FROM latest_post_cache ORDER BY sort_order").compactMap { row in
                // Post caches are derived data. An invalid external payload must
                // not make the authoritative follower/repository state unreadable.
                // Skip the cache without deleting or repairing source rows here.
                do {
                    let accountID = try row[0].text(), checkedAt = try row[1].date()
                    guard Self.finite(checkedAt), let account = saved.accounts.first(where: { $0.id == accountID }),
                          account.platform.supportsLatestPost else { return nil }
                    let payload = try row[2].optionalText()
                    guard payload.map({ $0.utf8.count <= 262_144 }) ?? true else { return nil }
                    let post = try payload.map { try JSONDecoder().decode(LatestPost.self, from: Data($0.utf8)).validated(for: account) }
                    return CachedLatestPost(accountID: accountID, post: post, checkedAt: checkedAt)
                } catch { return nil }
            }
        }
        return saved
    }

    private func writeSnapshot(_ saved: SavedState, previous: SavedState, database: SQLiteDatabase) throws {
        let remainingIDs = Set(saved.accounts.map(\.id))
        for old in previous.accounts where !remainingIDs.contains(old.id) {
            try database.execute("DELETE FROM accounts WHERE id = ?", [.text(old.id)])
        }
        try database.execute("""
            INSERT INTO settings(singleton, state_version, refresh_interval, show_dock_badge, last_refresh_at, language)
            VALUES(1, ?, ?, ?, ?, ?)
            ON CONFLICT(singleton) DO UPDATE SET state_version=excluded.state_version,
                refresh_interval=excluded.refresh_interval, show_dock_badge=excluded.show_dock_badge,
                last_refresh_at=excluded.last_refresh_at, language=excluded.language
            """, [.integer(Int64(saved.version)), .real(saved.refreshInterval), .boolean(saved.showDockBadge),
                   .date(saved.lastRefreshFinishedAt), .optionalText(saved.language?.rawValue)])
        for (index, account) in saved.accounts.enumerated() {
            if let old = previous.accounts.first(where: { $0.id == account.id }) {
                guard old.platform == account.platform, old.url == account.url else { throw Self.invalidState() }
            }
            try database.execute("""
                INSERT INTO accounts(id, platform, url, label, enabled, use_session, last_attempt_at,
                    last_status, last_reason, last_attempt_produced_count, sort_order)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET label=excluded.label, enabled=excluded.enabled,
                    use_session=excluded.use_session, last_attempt_at=excluded.last_attempt_at,
                    last_status=excluded.last_status, last_reason=excluded.last_reason,
                    last_attempt_produced_count=excluded.last_attempt_produced_count, sort_order=excluded.sort_order
                """, [.text(account.id), .text(account.platform.rawValue), .text(account.url), .text(account.label),
                       .boolean(account.enabled), .boolean(account.useSession), .date(account.lastAttemptAt),
                       .optionalText(account.lastStatus?.rawValue), .optionalText(account.lastReason),
                       .boolean(account.lastAttemptProducedCount), .integer(Int64(index))])
            try synchronizeSamples(account, database: database)
        }
        try writeRepositories(saved, previous: previous, database: database)
        let cachedIDs = Set(saved.latestPosts.map(\.accountID))
        for old in previous.latestPosts where !cachedIDs.contains(old.accountID) {
            try database.execute("DELETE FROM latest_post_cache WHERE account_id = ?", [.text(old.accountID)])
        }
        for (index, cached) in saved.latestPosts.enumerated() {
            let payload = try cached.post.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try database.execute("""
                INSERT INTO latest_post_cache(account_id,checked_at,post_json,sort_order) VALUES(?,?,?,?)
                ON CONFLICT(account_id) DO UPDATE SET checked_at=excluded.checked_at,
                    post_json=excluded.post_json, sort_order=excluded.sort_order
                """, [.text(cached.accountID), .date(cached.checkedAt), .optionalText(payload), .integer(Int64(index))])
        }
    }

    private func readRepositories(_ database: SQLiteDatabase) throws -> [GitHubRepository] {
        let rows = try database.rows("""
            SELECT id, account_id, github_id, owner, name, url, enabled, created_at,
                last_attempt_at, last_status, last_reason, last_attempt_produced_count, sort_order
            FROM tracked_repositories ORDER BY sort_order
            """)
        return try rows.enumerated().map { index, row in
            guard try row[12].int() == index else { throw Self.invalidState() }
            let statusValue = try row[9].optionalText(), id = try row[0].text()
            let status = statusValue.flatMap(InsightStatus.init(rawValue:))
            guard statusValue == nil || status != nil else { throw Self.invalidState() }
            return GitHubRepository(id: id, accountID: try row[1].text(), githubID: try row[2].optionalText(),
                owner: try row[3].text(), name: try row[4].text(), url: try row[5].text(), enabled: try row[6].bool(),
                createdAt: try row[7].date(), samples: try readSamples(id, database: database, owner: .repository).map(\.sample),
                lastAttemptAt: try row[8].optionalDate(), lastStatus: status, lastReason: try row[10].optionalText(),
                lastAttemptProducedCount: try row[11].bool())
        }
    }

    private func decodeRepositoryTotal(_ row: [SQLiteValue]) throws -> RepositoryRefreshTotal {
        RepositoryRefreshTotal(id: try row[0].text(), accountID: try row[1].text(), completedAt: try row[2].date(),
            cohortKey: try row[3].text(), count: try row[4].optionalInt(), approximate: try row[5].optionalBool())
    }
    private static let repositoryTotalColumns = "SELECT id, account_id, completed_at, cohort_key, count, approximate FROM repository_refresh_totals"
    private func readRepositoryTotals(_ database: SQLiteDatabase) throws -> [RepositoryRefreshTotal] {
        try database.rows(Self.repositoryTotalColumns + " ORDER BY rowid").map(decodeRepositoryTotal)
    }

    private func writeRepositories(_ saved: SavedState, previous: SavedState, database: SQLiteDatabase) throws {
        let repositoryIDs = Set(saved.repositories.map(\.id))
        for repository in previous.repositories where !repositoryIDs.contains(repository.id) {
            try database.execute("DELETE FROM tracked_repositories WHERE id = ?", [.text(repository.id)])
        }
        try database.execute("UPDATE repository_settings SET sort = ? WHERE singleton = 1", [.text(saved.repositorySort.rawValue)])
        for (index, repository) in saved.repositories.enumerated() {
            if let old = previous.repositories.first(where: { $0.id == repository.id }) {
                guard old.accountID == repository.accountID, old.createdAt == repository.createdAt,
                      old.githubID == nil || old.githubID == repository.githubID,
                      old.url == repository.url || old.githubID != nil && old.githubID == repository.githubID else { throw Self.invalidState() }
            }
            try database.execute("""
                INSERT INTO tracked_repositories(id, account_id, github_id, owner, name, url, enabled, created_at,
                    last_attempt_at, last_status, last_reason, last_attempt_produced_count, sort_order)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET github_id=excluded.github_id, owner=excluded.owner, name=excluded.name,
                    url=excluded.url, enabled=excluded.enabled, last_attempt_at=excluded.last_attempt_at,
                    last_status=excluded.last_status, last_reason=excluded.last_reason,
                    last_attempt_produced_count=excluded.last_attempt_produced_count, sort_order=excluded.sort_order
                """, [.text(repository.id), .text(repository.accountID), .optionalText(repository.githubID),
                    .text(repository.owner), .text(repository.name), .text(repository.url), .boolean(repository.enabled),
                    .date(repository.createdAt), .date(repository.lastAttemptAt), .optionalText(repository.lastStatus?.rawValue),
                    .optionalText(repository.lastReason), .boolean(repository.lastAttemptProducedCount), .integer(Int64(index))])
            try synchronizeSamples(repository.samples, entityID: repository.id, owner: .repository, database: database)
        }
        let totalIDs = Set(saved.repositoryTotals.map(\.id))
        for total in previous.repositoryTotals where !totalIDs.contains(total.id) {
            try database.execute("DELETE FROM repository_refresh_totals WHERE id = ?", [.text(total.id)])
        }
        for total in saved.repositoryTotals {
            let existing = try database.rows(Self.repositoryTotalColumns + " WHERE id = ?", [.text(total.id)])
            if let row = existing.first {
                guard try decodeRepositoryTotal(row) == total else { throw Self.invalidState() }
            } else {
                try database.execute("""
                    INSERT INTO repository_refresh_totals(id, account_id, completed_at, cohort_key, count, approximate)
                    VALUES(?, ?, ?, ?, ?, ?)
                    """, [.text(total.id), .text(total.accountID), .date(total.completedAt), .text(total.cohortKey),
                        total.count.map { .integer(Int64($0)) } ?? .null, .optionalBoolean(total.approximate)])
            }
        }
    }

    private typealias StoredSample = (id: Int64, sample: AudienceSample)
    private enum SampleOwner: Equatable {
        case account, repository
        var table: String { self == .account ? "samples" : "repository_samples" }
        var column: String { self == .account ? "account_id" : "repository_id" }
    }
    private func readSamples(_ accountID: String, database: SQLiteDatabase, owner: SampleOwner = .account) throws -> [StoredSample] {
        try database.rows("SELECT id, measured_at, count, metric, approximate, source FROM \(owner.table) WHERE \(owner.column) = ? ORDER BY id", [.text(accountID)]).map { row in
            guard let metric = AudienceMetric(rawValue: try row[3].text()) else { throw Self.invalidState() }
            return (try row[0].int64(), AudienceSample(date: try row[1].date(), count: try row[2].int(),
                metric: metric, approximate: try row[4].optionalBool(), source: try row[5].optionalText()))
        }
    }

    private func synchronizeSamples(_ account: SocialAccount, database: SQLiteDatabase) throws {
        try synchronizeSamples(account.samples, entityID: account.id, owner: .account, database: database)
    }
    private func synchronizeSamples(_ incoming: [AudienceSample], entityID: String, owner: SampleOwner, database: SQLiteDatabase) throws {
        let stored = try readSamples(entityID, database: database, owner: owner)
        var common = 0
        while common < min(stored.count, incoming.count), stored[common].sample == incoming[common] { common += 1 }
        let start: Int
        if common > 0 { start = 0 }
        else {
            common = Self.suffixOverlap(stored.map(\.sample), incoming)
            start = stored.count - common
        }
        if common == 0 {
            if !stored.isEmpty { try database.execute("DELETE FROM \(owner.table) WHERE \(owner.column) = ?", [.text(entityID)]) }
        } else if common != stored.count {
            try database.execute("DELETE FROM \(owner.table) WHERE \(owner.column) = ? AND (id < ? OR id > ?)",
                [.text(entityID), .integer(stored[start].id), .integer(stored[start + common - 1].id)])
        }
        for sample in incoming.dropFirst(common) {
            try database.execute("INSERT INTO \(owner.table)(\(owner.column), measured_at, count, metric, approximate, source) VALUES(?, ?, ?, ?, ?, ?)",
                [.text(entityID), .date(sample.date), .integer(Int64(sample.count)), .text(sample.metric.rawValue),
                 .optionalBoolean(sample.approximate), .optionalText(sample.source)])
        }
    }

    /// KMP overlap remains linear when a long history contains repeated values.
    private static func suffixOverlap(_ old: [AudienceSample], _ new: [AudienceSample]) -> Int {
        guard !old.isEmpty, !new.isEmpty else { return 0 }
        var prefix = [Int](repeating: 0, count: new.count)
        var matched = 0
        if new.count > 1 {
            for index in 1..<new.count {
                while matched > 0 && new[index] != new[matched] { matched = prefix[matched - 1] }
                if new[index] == new[matched] { matched += 1 }
                prefix[index] = matched
            }
        }
        matched = 0
        for sample in old {
            while matched > 0 && (matched == new.count || sample != new[matched]) { matched = prefix[matched - 1] }
            if sample == new[matched] { matched += 1 }
        }
        return matched
    }

    private func insertAttempt(_ attempt: FetchAttempt, database: SQLiteDatabase) throws {
        let existing = try database.rows(Self.attemptColumns + " WHERE id = ?", [.text(attempt.id)])
        if let row = existing.first {
            guard try decodeAttempt(row) == attempt else { throw Self.invalidState() }
            return // An identical retry is idempotent; another observation has a new ID.
        }
        try database.execute("""
            INSERT INTO fetch_attempts(id, account_id, attempted_at, interval_seconds, count, metric,
                approximate, status, reason, source, measured_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(attempt.id), .text(attempt.accountID), .date(attempt.attemptedAt),
                   attempt.interval.map(SQLiteValue.real) ?? .null, attempt.count.map { .integer(Int64($0)) } ?? .null,
                   .text(attempt.metric.rawValue), .optionalBoolean(attempt.approximate), .text(attempt.status.rawValue),
                   .optionalText(attempt.reason), .optionalText(attempt.source), .date(attempt.measuredAt)])
    }

    private static let attemptColumns = "SELECT id, account_id, attempted_at, interval_seconds, count, metric, approximate, status, reason, source, measured_at FROM fetch_attempts"
    private func readAttempts(accountID: String, database: SQLiteDatabase) throws -> [FetchAttempt] {
        try database.rows(Self.attemptColumns + " WHERE account_id = ? ORDER BY attempted_at, rowid", [.text(accountID)]).map(decodeAttempt)
    }
    private func decodeAttempt(_ row: [SQLiteValue]) throws -> FetchAttempt {
        guard let metric = AudienceMetric(rawValue: try row[5].text()),
              let status = InsightStatus(rawValue: try row[7].text()) else { throw Self.invalidState() }
        return FetchAttempt(id: try row[0].text(), accountID: try row[1].text(), attemptedAt: try row[2].date(),
            interval: try row[3].optionalDouble(), count: try row[4].optionalInt(), metric: metric,
            approximate: try row[6].optionalBool(), status: status, reason: try row[8].optionalText(),
            source: try row[9].optionalText(), measuredAt: try row[10].optionalDate())
    }

    private static let refreshTotalColumns = "SELECT id, completed_at, cohort_key, count FROM refresh_totals"
    private func decodeRefreshTotal(_ row: [SQLiteValue]) throws -> RefreshTotal {
        let total = RefreshTotal(id: try row[0].text(), completedAt: try row[1].date(),
                                 cohortKey: try row[2].text(), count: try row[3].optionalInt())
        try Self.validate(total)
        return total
    }
    private func readRefreshTotals(_ database: SQLiteDatabase) throws -> [RefreshTotal] {
        let totals = try database.rows(Self.refreshTotalColumns + " ORDER BY rowid").map(decodeRefreshTotal)
        guard totals.count <= 2 else { throw Self.invalidState() }
        return totals
    }
    private func insertRefreshTotal(_ total: RefreshTotal, database: SQLiteDatabase) throws {
        let existing = try database.rows(Self.refreshTotalColumns + " WHERE id = ?", [.text(total.id)])
        if let row = existing.first {
            guard try decodeRefreshTotal(row) == total else { throw Self.invalidState() }
            return
        }
        try database.execute("INSERT INTO refresh_totals(id, completed_at, cohort_key, count) VALUES(?, ?, ?, ?)",
            [.text(total.id), .date(total.completedAt), .text(total.cohortKey), total.count.map { .integer(Int64($0)) } ?? .null])
        // A failed refresh is a real baseline with NULL count, never a repeated
        // last-known total. Commit order remains reliable after clock changes.
        try database.execute("DELETE FROM refresh_totals WHERE rowid NOT IN (SELECT rowid FROM refresh_totals ORDER BY rowid DESC LIMIT 2)")
    }

    private static let refreshTotalsSchema = """
        CREATE TABLE refresh_totals(
            id TEXT PRIMARY KEY NOT NULL, completed_at REAL NOT NULL, cohort_key TEXT NOT NULL,
            count INTEGER CHECK(count IS NULL OR count BETWEEN 0 AND 180143985094819820)
        ) STRICT;
        """

    private static let repositorySchema = """
        CREATE TABLE repository_settings(
            singleton INTEGER PRIMARY KEY CHECK(singleton=1), sort TEXT NOT NULL CHECK(sort IN ('stars','change','name'))
        ) STRICT;
        INSERT INTO repository_settings(singleton,sort) VALUES(1,'stars');
        CREATE TABLE tracked_repositories(
            id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            github_id TEXT, owner TEXT NOT NULL, name TEXT NOT NULL, url TEXT NOT NULL,
            enabled INTEGER NOT NULL CHECK(enabled IN (0,1)), created_at REAL NOT NULL, last_attempt_at REAL,
            last_status TEXT CHECK(last_status IS NULL OR last_status IN ('available','partial','unavailable','unsupported','login_required','blocked','extraction_error')),
            last_reason TEXT, last_attempt_produced_count INTEGER NOT NULL CHECK(last_attempt_produced_count IN (0,1)),
            sort_order INTEGER NOT NULL CHECK(sort_order>=0), UNIQUE(account_id,url)
        ) STRICT;
        CREATE UNIQUE INDEX repository_github_identity ON tracked_repositories(account_id,github_id) WHERE github_id IS NOT NULL;
        CREATE TABLE repository_samples(
            id INTEGER PRIMARY KEY AUTOINCREMENT, repository_id TEXT NOT NULL REFERENCES tracked_repositories(id) ON DELETE CASCADE,
            measured_at REAL NOT NULL, count INTEGER NOT NULL CHECK(count BETWEEN 0 AND 9007199254740991),
            metric TEXT NOT NULL CHECK(metric='stars'), approximate INTEGER CHECK(approximate IS NULL OR approximate IN (0,1)), source TEXT
        ) STRICT;
        CREATE INDEX repository_sample_order ON repository_samples(repository_id,id);
        CREATE TABLE repository_refresh_totals(
            id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            completed_at REAL NOT NULL, cohort_key TEXT NOT NULL,
            count INTEGER CHECK(count IS NULL OR count BETWEEN 0 AND 9007199254740991000),
            approximate INTEGER CHECK(approximate IS NULL OR approximate IN (0,1))
        ) STRICT;
        """

    private static let latestPostSchema = """
        CREATE TABLE latest_post_cache(
            account_id TEXT PRIMARY KEY NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            checked_at REAL NOT NULL, post_json TEXT CHECK(post_json IS NULL OR length(CAST(post_json AS BLOB))<=262144),
            sort_order INTEGER NOT NULL CHECK(sort_order>=0)
        ) STRICT;
        """

    private static let schema = """
        PRAGMA application_id = 1129071700;
        PRAGMA user_version = 4;
        CREATE TABLE settings(
            singleton INTEGER PRIMARY KEY CHECK(singleton=1), state_version INTEGER NOT NULL CHECK(state_version=1),
            refresh_interval REAL NOT NULL CHECK(refresh_interval IN (1800,3600,21600,86400)),
            show_dock_badge INTEGER NOT NULL CHECK(show_dock_badge IN (0,1)), last_refresh_at REAL,
            language TEXT CHECK(language IS NULL OR language IN ('system','de','en','es'))
        ) STRICT;
        CREATE TABLE accounts(
            id TEXT PRIMARY KEY NOT NULL, platform TEXT NOT NULL CHECK(platform IN ('instagram','tiktok','linkedin','youtube','x','threads','twitch','github','telegram','static')),
            url TEXT NOT NULL, label TEXT NOT NULL, enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
            use_session INTEGER NOT NULL CHECK(use_session IN (0,1)), last_attempt_at REAL,
            last_status TEXT CHECK(last_status IS NULL OR last_status IN ('available','partial','unavailable','unsupported','login_required','blocked','extraction_error')),
            last_reason TEXT, last_attempt_produced_count INTEGER NOT NULL CHECK(last_attempt_produced_count IN (0,1)),
            sort_order INTEGER NOT NULL CHECK(sort_order>=0)
        ) STRICT;
        CREATE UNIQUE INDEX account_profile_identity ON accounts(platform,url) WHERE platform <> 'static';
        CREATE TABLE samples(
            id INTEGER PRIMARY KEY AUTOINCREMENT, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            measured_at REAL NOT NULL, count INTEGER NOT NULL CHECK(count BETWEEN 0 AND 9007199254740991),
            metric TEXT NOT NULL CHECK(metric IN ('followers','subscribers')),
            approximate INTEGER CHECK(approximate IS NULL OR approximate IN (0,1)), source TEXT
        ) STRICT;
        CREATE INDEX samples_account_order ON samples(account_id,id);
        CREATE TABLE fetch_attempts(
            id TEXT PRIMARY KEY NOT NULL, account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
            attempted_at REAL NOT NULL, interval_seconds REAL CHECK(interval_seconds IS NULL OR interval_seconds IN (1800,3600,21600,86400)),
            count INTEGER CHECK(count IS NULL OR count BETWEEN 0 AND 9007199254740991),
            metric TEXT NOT NULL CHECK(metric IN ('followers','subscribers')),
            approximate INTEGER CHECK(approximate IS NULL OR approximate IN (0,1)),
            status TEXT NOT NULL CHECK(status IN ('available','partial','unavailable','unsupported','login_required','blocked','extraction_error')),
            reason TEXT, source TEXT, measured_at REAL, CHECK(count IS NULL OR measured_at IS NOT NULL)
        ) STRICT;
        CREATE INDEX attempts_account_time ON fetch_attempts(account_id,attempted_at);
        \(refreshTotalsSchema)
        \(repositorySchema)
        \(latestPostSchema)
        """
}

private enum SQLiteValue: Equatable {
    case integer(Int64), real(Double), text(String), null
    static func boolean(_ value: Bool) -> Self { .integer(value ? 1 : 0) }
    static func optionalBoolean(_ value: Bool?) -> Self { value.map(boolean) ?? .null }
    static func optionalText(_ value: String?) -> Self { value.map(Self.text) ?? .null }
    // Foundation's native epoch preserves the complete Date Double exactly.
    // Converting to Unix seconds and back can lose fractional measurement bits.
    static func date(_ value: Date?) -> Self { value.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null }
    func text() throws -> String { guard case .text(let value) = self else { throw SQLiteFailure() }; return value }
    func optionalText() throws -> String? { self == .null ? nil : try text() }
    func int64() throws -> Int64 { guard case .integer(let value) = self else { throw SQLiteFailure() }; return value }
    func int() throws -> Int { guard let value = Int(exactly: try int64()) else { throw SQLiteFailure() }; return value }
    func optionalInt() throws -> Int? { self == .null ? nil : try int() }
    func double() throws -> Double {
        switch self { case .real(let value): return value; case .integer(let value): return Double(value); default: throw SQLiteFailure() }
    }
    func optionalDouble() throws -> Double? { self == .null ? nil : try double() }
    func bool() throws -> Bool { let value = try int64(); guard value == 0 || value == 1 else { throw SQLiteFailure() }; return value == 1 }
    func optionalBool() throws -> Bool? { self == .null ? nil : try bool() }
    func date() throws -> Date { Date(timeIntervalSinceReferenceDate: try double()) }
    func optionalDate() throws -> Date? { self == .null ? nil : try date() }
}

private struct SQLiteFailure: LocalizedError {
    var code: Int32 = SQLITE_MISMATCH
    var errorDescription: String? { L10n.text("Die gespeicherte Version oder ihre Einstellungen sind ungültig.") + " (SQLite \(code))" }
}

private final class SQLiteDatabase {
    private var handle: OpaquePointer?
    init(url: URL) throws {
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK else { close(); throw SQLiteFailure(code: result) }
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 2_000)
        do {
            try execute("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL;")
        } catch { close(); throw error }
    }
    deinit { close() }
    func close() { if let handle { sqlite3_close_v2(handle); self.handle = nil } }
    func transaction<T>(immediate: Bool = true, _ body: () throws -> T) throws -> T {
        try execute(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
        do { let value = try body(); try execute("COMMIT"); return value }
        catch { try? execute("ROLLBACK"); throw error }
    }
    func scalarInt(_ sql: String) throws -> Int64 { guard let row = try rows(sql).first, let value = row.first else { throw SQLiteFailure() }; return try value.int64() }
    func execute(_ sql: String, _ parameters: [SQLiteValue] = []) throws {
        if parameters.isEmpty {
            let result = sqlite3_exec(handle, sql, nil, nil, nil)
            guard result == SQLITE_OK else { throw SQLiteFailure(code: result) }
        } else {
            let statement = try prepare(sql, parameters)
            defer { sqlite3_finalize(statement) }
            let result = sqlite3_step(statement)
            guard result == SQLITE_DONE else { throw SQLiteFailure(code: result) }
        }
    }
    func rows(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> [[SQLiteValue]] {
        let statement = try prepare(sql, parameters)
        defer { sqlite3_finalize(statement) }
        var output: [[SQLiteValue]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return output }
            guard result == SQLITE_ROW else { throw SQLiteFailure(code: result) }
            var row: [SQLiteValue] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(.integer(sqlite3_column_int64(statement, column)))
                case SQLITE_FLOAT: row.append(.real(sqlite3_column_double(statement, column)))
                case SQLITE_TEXT:
                    guard let text = sqlite3_column_text(statement, column) else { throw SQLiteFailure() }
                    let length = Int(sqlite3_column_bytes(statement, column))
                    guard let value = String(bytes: UnsafeBufferPointer(start: text, count: length), encoding: .utf8) else { throw SQLiteFailure() }
                    row.append(.text(value))
                case SQLITE_NULL: row.append(.null)
                default: throw SQLiteFailure()
                }
            }
            output.append(row)
        }
    }
    private func prepare(_ sql: String, _ parameters: [SQLiteValue]) throws -> OpaquePointer {
        var pointer: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &pointer, nil)
        guard result == SQLITE_OK, let statement = pointer else { throw SQLiteFailure(code: result) }
        guard sqlite3_bind_parameter_count(statement) == Int32(parameters.count) else { sqlite3_finalize(statement); throw SQLiteFailure() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1), code: Int32
            switch value {
            case .integer(let number): code = sqlite3_bind_int64(statement, index, number)
            case .real(let number): code = sqlite3_bind_double(statement, index, number)
            case .text(let text): code = text.withCString { sqlite3_bind_text(statement, index, $0, Int32(text.utf8.count), transient) }
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else { sqlite3_finalize(statement); throw SQLiteFailure(code: code) }
        }
        return statement
    }
}
