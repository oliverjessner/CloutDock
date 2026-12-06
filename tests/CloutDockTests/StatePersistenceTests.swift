import AppKit
import CSQLite
import Foundation
import XCTest
@testable import CloutDock

final class StatePersistenceTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockTests-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testFirstLaunchIsEmpty() throws {
        let saved = try StatePersistence(directory: directory).load()
        XCTAssertTrue(saved.accounts.isEmpty)
        XCTAssertEqual(saved.refreshInterval, 21_600)
        XCTAssertTrue(saved.showDockBadge)
    }

    func testRoundTripKeepsRealZeroAndPrivatePermissions() throws {
        let storage = StatePersistence(directory: directory)
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.samples = [AudienceSample(date: Date(timeIntervalSince1970: 1_790_000_000), count: 0,
                                         metric: .followers, approximate: false)]
        let saved = SavedState(accounts: [account], refreshInterval: 1_800, showDockBadge: false)
        try storage.save(saved)
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, saved.accounts)
        XCTAssertEqual(loaded.refreshInterval, 1_800)
        XCTAssertFalse(loaded.showDockBadge)
        let file = try FileManager.default.attributesOfItem(atPath: storage.databaseURL.path)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["cloutdock.sqlite"])
    }

    func testCorruptFileCannotBeOverwritten() throws {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let original = Data("damaged SQLite database".utf8)
        try original.write(to: storage.databaseURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), original)
    }

    func testUnsupportedVersionIsPreserved() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        _ = try sql("PRAGMA user_version=99")
        let original = try Data(contentsOf: storage.databaseURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), original)
    }

    func testInvalidReplacementPreservesLastGoodState() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState(refreshInterval: 1_800))
        let original = try Data(contentsOf: storage.databaseURL)
        XCTAssertThrowsError(try storage.save(SavedState(refreshInterval: 17)))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), original)
    }

    func testDuplicateIdentityAndWrongMetricRejected() throws {
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        var another = account
        another.id = UUID().uuidString.lowercased()
        XCTAssertThrowsError(try StatePersistence.validate(SavedState(accounts: [account, another])))
        another.samples = [AudienceSample(date: Date(), count: 10, metric: .subscribers)]
        XCTAssertThrowsError(try StatePersistence.validate(SavedState(accounts: [another])))
    }

    func testStoreRestoresSettingsAndOnlySumsEnabledAccounts() async throws {
        let storage = StatePersistence(directory: directory)
        var active = SocialAccount(platform: .github, url: "https://github.com/active")
        var paused = SocialAccount(platform: .github, url: "https://github.com/paused", enabled: false)
        active.samples = [AudienceSample(date: Date(), count: 0, metric: .followers, approximate: false)]
        active.lastAttemptProducedCount = true
        paused.samples = [AudienceSample(date: Date(), count: 100, metric: .followers, approximate: false)]
        try storage.save(SavedState(accounts: [active, paused], refreshInterval: 3_600, showDockBadge: false))
        await MainActor.run {
            let store = AppStore(supportDirectory: directory)
            XCTAssertEqual(store.accounts.count, 2)
            XCTAssertEqual(store.total, 0)
            XCTAssertEqual(store.measuredCount, 1)
            XCTAssertEqual(store.refreshInterval, 3_600)
            XCTAssertEqual(store.menuBarTitle, "0")
        }
    }

    func testStoreRollsBackSettingsWhenFileBecomesCorrupt() async throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        let corrupt = Data("do not overwrite this evidence".utf8)
        try corrupt.write(to: storage.databaseURL)
        await MainActor.run {
            store.setInterval(1_800)
            XCTAssertEqual(store.refreshInterval, 21_600)
            XCTAssertNotNil(store.storageIssue)
        }
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), corrupt)
    }

    func testFailedAccountSaveDoesNotClaimAccountWasSaved() async throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        let corrupt = Data("keep corrupt evidence".utf8)
        try corrupt.write(to: storage.databaseURL)
        var draft = AccountDraft()
        draft.platform = .github; draft.profileName = "example"
        do {
            try await store.save(draft)
            XCTFail("Account save must surface the write failure")
        } catch { /* Expected; the UI keeps its account editor open. */ }
        await MainActor.run {
            XCTAssertTrue(store.accounts.isEmpty)
            XCTAssertFalse(store.isRefreshing)
        }
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), corrupt)
    }

    func testFractionalDatesAndUnchangedHistoryRoundTripExactly() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("fractional")
        account.samples = [sample(5, at: date)]
        account.lastAttemptAt = date
        let saved = SavedState(accounts: [account], lastRefreshFinishedAt: date)
        try storage.save(saved)
        let ids = try sql("SELECT id FROM samples ORDER BY id")
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, saved.accounts)
        XCTAssertEqual(loaded.lastRefreshFinishedAt, date)
        try storage.save(saved)
        XCTAssertEqual(try sql("SELECT id FROM samples ORDER BY id"), ids)
    }

    func testExistingDatabaseExtraColumnsDoNotChangeSavedData() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("existing")
        account.samples = [sample(0, at: date)]
        let observation = attempt(account, at: date, count: 0)
        let saved = SavedState(accounts: [account], refreshInterval: 3_600, language: .spanish)
        try storage.save(saved, attempt: observation)
        _ = try sql("ALTER TABLE settings ADD COLUMN unused_previous_field INTEGER NOT NULL DEFAULT 1")
        XCTAssertEqual(try storage.load().accounts, saved.accounts)
        try storage.save(saved)
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), [observation])
        XCTAssertEqual(try sql("SELECT unused_previous_field FROM settings"), [["1"]])
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
    }

    func testOtherApplicationDatabaseIsPreserved() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState(refreshInterval: 3_600))
        XCTAssertEqual(try storage.load().refreshInterval, 3_600)
        _ = try sql("PRAGMA application_id=1234")
        let database = try Data(contentsOf: storage.databaseURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), database)
    }

    func testAppendAndFrontPruningKeepExistingSampleRows() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("incremental")
        account.samples = [sample(5, at: date), sample(6, at: date.addingTimeInterval(1))]
        try storage.save(SavedState(accounts: [account]))
        let first = try sql("SELECT id FROM samples ORDER BY id")
        account.samples.append(sample(7, at: date.addingTimeInterval(2)))
        try storage.save(SavedState(accounts: [account]))
        let appended = try sql("SELECT id FROM samples ORDER BY id")
        XCTAssertEqual(Array(appended.prefix(2)), first)
        account.samples.removeFirst()
        account.samples.append(sample(8, at: date.addingTimeInterval(3)))
        try storage.save(SavedState(accounts: [account]))
        let pruned = try sql("SELECT id FROM samples ORDER BY id")
        XCTAssertEqual(Array(pruned.prefix(2)), Array(appended.suffix(2)))
        XCTAssertEqual(try storage.load().accounts, [account])
    }

    func testAttemptsPreserveRepeatedCountsFailuresAndIdempotentRetries() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        let account = makeAccount("attempts")
        let saved = SavedState(accounts: [account])
        let first = attempt(account, at: date, count: 10)
        try storage.save(saved, attempt: first)
        try storage.save(saved, attempt: first)
        let repeated = attempt(account, at: date, count: 10)
        let missing = attempt(account, at: date.addingTimeInterval(1), count: nil, status: .unavailable)
        let failed = attempt(account, at: date.addingTimeInterval(2), count: nil, status: .extractionError)
        try storage.save(saved, attempt: repeated)
        try storage.save(saved, attempt: missing)
        try storage.save(saved, attempt: failed)
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), [first, repeated, missing, failed])
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id).map(\.count), [10, 10, nil, nil])
    }

    func testAttemptFailureRollsBackSnapshotAndSamplesInSameTransaction() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("rollback")
        account.samples = [sample(10, at: date)]
        let original = SavedState(accounts: [account], refreshInterval: 3_600)
        let first = attempt(account, at: date, count: 10)
        try storage.save(original, attempt: first)
        _ = try sql("CREATE TRIGGER fail_attempt BEFORE INSERT ON fetch_attempts BEGIN SELECT RAISE(ABORT, 'controlled write failure'); END")
        account.samples.append(sample(11, at: date.addingTimeInterval(1)))
        account.label = "Must roll back"
        let next = SavedState(accounts: [account], refreshInterval: 1_800)
        XCTAssertThrowsError(try storage.save(next, attempt: attempt(account, at: date.addingTimeInterval(1), count: 11)))
        let restored = try storage.load()
        XCTAssertEqual(restored.accounts, original.accounts)
        XCTAssertEqual(restored.refreshInterval, original.refreshInterval)
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), [first])
        XCTAssertEqual(try sql("PRAGMA integrity_check"), [["ok"]])
    }

    func testOrderAndDeletionKeepOtherAccountsHistory() throws {
        let storage = StatePersistence(directory: directory)
        var first = makeAccount("first"), second = makeAccount("second")
        first.samples = [sample(1, at: Date())]; second.samples = [sample(2, at: Date())]
        try storage.save(SavedState(accounts: [first, second]), attempt: attempt(first, at: Date(), count: 1))
        let secondAttempt = attempt(second, at: Date(), count: 2)
        try storage.save(SavedState(accounts: [second, first]), attempt: secondAttempt)
        XCTAssertEqual(try storage.load().accounts.map(\.id), [second.id, first.id])
        try storage.save(SavedState(accounts: [second]))
        XCTAssertEqual(try storage.loadAttempts(accountID: first.id), [])
        XCTAssertEqual(try storage.loadAttempts(accountID: second.id), [secondAttempt])
        XCTAssertEqual(try sql("SELECT count(*) FROM samples"), [["1"]])
        XCTAssertEqual(try sql("PRAGMA foreign_key_check"), [])
        XCTAssertThrowsError(try sql("PRAGMA foreign_keys=ON; INSERT INTO samples(account_id,measured_at,count,metric) VALUES('missing',0,1,'followers')"))
    }

    func testForeignKeyCorruptionFailsClosed() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        _ = try sql("PRAGMA foreign_keys=OFF; INSERT INTO samples(account_id,measured_at,count,metric) VALUES('missing',0,1,'followers')")
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try sql("SELECT count(*) FROM samples"), [["1"]])
    }

    func testStaticEntriesHaveIndependentEmptyURLsAndExactManualValues() throws {
        let storage = StatePersistence(directory: directory)
        let platform = try XCTUnwrap(SocialPlatform(rawValue: "static"))
        var first = SocialAccount(platform: platform, url: "", label: "Offline audience")
        first.samples = [AudienceSample(date: Date(), count: 0, metric: platform.metric, approximate: false, source: "manual")]
        var second = first; second.id = UUID().uuidString.lowercased()
        second.label = "Another audience"
        try storage.save(SavedState(accounts: [first, second]))
        XCTAssertEqual(try storage.load().accounts, [first, second])
        second.useSession = true
        XCTAssertThrowsError(try StatePersistence.validate(SavedState(accounts: [second])))
        second.useSession = false; second.samples[0].approximate = nil
        XCTAssertThrowsError(try StatePersistence.validate(SavedState(accounts: [second])))
    }

    func testVersionOneUpgradePreservesAllRowsWithoutInventingRefreshTotals() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("upgrade")
        account.samples = [sample(5, at: date), sample(7, at: date.addingTimeInterval(1))]
        account.lastAttemptAt = date.addingTimeInterval(2)
        account.lastAttemptProducedCount = false
        account.lastStatus = .extractionError; account.lastReason = "engine_error"
        let saved = SavedState(accounts: [account], refreshInterval: 3_600, showDockBadge: false,
                               lastRefreshFinishedAt: date.addingTimeInterval(2), language: .spanish)
        let first = attempt(account, at: date, count: 5)
        let failed = attempt(account, at: date.addingTimeInterval(2), count: nil, status: .extractionError)
        try storage.save(saved, attempt: first)
        try storage.save(saved, attempt: failed)
        _ = try sql("DROP TABLE latest_post_cache; DROP TABLE repository_samples; DROP TABLE tracked_repositories; DROP TABLE repository_refresh_totals; DROP TABLE repository_settings; DROP TABLE refresh_totals; PRAGMA user_version=1")
        let settings = try sql("SELECT * FROM settings")
        let accounts = try sql("SELECT * FROM accounts ORDER BY sort_order")
        let samples = try sql("SELECT * FROM samples ORDER BY id")
        let attempts = try sql("SELECT * FROM fetch_attempts ORDER BY rowid")
        let restored = try storage.load()
        XCTAssertEqual(restored.accounts, saved.accounts)
        XCTAssertEqual(restored.refreshInterval, saved.refreshInterval)
        XCTAssertEqual(restored.showDockBadge, saved.showDockBadge)
        XCTAssertEqual(restored.lastRefreshFinishedAt, saved.lastRefreshFinishedAt)
        XCTAssertEqual(restored.language, saved.language)
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), [first, failed])
        XCTAssertEqual(try storage.loadRefreshTotals(), [])
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
        XCTAssertEqual(try sql("SELECT * FROM settings"), settings)
        XCTAssertEqual(try sql("SELECT * FROM accounts ORDER BY sort_order"), accounts)
        XCTAssertEqual(try sql("SELECT * FROM samples ORDER BY id"), samples)
        XCTAssertEqual(try sql("SELECT * FROM fetch_attempts ORDER BY rowid"), attempts)
        XCTAssertEqual(try storage.loadRefreshTotals(), [])
    }

    func testFailedVersionOneUpgradeRollsBackWithoutChangingExistingRows() throws {
        let storage = StatePersistence(directory: directory)
        var account = makeAccount("blocked-upgrade")
        account.samples = [sample(12, at: Date())]
        try storage.save(SavedState(accounts: [account]))
        _ = try sql("DROP TABLE latest_post_cache; DROP TABLE repository_samples; DROP TABLE tracked_repositories; DROP TABLE repository_refresh_totals; DROP TABLE repository_settings; DROP TABLE refresh_totals; CREATE TABLE refresh_totals(incompatible TEXT); PRAGMA user_version=1")
        let accounts = try sql("SELECT * FROM accounts")
        let samples = try sql("SELECT * FROM samples")
        XCTAssertThrowsError(try storage.load())
        XCTAssertEqual(try sql("PRAGMA user_version"), [["1"]])
        XCTAssertEqual(try sql("SELECT * FROM accounts"), accounts)
        XCTAssertEqual(try sql("SELECT * FROM samples"), samples)
        XCTAssertEqual(try sql("SELECT name FROM pragma_table_info('refresh_totals')"), [["incompatible"]])
    }

    func testRefreshTotalsKeepLatestTwoCommittedAndIdempotentRetries() throws {
        let storage = StatePersistence(directory: directory)
        let saved = SavedState(), date = Date()
        let first = RefreshTotal(completedAt: date, cohortKey: "same-cohort", count: 100)
        let second = RefreshTotal(completedAt: date, cohortKey: "same-cohort", count: 100)
        try storage.save(saved, refreshTotal: first)
        try storage.save(saved, refreshTotal: second)
        try storage.save(saved, refreshTotal: second)
        XCTAssertEqual(try storage.loadRefreshTotals(), [first, second])
        let old = RefreshTotal(completedAt: date.addingTimeInterval(-1), cohortKey: "earlier-cohort", count: 90)
        try storage.save(saved, refreshTotal: old)
        XCTAssertEqual(try storage.loadRefreshTotals(), [second, old])
        let third = RefreshTotal(completedAt: date, cohortKey: "same-cohort", count: 101)
        try storage.save(saved, refreshTotal: third)
        XCTAssertEqual(try storage.loadRefreshTotals(), [old, third])
    }

    func testClockMovingBackwardKeepsMostRecentlyCommittedRefreshAfterReopen() throws {
        let storage = StatePersistence(directory: directory)
        let saved = SavedState(), date = Date()
        let first = RefreshTotal(completedAt: date, cohortKey: "same-cohort", count: 100)
        let second = RefreshTotal(completedAt: date.addingTimeInterval(60), cohortKey: "same-cohort", count: 105)
        let backdated = RefreshTotal(completedAt: date.addingTimeInterval(-60), cohortKey: "same-cohort", count: 110)
        try storage.save(saved, refreshTotal: first)
        try storage.save(saved, refreshTotal: second)
        try storage.save(saved, refreshTotal: backdated)
        XCTAssertEqual(try storage.loadRefreshTotals(), [second, backdated])
        XCTAssertEqual(try StatePersistence(directory: directory).loadRefreshTotals(), [second, backdated])
        try storage.save(saved, refreshTotal: backdated)
        XCTAssertEqual(try storage.loadRefreshTotals(), [second, backdated])
    }

    func testFailedRefreshRemainsImmediatePreviousBaselineAfterRecovery() throws {
        let storage = StatePersistence(directory: directory)
        let saved = SavedState(), date = Date()
        let first = RefreshTotal(completedAt: date, cohortKey: "same-cohort", count: 100)
        let failed = RefreshTotal(completedAt: date.addingTimeInterval(1), cohortKey: "same-cohort", count: nil)
        let recovery = RefreshTotal(completedAt: date.addingTimeInterval(2), cohortKey: "same-cohort", count: 105)
        try storage.save(saved, refreshTotal: first)
        try storage.save(saved, refreshTotal: failed)
        XCTAssertEqual(try storage.loadRefreshTotals(), [first, failed])
        try storage.save(saved, refreshTotal: recovery)
        XCTAssertEqual(try storage.loadRefreshTotals(), [failed, recovery])
        XCTAssertEqual(try sql("SELECT count IS NULL FROM refresh_totals ORDER BY rowid"), [["1"], ["0"]])
    }

    func testRefreshTotalFailureRollsBackSnapshotAttemptAndSamples() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        var account = makeAccount("total-rollback")
        account.samples = [sample(10, at: date)]
        let original = SavedState(accounts: [account], refreshInterval: 3_600)
        let firstAttempt = attempt(account, at: date, count: 10)
        let firstTotal = RefreshTotal(completedAt: date, cohortKey: account.id, count: 10)
        try storage.save(original, attempt: firstAttempt, refreshTotal: firstTotal)
        _ = try sql("CREATE TRIGGER fail_refresh BEFORE INSERT ON refresh_totals BEGIN SELECT RAISE(ABORT, 'controlled write failure'); END")
        account.samples.append(sample(11, at: date.addingTimeInterval(1)))
        account.label = "Must roll back"
        let next = SavedState(accounts: [account], refreshInterval: 1_800)
        let nextAttempt = attempt(account, at: date.addingTimeInterval(1), count: 11)
        let nextTotal = RefreshTotal(completedAt: date.addingTimeInterval(1), cohortKey: account.id, count: 11)
        XCTAssertThrowsError(try storage.save(next, attempt: nextAttempt, refreshTotal: nextTotal))
        XCTAssertEqual(try storage.load().accounts, original.accounts)
        XCTAssertEqual(try storage.load().refreshInterval, original.refreshInterval)
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), [firstAttempt])
        XCTAssertEqual(try storage.loadRefreshTotals(), [firstTotal])
    }

    func testRefreshTotalsAllowExactZeroAndAggregateAboveOneAccountMaximum() throws {
        let storage = StatePersistence(directory: directory)
        let date = Date()
        let zero = RefreshTotal(completedAt: date, cohortKey: "cohort", count: 0)
        let large = RefreshTotal(completedAt: date.addingTimeInterval(1), cohortKey: "cohort", count: 180_143_985_094_819_820)
        try storage.save(SavedState(), refreshTotal: zero)
        try storage.save(SavedState(), refreshTotal: large)
        XCTAssertEqual(try storage.loadRefreshTotals(), [zero, large])
        let invalid = RefreshTotal(completedAt: date.addingTimeInterval(2), cohortKey: "cohort", count: -1)
        XCTAssertThrowsError(try storage.save(SavedState(refreshInterval: 1_800), refreshTotal: invalid))
        XCTAssertEqual(try storage.load().refreshInterval, 21_600)
        XCTAssertEqual(try storage.loadRefreshTotals(), [zero, large])
    }

    private func makeAccount(_ name: String) -> SocialAccount {
        SocialAccount(platform: .github, url: "https://github.com/\(name)")
    }
    private func sample(_ count: Int, at date: Date) -> AudienceSample {
        AudienceSample(date: date, count: count, metric: .followers, approximate: false, source: "followerCount")
    }
    private func attempt(_ account: SocialAccount, at date: Date, count: Int?, status: InsightStatus = .available) -> FetchAttempt {
        FetchAttempt(accountID: account.id, attemptedAt: date, interval: 1_800, count: count,
                     metric: account.platform.metric, approximate: count == nil ? nil : false,
                     status: status, reason: count == nil ? "not_exposed" : nil,
                     source: count == nil ? nil : "followerCount", measuredAt: count == nil ? nil : date)
    }
    @discardableResult
    private func sql(_ text: String) throws -> [[String?]] {
        var database: OpaquePointer?
        let path = StatePersistence(directory: directory).databaseURL.path
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw NSError(domain: "SQLiteTest", code: 1)
        }
        defer { sqlite3_close(database) }
        var rows: [[String?]] = []
        let context = UnsafeMutablePointer<[[String?]]>.allocate(capacity: 1)
        context.initialize(to: [])
        defer { rows = context.pointee; context.deinitialize(count: 1); context.deallocate() }
        let result = sqlite3_exec(database, text, { pointer, count, values, _ in
            guard let pointer else { return 1 }
            let rows = pointer.assumingMemoryBound(to: [[String?]].self)
            rows.pointee.append((0..<Int(count)).map { index in values?[index].map { String(cString: $0) } })
            return 0
        }, context, nil)
        guard result == SQLITE_OK else { throw NSError(domain: "SQLiteTest", code: Int(result)) }
        rows = context.pointee
        return rows
    }
}
