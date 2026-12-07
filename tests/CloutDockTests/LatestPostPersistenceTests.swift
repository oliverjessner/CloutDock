import CSQLite
import Foundation
import XCTest
@testable import CloutDock

final class LatestPostPersistenceTests: XCTestCase {
    private var directory: URL!
    private let date = Date(timeIntervalSince1970: 1_800_000_000.125)
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockPostTests-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }
    private var storage: StatePersistence { StatePersistence(directory: directory) }
    private func account() -> SocialAccount {
        var account = SocialAccount(platform: .x, url: "https://x.com/example")
        account.samples = [AudienceSample(date: date, count: 77, metric: .followers, approximate: false)]
        return account
    }
    private func post(_ id: String = "123") -> LatestPost {
        LatestPost(id: id, platform: .x, url: "https://x.com/example/status/\(id)", authorHandle: "example",
                   text: "A cached caption", publishedAt: date,
                   media: [LatestPostMedia(type: .image, url: "https://pbs.twimg.com/media/photo.jpg")], source: "embedded-json")
    }

    func testOnePostPerAccountRoundTripsAndNewSuccessReplacesThePreviousPayload() throws {
        let parent = account()
        var cached = CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)
        try storage.save(SavedState(accounts: [parent], latestPosts: [cached]))
        XCTAssertEqual(try storage.load().latestPosts, [cached])
        cached.post = post("124"); cached.checkedAt = date.addingTimeInterval(60)
        try storage.save(SavedState(accounts: [parent], latestPosts: [cached]))
        XCTAssertEqual(try storage.load().latestPosts, [cached])
        XCTAssertEqual(try sql("SELECT count(*) FROM latest_post_cache"), [["1"]])
        XCTAssertEqual(try storage.load().accounts, [parent])
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
    }

    func testYouTubeTitleDescriptionExactDateAndSuppliedImageRoundTripWithoutChangingSubscriberHistory() throws {
        var parent = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        parent.samples = [AudienceSample(date: date, count: 77, metric: .subscribers, approximate: false)]
        let video = LatestPost(id: "AbCdEf_12-3", platform: .youtube,
            url: "https://www.youtube.com/watch?v=AbCdEf_12-3", title: "A supplied upload title",
            authorHandle: "@example", text: "The actual video description", publishedAt: date,
            media: [LatestPostMedia(type: .image, url: "https://i.ytimg.com/fixture-supplied-image.jpg")], source: "embedded-json")
        let cache = CachedLatestPost(accountID: parent.id, post: video, checkedAt: date.addingTimeInterval(60))
        try storage.save(SavedState(accounts: [parent], latestPosts: [cache]))
        let loaded = try storage.load()
        XCTAssertEqual(loaded.latestPosts, [cache])
        XCTAssertEqual(loaded.latestPosts.first?.post?.title, "A supplied upload title")
        XCTAssertEqual(loaded.latestPosts.first?.post?.text, "The actual video description")
        XCTAssertEqual(loaded.accounts, [parent])
        XCTAssertEqual(try sql("SELECT metric,count FROM samples"), [["subscribers", "77"]])
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]], "Optional JSON metadata does not require a database migration")
    }

    func testExistingYouTubeCachePayloadWithoutTitleLoadsWithoutInventingMetadata() throws {
        let parent = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        try storage.save(SavedState(accounts: [parent], latestPosts: [CachedLatestPost(accountID: parent.id, post: nil, checkedAt: date)]))
        let oldPayload = "{\"id\":\"AbCdEf_12-3\",\"platform\":\"youtube\",\"url\":\"https://www.youtube.com/watch?v=AbCdEf_12-3\",\"authorHandle\":\"@example\",\"text\":null,\"publishedAt\":null,\"media\":[],\"source\":\"link\"}"
        _ = try sql("UPDATE latest_post_cache SET post_json='\(oldPayload)'")
        let loaded = try storage.load()
        let cached = try XCTUnwrap(loaded.latestPosts.first)
        XCTAssertEqual(cached.checkedAt, date)
        XCTAssertEqual(cached.post?.id, "AbCdEf_12-3")
        XCTAssertNil(cached.post?.title)
        XCTAssertNil(cached.post?.text)
        XCTAssertNil(cached.post?.publishedAt)
        XCTAssertEqual(cached.post?.media, [])
        XCTAssertEqual(loaded.accounts, [parent])
        XCTAssertEqual(try sql("SELECT post_json FROM latest_post_cache"), [[oldPayload]], "Reading old cache metadata must not rewrite the payload")
    }

    func testSuccessfulEmptyCheckClearsThePostAndPersistsAFreshNegativeCache() throws {
        let parent = account()
        try storage.save(SavedState(accounts: [parent], latestPosts: [CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)]))
        let empty = CachedLatestPost(accountID: parent.id, post: nil, checkedAt: date.addingTimeInterval(900))
        try storage.save(SavedState(accounts: [parent], latestPosts: [empty]))
        let cached = try XCTUnwrap(storage.load().latestPosts.first)
        XCTAssertEqual(cached, empty)
        XCTAssertTrue(cached.isFresh(now: date.addingTimeInterval(901)))
        XCTAssertEqual(try sql("SELECT post_json IS NULL FROM latest_post_cache"), [["1"]])
    }

    func testInvalidReplacementCannotOverwriteTheLastSuccessfulPostOrFollowerState() throws {
        let parent = account(), cached = CachedLatestPost(accountID: account().id, post: nil, checkedAt: date)
        let previous = CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)
        try storage.save(SavedState(accounts: [parent], latestPosts: [previous]))
        let original = try Data(contentsOf: storage.databaseURL)
        var unsafe = post(); unsafe.url = "https://secret.example/post"
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], latestPosts: [CachedLatestPost(accountID: parent.id, post: unsafe, checkedAt: date.addingTimeInterval(1))])))
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], latestPosts: [cached])))
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), original)
        XCTAssertEqual(try storage.load().latestPosts, [previous])
        XCTAssertEqual(try storage.load().accounts, [parent])
    }

    func testDuplicateUnsupportedAndOrphanCachesAreRejectedBeforeWriting() throws {
        let parent = account(), cache = CachedLatestPost(accountID: account().id, post: nil, checkedAt: date)
        try storage.save(SavedState(accounts: [parent]))
        let valid = CachedLatestPost(accountID: parent.id, post: nil, checkedAt: date)
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], latestPosts: [valid, valid])))
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], latestPosts: [cache])))
        let github = SocialAccount(platform: .github, url: "https://github.com/example")
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [github], latestPosts: [CachedLatestPost(accountID: github.id, post: nil, checkedAt: date)])))
        XCTAssertEqual(try storage.load().accounts, [parent])
        XCTAssertTrue(try storage.load().latestPosts.isEmpty)
    }

    func testVersionThreeMigrationPreservesFollowerAndRepositoryRows() throws {
        let parent = account(), github = SocialAccount(platform: .github, url: "https://github.com/example")
        let repo = GitHubRepository(accountID: github.id, githubID: "42", owner: "example", name: "project",
            url: "https://github.com/example/project", createdAt: date,
            samples: [AudienceSample(date: date, count: 2, metric: .stars, approximate: false)])
        try storage.save(SavedState(accounts: [parent, github], repositories: [repo], repositorySort: .name))
        _ = try sql("DROP TABLE latest_post_cache; PRAGMA user_version=3")
        let accounts = try sql("SELECT * FROM accounts"), samples = try sql("SELECT * FROM samples"), repositories = try sql("SELECT * FROM tracked_repositories")
        let repositorySamples = try sql("SELECT * FROM repository_samples")
        let migrated = try storage.load()
        XCTAssertEqual(migrated.accounts, [parent, github])
        XCTAssertEqual(migrated.repositories, [repo])
        XCTAssertEqual(migrated.repositorySort, .name)
        XCTAssertTrue(migrated.latestPosts.isEmpty)
        XCTAssertEqual(try sql("PRAGMA user_version"), [["4"]])
        XCTAssertEqual(try sql("SELECT * FROM accounts"), accounts)
        XCTAssertEqual(try sql("SELECT * FROM samples"), samples)
        XCTAssertEqual(try sql("SELECT * FROM tracked_repositories"), repositories)
        XCTAssertEqual(try sql("SELECT * FROM repository_samples"), repositorySamples)
    }

    func testFailedVersionThreeMigrationRollsBackWithoutChangingAuthoritativeRows() throws {
        let parent = account()
        try storage.save(SavedState(accounts: [parent]))
        _ = try sql("DROP TABLE latest_post_cache; CREATE TABLE latest_post_cache(incompatible TEXT); PRAGMA user_version=3")
        let rows = try sql("SELECT * FROM accounts"), samples = try sql("SELECT * FROM samples")
        XCTAssertThrowsError(try storage.load())
        XCTAssertEqual(try sql("PRAGMA user_version"), [["3"]])
        XCTAssertEqual(try sql("SELECT * FROM accounts"), rows)
        XCTAssertEqual(try sql("SELECT * FROM samples"), samples)
        XCTAssertEqual(try sql("SELECT name FROM pragma_table_info('latest_post_cache')"), [["incompatible"]])
    }

    func testMalformedDerivedCacheDoesNotBlockOrModifyAuthoritativeAccountData() throws {
        var parent = account()
        let cache = CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)
        try storage.save(SavedState(accounts: [parent], latestPosts: [cache]))
        _ = try sql("UPDATE latest_post_cache SET post_json='{'")
        let invalidPayload = try sql("SELECT post_json FROM latest_post_cache")
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, [parent])
        XCTAssertTrue(loaded.latestPosts.isEmpty)
        XCTAssertEqual(try sql("SELECT post_json FROM latest_post_cache"), invalidPayload, "Reading must not repair or delete malformed cache rows")
        parent.label = "Follower settings still work"
        try storage.save(SavedState(accounts: [parent]))
        XCTAssertEqual(try storage.load().accounts, [parent])
        XCTAssertTrue(try storage.load().latestPosts.isEmpty)
    }

    func testCacheWriteFailureRollsBackAccountSettingsAndExistingCacheTogether() throws {
        var parent = account()
        let cache = CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)
        try storage.save(SavedState(accounts: [parent], latestPosts: [cache]))
        _ = try sql("CREATE TRIGGER fail_post_cache BEFORE INSERT ON latest_post_cache BEGIN SELECT RAISE(ABORT,'controlled test failure'); END")
        parent.label = "Must roll back"
        let replacement = CachedLatestPost(accountID: parent.id, post: post("124"), checkedAt: date.addingTimeInterval(1))
        XCTAssertThrowsError(try storage.save(SavedState(accounts: [parent], latestPosts: [replacement])))
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts[0].label, "")
        XCTAssertEqual(loaded.latestPosts, [cache])
    }

    func testDeletingAnAccountCascadesItsSingleCachedPost() throws {
        let parent = account()
        try storage.save(SavedState(accounts: [parent], latestPosts: [CachedLatestPost(accountID: parent.id, post: post(), checkedAt: date)]))
        try storage.save(SavedState())
        XCTAssertEqual(try sql("SELECT count(*) FROM latest_post_cache"), [["0"]])
        XCTAssertEqual(try sql("PRAGMA foreign_key_check"), [])
    }

    @discardableResult private func sql(_ text: String) throws -> [[String?]] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(storage.databaseURL.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw NSError(domain: "PostTestSQLite", code: 1)
        }
        defer { sqlite3_close(database) }
        let code = sqlite3_exec(database, text, nil, nil, nil)
        guard code == SQLITE_OK else { throw NSError(domain: "PostTestSQLite", code: Int(code)) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.hasPrefix("SELECT") || trimmed.hasPrefix("PRAGMA ") && !text.contains("=") else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, text, -1, &statement, nil) == SQLITE_OK else { throw NSError(domain: "PostTestSQLite", code: 2) }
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
