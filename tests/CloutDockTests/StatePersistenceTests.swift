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
        let file = try FileManager.default.attributesOfItem(atPath: storage.stateURL.path)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["cloutdock.sqlite"])
    }

    func testCorruptFileCannotBeOverwritten() throws {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let original = Data("{broken-json".utf8)
        try original.write(to: storage.stateURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.stateURL), original)
    }

    func testUnsupportedVersionIsPreserved() throws {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let original = Data("{\"version\":2,\"accounts\":[],\"refreshInterval\":21600,\"showDockBadge\":true}".utf8)
        try original.write(to: storage.stateURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.stateURL), original)
    }

    func testInvalidReplacementPreservesLastGoodState() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState(refreshInterval: 1_800))
        let original = try Data(contentsOf: storage.stateURL)
        XCTAssertThrowsError(try storage.save(SavedState(refreshInterval: 17)))
        XCTAssertEqual(try Data(contentsOf: storage.stateURL), original)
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
        try corrupt.write(to: storage.stateURL)
        await MainActor.run {
            store.setInterval(1_800)
            XCTAssertEqual(store.refreshInterval, 21_600)
            XCTAssertNotNil(store.storageIssue)
        }
        XCTAssertEqual(try Data(contentsOf: storage.stateURL), corrupt)
    }

    func testFailedAccountSaveDoesNotClaimAccountWasSaved() async throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        let corrupt = Data("keep corrupt evidence".utf8)
        try corrupt.write(to: storage.stateURL)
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
        XCTAssertEqual(try Data(contentsOf: storage.stateURL), corrupt)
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

    func testLegacyJSONMigrationPreservesBytesAndOnlyObservedHistory() throws {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        var account = makeAccount("legacy")
        account.samples = [sample(0, at: date), sample(0, at: date.addingTimeInterval(60))]
        account.lastAttemptAt = date.addingTimeInterval(120)
        account.lastStatus = .extractionError; account.lastReason = "network_or_parser_error"
        account.lastAttemptProducedCount = false
        let original = try writeLegacy(SavedState(accounts: [account], refreshInterval: 900,
            showDockBadge: false, lastRefreshFinishedAt: date.addingTimeInterval(120), language: .spanish))
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, [account])
        XCTAssertEqual(loaded.refreshInterval, 1_800)
        XCTAssertEqual(loaded.language, .spanish)
        XCTAssertFalse(loaded.showDockBadge)
        XCTAssertEqual(try Data(contentsOf: storage.legacyStateURL), original)
        let attempts = try storage.loadAttempts(accountID: account.id)
        XCTAssertEqual(attempts.map(\.count), [0, 0])
        XCTAssertEqual(attempts.map(\.attemptedAt), account.samples.map(\.date))
        XCTAssertTrue(attempts.allSatisfy { $0.interval == nil && $0.status == .available })
        XCTAssertEqual(attempts.map(\.measuredAt), account.samples.map { Optional($0.date) })
        XCTAssertEqual(try sql("SELECT legacy_imported FROM settings"), [["1"]])
        _ = try storage.load()
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id), attempts)
        XCTAssertEqual(try Data(contentsOf: storage.legacyStateURL), original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["state.json", "cloutdock.sqlite"])
    }

    func testCorruptOrUnknownLegacyJSONDoesNotPublishDatabase() throws {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        for bytes in [Data("{broken".utf8), try encodedLegacy(SavedState(version: 2)),
                      try encodedLegacy(SavedState(refreshInterval: 17))] {
            try bytes.write(to: storage.legacyStateURL)
            XCTAssertThrowsError(try storage.load())
            XCTAssertFalse(FileManager.default.fileExists(atPath: storage.databaseURL.path))
            XCTAssertEqual(try Data(contentsOf: storage.legacyStateURL), bytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["state.json"])
        }
    }

    func testExistingDatabaseIsAuthoritativeAndUnknownSchemaFailsClosed() throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState(refreshInterval: 3_600))
        let legacy = try writeLegacy(SavedState(refreshInterval: 900))
        XCTAssertEqual(try storage.load().refreshInterval, 3_600)
        _ = try sql("PRAGMA user_version=99")
        let database = try Data(contentsOf: storage.databaseURL)
        XCTAssertThrowsError(try storage.load())
        XCTAssertThrowsError(try storage.save(SavedState()))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), database)
        XCTAssertEqual(try Data(contentsOf: storage.legacyStateURL), legacy)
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
    private func encodedLegacy(_ saved: SavedState) throws -> Data {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(saved)
    }
    @discardableResult
    private func writeLegacy(_ saved: SavedState) throws -> Data {
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let bytes = try encodedLegacy(saved)
        try bytes.write(to: storage.legacyStateURL)
        return bytes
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
