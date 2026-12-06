import CSQLite
import Foundation
import XCTest
@testable import CloutDock

final class RepositoryPersistenceTests: XCTestCase {
    private var directory: URL!
    private let date = Date(timeIntervalSince1970: 1_800_000_000.125)
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockRepositoryTests-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }
    private var storage: StatePersistence { StatePersistence(directory: directory) }
    private func account(_ owner: String = "example") -> SocialAccount {
        SocialAccount(platform: .github, url: "https://github.com/\(owner)")
    }
    private func repository(_ parent: SocialAccount, name: String = "project", githubID: String? = "42") -> GitHubRepository {
        var repository = GitHubRepository(accountID: parent.id, githubID: githubID,
            owner: "example", name: name, url: "https://github.com/example/\(name)", createdAt: date)
        repository.record(FetchedAudience(count: 0, metric: .stars, approximate: false, status: .available,
            reason: nil, date: date, source: "stargazerCount"), attemptedAt: date)
        return repository
    }

    func testRepositoryRoundTripRetainsZeroSortFailureMetadataAndExistingAudienceHistory() throws {
        var parent = account(), repo = repository(parent)
        parent.samples = [AudienceSample(date: date, count: 77, metric: .followers, approximate: false)]
        repo.record(FetchedAudience(count: nil, metric: .stars, approximate: nil, status: .blocked,
            reason: "rate_limited", date: date.addingTimeInterval(1), source: nil), attemptedAt: date.addingTimeInterval(1))
        let total = RepositoryRefreshTotal(accountID: parent.id, completedAt: date, cohortKey: repo.id, count: 0, approximate: false)
        let state = SavedState(accounts: [parent], repositories: [repo], repositoryTotals: [total], repositorySort: .name)
        try storage.save(state)
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, [parent])
        XCTAssertEqual(loaded.repositories, [repo])
        XCTAssertEqual(loaded.repositoryTotals, [total])
        XCTAssertEqual(loaded.repositorySort, .name)
        XCTAssertEqual(try sql("SELECT metric,count FROM samples"), [["followers", "77"]])
        XCTAssertEqual(try sql("SELECT metric,count FROM repository_samples"), [["stars", "0"]])
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
    }

    func testDeselectionReactivationAndStableIDRenamePreserveHistoricalSampleRows() throws {
        let parent = account()
        var repo = repository(parent)
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        let originalRows = try sql("SELECT id,repository_id,measured_at,count,metric FROM repository_samples")
        repo.enabled = false
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        XCTAssertFalse(try storage.load().repositories[0].enabled)
        XCTAssertEqual(try sql("SELECT id,repository_id,measured_at,count,metric FROM repository_samples"), originalRows)
        repo.enabled = true; repo.name = "renamed"; repo.url = "https://github.com/example/renamed"
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        XCTAssertEqual(try storage.load().repositories, [repo])
        XCTAssertEqual(try sql("SELECT id,repository_id,measured_at,count,metric FROM repository_samples"), originalRows)
        var replacement = repo; replacement.githubID = "43"
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], repositories: [replacement])))
        XCTAssertEqual(try storage.load().repositories, [repo])
    }

    func testRepositorySamplesAppendAndPruneWithoutRewritingOverlappingHistory() throws {
        let parent = account()
        var repo = repository(parent)
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        let first = try sql("SELECT id FROM repository_samples ORDER BY id")
        repo.samples.append(AudienceSample(date: date.addingTimeInterval(1), count: 1, metric: .stars, approximate: false))
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        let second = try sql("SELECT id FROM repository_samples ORDER BY id")
        XCTAssertEqual(Array(second.prefix(1)), first)
        repo.samples.removeFirst()
        repo.samples.append(AudienceSample(date: date.addingTimeInterval(2), count: 2, metric: .stars, approximate: false))
        try storage.save(SavedState(accounts: [parent], repositories: [repo]))
        let third = try sql("SELECT id FROM repository_samples ORDER BY id")
        XCTAssertEqual(third.first, second.last)
        XCTAssertEqual(try storage.load().repositories[0].samples, repo.samples)
    }

    func testVersionTwoMigrationAddsEmptyRepositoryStateWithoutChangingAccountOrRefreshRows() throws {
        var parent = account()
        parent.samples = [AudienceSample(date: date, count: 12, metric: .followers, approximate: false)]
        let total = RefreshTotal(completedAt: date, cohortKey: parent.id, count: 12)
        try storage.save(SavedState(accounts: [parent], refreshInterval: 3600, language: .spanish), refreshTotal: total)
        try retireRepositorySchema(version: 2)
        let accountRows = try sql("SELECT * FROM accounts"), samples = try sql("SELECT * FROM samples"), settings = try sql("SELECT * FROM settings")
        let restored = try storage.load()
        XCTAssertEqual(restored.accounts, [parent])
        XCTAssertEqual(restored.language, .spanish)
        XCTAssertEqual(restored.refreshInterval, 3600)
        XCTAssertTrue(restored.repositories.isEmpty)
        XCTAssertTrue(restored.repositoryTotals.isEmpty)
        XCTAssertEqual(restored.repositorySort, .stars)
        XCTAssertEqual(try storage.loadRefreshTotals(), [total])
        XCTAssertEqual(try sql("SELECT * FROM accounts"), accountRows)
        XCTAssertEqual(try sql("SELECT * FROM samples"), samples)
        XCTAssertEqual(try sql("SELECT * FROM settings"), settings)
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
    }

    func testFailedVersionTwoMigrationRollsBackAllAdditionsAndPreservesExistingRows() throws {
        let parent = account()
        try storage.save(SavedState(accounts: [parent]))
        try retireRepositorySchema(version: 2)
        _ = try sql("CREATE TABLE tracked_repositories(incompatible TEXT)")
        let original = try sql("SELECT * FROM accounts")
        XCTAssertThrowsError(try storage.load())
        XCTAssertEqual(try sql("PRAGMA user_version"), [["2"]])
        XCTAssertEqual(try sql("SELECT * FROM accounts"), original)
        XCTAssertEqual(try sql("SELECT name FROM pragma_table_info('tracked_repositories')"), [["incompatible"]])
        XCTAssertEqual(try sql("SELECT count(*) FROM sqlite_master WHERE name='repository_settings'"), [["0"]])
    }

    func testRemovingParentCascadesRepositoryHistoryAndTotalsOnlyForThatAccount() throws {
        let parent = account(), other = account("another")
        let repo = repository(parent)
        let total = RepositoryRefreshTotal(accountID: parent.id, completedAt: date, cohortKey: repo.id, count: 0, approximate: false)
        try storage.save(SavedState(accounts: [parent, other], repositories: [repo], repositoryTotals: [total]))
        try storage.save(SavedState(accounts: [other]))
        XCTAssertEqual(try storage.load().accounts, [other])
        XCTAssertEqual(try sql("SELECT count(*) FROM tracked_repositories"), [["0"]])
        XCTAssertEqual(try sql("SELECT count(*) FROM repository_samples"), [["0"]])
        XCTAssertEqual(try sql("SELECT count(*) FROM repository_refresh_totals"), [["0"]])
        XCTAssertEqual(try sql("PRAGMA foreign_key_check"), [])
    }

    func testRepositoryFailureRollsBackAccountSettingsAndRepositoryHistoryTogether() throws {
        let parent = account(), repo = repository(parent)
        let original = SavedState(accounts: [parent], repositories: [repo])
        try storage.save(original)
        _ = try sql("CREATE TRIGGER fail_repository_sample BEFORE INSERT ON repository_samples BEGIN SELECT RAISE(ABORT,'controlled test failure'); END")
        var modified = original
        modified.accounts[0].label = "Must roll back"
        modified.repositorySort = .change
        modified.repositories[0].samples.append(AudienceSample(date: date.addingTimeInterval(1), count: 1, metric: .stars, approximate: false))
        XCTAssertThrowsError(try storage.save(modified))
        let restored = try storage.load()
        XCTAssertEqual(restored.accounts, original.accounts)
        XCTAssertEqual(restored.repositories, original.repositories)
        XCTAssertEqual(restored.repositorySort, .stars)
    }

    func testInvalidRepositoryIdentityParentAndMetricNeverReplaceGoodState() throws {
        let parent = account(), repo = repository(parent)
        let original = SavedState(accounts: [parent], repositories: [repo])
        try storage.save(original)
        var duplicate = repo; duplicate.id = UUID().uuidString.lowercased()
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], repositories: [repo, duplicate])))
        duplicate.name = "other"; duplicate.url = "https://github.com/example/other"
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], repositories: [repo, duplicate])))
        var wrongMetric = repo; wrongMetric.samples[0].metric = .followers
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], repositories: [wrongMetric])))
        var orphan = repo; orphan.accountID = UUID().uuidString.lowercased()
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], repositories: [orphan])))
        var follower = parent; follower.samples = repo.samples
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [follower])))
        XCTAssertEqual(try storage.load().repositories, [repo])
        XCTAssertThrowsError(try sql("INSERT INTO samples(account_id,measured_at,count,metric) VALUES('\(parent.id)',0,1,'stars')"))
    }

    func testSummaryBaselinesPersistExactZeroAndFailuresAndRejectMoreThanTwoPerAccount() throws {
        let parent = account(), repo = repository(parent)
        let first = RepositoryRefreshTotal(accountID: parent.id, completedAt: date, cohortKey: repo.id, count: 0, approximate: false)
        let failure = RepositoryRefreshTotal(accountID: parent.id, completedAt: date.addingTimeInterval(1), cohortKey: repo.id, count: nil, approximate: nil)
        var state = SavedState(accounts: [parent], repositories: [repo], repositoryTotals: [first, failure])
        try storage.save(state); try storage.save(state)
        XCTAssertEqual(try storage.load().repositoryTotals, [first, failure])
        var recovery = first; recovery.id = UUID().uuidString.lowercased(); recovery.completedAt = date.addingTimeInterval(2)
        state.repositoryTotals.append(recovery)
        XCTAssertThrowsError(try storage.save(state))
        state.repositoryTotals = [failure, recovery]
        try storage.save(state)
        XCTAssertEqual(try storage.load().repositoryTotals, [failure, recovery])
    }

    private func retireRepositorySchema(version: Int) throws {
        _ = try sql("DROP TABLE latest_post_cache; DROP TABLE repository_samples; DROP TABLE tracked_repositories; DROP TABLE repository_refresh_totals; DROP TABLE repository_settings; PRAGMA user_version=\(version)")
    }
    @discardableResult private func sql(_ text: String) throws -> [[String?]] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(storage.databaseURL.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw NSError(domain: "RepositoryTestSQLite", code: 1)
        }
        defer { sqlite3_close(database) }
        var failure: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(database, text, nil, nil, &failure)
        defer { sqlite3_free(failure) }
        guard code == SQLITE_OK else { throw NSError(domain: "RepositoryTestSQLite", code: Int(code)) }
        // sqlite3_exec already executes the statement. Only SELECT/PRAGMA reads
        // are repeated to collect their rows; mutations run exactly once.
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("SELECT")
                || text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PRAGMA ") && !text.contains("=") else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, text, -1, &statement, nil) == SQLITE_OK else { throw NSError(domain: "RepositoryTestSQLite", code: 2) }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_text(statement, column).map { String(cString: $0) }
            })
        }
        return rows
    }
}
