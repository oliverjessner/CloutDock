import Darwin
import CSQLite
import Foundation
import XCTest
@testable import CloutDock

final class AppStorePersistenceTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func overrideEnvironment(_ values: [String: String]) {
        let old = values.keys.reduce(into: [String: String]()) { result, key in
            if let value = getenv(key) { result[key] = String(cString: value) }
        }
        for (key, value) in values { setenv(key, value, 1) }
        addTeardownBlock {
            for key in values.keys {
                if let value = old[key] { setenv(key, value, 1) }
                else { unsetenv(key) }
            }
        }
    }

    private func nodeExecutable() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
            "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for the local fetch integration test")
        }
        return node
    }

    private func executeSQL(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(database) }
        guard opened == SQLITE_OK else { throw NSError(domain: "SQLiteTest", code: Int(opened)) }
        var detail: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(database, sql, nil, nil, &detail)
        defer { sqlite3_free(detail) }
        guard result == SQLITE_OK else {
            throw NSError(domain: "SQLiteTest", code: Int(result),
                          userInfo: [NSLocalizedDescriptionKey: detail.map { String(cString: $0) } ?? "SQL fixture failed"])
        }
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !predicate() && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(predicate(), "Timed out waiting for the local fixture")
    }

    @MainActor
    func testStaticEntriesPersistEditAndRemoveWithoutStartingAnEngine() async throws {
        let directory = try temporaryDirectory()
        overrideEnvironment(["CLOUTDOCK_NODE_PATH": "/does-not-exist/node", "CLOUTDOCK_ENGINE_PATH": "/does-not-exist/worker.cjs"])
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        var draft = AccountDraft()
        draft.platform = .manual; draft.label = "Newsletter"; draft.staticCount = "1000"
        try await store.save(draft)
        let original = try XCTUnwrap(store.accounts.first)
        XCTAssertEqual(store.total, 1000)
        XCTAssertEqual(original.latest?.source, "manual")
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(store.fetchableAccounts.isEmpty)
        store.requestRefresh()
        store.beginLogin(original)
        store.forgetSession(original)
        XCTAssertFalse(store.isBusy)
        XCTAssertNil(store.loginFlow)
        XCTAssertEqual(store.accounts.first?.samples.count, 1)

        var edit = AccountDraft(account: original)
        edit.label = "Mailing list"
        try await store.save(edit)
        XCTAssertEqual(store.accounts.first?.id, original.id)
        XCTAssertEqual(store.accounts.first?.samples, original.samples)
        edit.staticCount = "0"
        try await store.save(edit)
        XCTAssertEqual(store.total, 0)
        let storage = StatePersistence(directory: directory)
        let restored = try XCTUnwrap(storage.load().accounts.first)
        XCTAssertEqual(restored.label, "Mailing list")
        XCTAssertEqual(restored.samples.map(\.count), [1000, 0])
        XCTAssertFalse(restored.isStale(interval: 1800, now: Date.distantFuture))
        XCTAssertTrue(try storage.loadAttempts(accountID: restored.id).isEmpty,
                      "Manual edits are not fabricated fetches")
        store.setEnabled(restored.id, false)
        XCTAssertNil(store.total)
        store.setEnabled(restored.id, true)
        XCTAssertEqual(store.total, 0)
        store.remove(restored)
        try await waitFor { !store.isRemovingSession }
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertTrue(try storage.load().accounts.isEmpty)
    }

    @MainActor
    func testEveryCompletedFetchCommitsBeforeNextAccountAndRetainsEqualAndFailedObservations() async throws {
        let directory = try temporaryDirectory()
        let node = try nodeExecutable()
        let script = directory.appendingPathComponent("fixture.cjs")
        try #"""
        const fs = require('node:fs');
        require('node:readline').createInterface({input:process.stdin}).once('line', line => {
          const {account} = JSON.parse(line);
          const finish = count => {
            const value = {type:'result',accountId:account.id,count,metric:'followers',
              approximate:count === null ? null : false,status:count === null ? 'blocked' : 'available',
              reason:count === null ? 'blocked' : null,source:count === null ? null : 'fixture',fetchedAt:new Date().toISOString()};
            process.stdout.write(JSON.stringify(value)+'\n', () => process.exit(0));
          };
          if (account.url.endsWith('/first')) finish(12);
          else {
            fs.writeFileSync(__dirname+'/second-started','ready');
            const timer = setInterval(() => {
              if (fs.existsSync(__dirname+'/release')) { clearInterval(timer); finish(null); }
            },10);
          }
        });
        """#.write(to: script, atomically: true, encoding: .utf8)
        overrideEnvironment(["CLOUTDOCK_NODE_PATH": node, "CLOUTDOCK_ENGINE_PATH": script.path])
        let storage = StatePersistence(directory: directory)
        let earlier = Date().addingTimeInterval(-600)
        var first = SocialAccount(platform: .github, url: "https://github.com/first")
        var second = SocialAccount(platform: .github, url: "https://github.com/second")
        first.record(FetchedAudience(count: 12, metric: .followers, approximate: false, status: .available,
            reason: nil, date: earlier, source: "fixture"), attemptedAt: earlier)
        second.record(FetchedAudience(count: 7, metric: .followers, approximate: false, status: .available,
            reason: nil, date: earlier, source: "fixture"), attemptedAt: earlier)
        try storage.save(SavedState(accounts: [first, second], refreshInterval: 1800))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.requestRefresh()
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("second-started").path) }
        XCTAssertTrue(store.isRefreshing)
        let intermediate = try storage.load()
        XCTAssertEqual(intermediate.accounts[0].samples.count, 2,
                       "The first fetch must already be durable while the second worker is still waiting")
        let firstAttempt = try XCTUnwrap(storage.loadAttempts(accountID: first.id).last)
        XCTAssertEqual(firstAttempt.count, 12)
        XCTAssertEqual(firstAttempt.interval, 1800)
        XCTAssertEqual(firstAttempt.status, .available)
        XCTAssertTrue(try storage.loadAttempts(accountID: second.id).isEmpty)
        // The second operation has already begun under the old schedule. A
        // preference change applies to subsequent operations, not its history.
        store.setInterval(3600)
        XCTAssertEqual(store.refreshInterval, 3600)
        try Data().write(to: directory.appendingPathComponent("release"))
        try await waitFor { !store.isRefreshing }
        let failed = try XCTUnwrap(storage.loadAttempts(accountID: second.id).last)
        XCTAssertNil(failed.count)
        XCTAssertNil(failed.measuredAt)
        XCTAssertEqual(failed.status, .blocked)
        XCTAssertEqual(failed.interval, 1800,
                       "An in-flight fetch must retain the interval captured before awaiting its worker")
        XCTAssertEqual(try storage.load().accounts[1].samples, second.samples,
                       "A failure must retain the old successful sample without inventing a new one")

        store.requestRefresh()
        try await waitFor { !store.isRefreshing }
        let repeated = try storage.loadAttempts(accountID: first.id)
        XCTAssertEqual(repeated.map(\.count), [12, 12])
        XCTAssertEqual(repeated.map(\.interval), [1800, 3600])
        XCTAssertEqual(Set(repeated.map(\.id)).count, 2)
        XCTAssertEqual(try storage.loadAttempts(accountID: second.id).count, 2)
        XCTAssertEqual(try storage.loadAttempts(accountID: second.id).map(\.interval), [1800, 3600])
    }

    @MainActor
    func testFailedFetchTransactionRollsBackVisibleStateAndKeepsDurableSchedule() async throws {
        let directory = try temporaryDirectory()
        let node = try nodeExecutable()
        let script = directory.appendingPathComponent("paused-fetch.cjs")
        try #"""
        const fs = require('node:fs');
        require('node:readline').createInterface({input:process.stdin}).once('line', line => {
          const {account} = JSON.parse(line);
          fs.writeFileSync(__dirname+'/worker-started','ready');
          const timer = setInterval(() => {
            if (!fs.existsSync(__dirname+'/release')) return;
            clearInterval(timer);
            process.stdout.write(JSON.stringify({type:'result',accountId:account.id,count:99,
              metric:'followers',approximate:false,status:'available',reason:null,source:'fixture',
              fetchedAt:new Date().toISOString()})+'\n', () => process.exit(0));
          },10);
        });
        """#.write(to: script, atomically: true, encoding: .utf8)
        overrideEnvironment(["CLOUTDOCK_NODE_PATH": node, "CLOUTDOCK_ENGINE_PATH": script.path])
        let storage = StatePersistence(directory: directory)
        let earlier = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 600)
        var original = SocialAccount(platform: .github, url: "https://github.com/example")
        original.record(FetchedAudience(count: 7, metric: .followers, approximate: false,
            status: .available, reason: nil, date: earlier, source: "fixture"), attemptedAt: earlier)
        try storage.save(SavedState(accounts: [original], refreshInterval: 1800,
                                    lastRefreshFinishedAt: earlier))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let previousFinishedAt = store.lastRefreshFinishedAt
        let previousNextAt = store.nextRefreshAt
        store.requestRefresh()
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("worker-started").path) }
        XCTAssertTrue(store.isRefreshing)
        // Fail the attempt INSERT after the account/sample writes within the
        // same real SQLite transaction. The successful worker is still paused.
        try executeSQL("""
            CREATE TRIGGER reject_fetch_commit BEFORE INSERT ON fetch_attempts
            BEGIN SELECT RAISE(ABORT, 'controlled write failure'); END
            """, at: storage.databaseURL)
        try Data().write(to: directory.appendingPathComponent("release"))
        try await waitFor { !store.isRefreshing }

        XCTAssertEqual(store.accounts, [original],
                       "The unsaved count/status must not replace the previously durable account")
        XCTAssertEqual(store.total, 7)
        XCTAssertNotNil(store.storageIssue)
        XCTAssertEqual(store.lastRefreshFinishedAt, previousFinishedAt)
        XCTAssertEqual(store.nextRefreshAt, previousNextAt,
                       "A failed commit must not postpone automatic refresh as if the operation were saved")
        let durable = try storage.load()
        XCTAssertEqual(durable.accounts, [original])
        XCTAssertEqual(durable.lastRefreshFinishedAt, previousFinishedAt)
        XCTAssertTrue(try storage.loadAttempts(accountID: original.id).isEmpty)

        // Shutdown performs another settings save. It must not publish the
        // failed refresh's completion time or its rolled-back observation.
        store.shutdown()
        XCTAssertEqual(try storage.load().accounts, [original])
        XCTAssertEqual(try storage.load().lastRefreshFinishedAt, previousFinishedAt)
        XCTAssertTrue(try storage.loadAttempts(accountID: original.id).isEmpty)
    }

    @MainActor
    func testTotalTrendUsesCompletedDurableRefreshesAndDoesNotSkipFailedPreviousFetch() async throws {
        let directory = try temporaryDirectory()
        let script = directory.appendingPathComponent("trend-fixture.cjs")
        try #"""
        const fs = require('node:fs');
        require('node:readline').createInterface({input:process.stdin}).once('line', line => {
          const {account} = JSON.parse(line);
          const input = fs.readFileSync(__dirname+'/count','utf8').trim();
          const count = input === 'missing' ? null : Number(input);
          process.stdout.write(JSON.stringify({type:'result',accountId:account.id,count,metric:'followers',
            approximate:count === null ? null : false,status:count === null ? 'extraction_error' : 'available',
            reason:count === null ? 'network_or_parser_error' : null,source:'fixture',fetchedAt:new Date().toISOString()})+'\n',
            () => process.exit(0));
        });
        """#.write(to: script, atomically: true, encoding: .utf8)
        overrideEnvironment(["CLOUTDOCK_NODE_PATH": try nodeExecutable(), "CLOUTDOCK_ENGINE_PATH": script.path])
        let storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        try storage.save(SavedState(accounts: [account], refreshInterval: 1800))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }

        let observations: [(String, TotalTrend?)] = [
            ("10", nil), ("12", .up), ("8", .down), ("8", .unchanged),
            ("missing", nil), ("9", nil), ("10", .up)
        ]
        for (value, expected) in observations {
            try value.write(to: directory.appendingPathComponent("count"), atomically: true, encoding: .utf8)
            store.requestRefresh()
            XCTAssertNil(store.totalTrend, "Do not compare partial totals during a refresh")
            try await waitFor { !store.isRefreshing }
            XCTAssertNil(store.storageIssue)
            XCTAssertEqual(store.totalTrend, expected, value)
            XCTAssertEqual(try storage.loadRefreshTotals(), store.refreshTotals)
            let restored = AppStore(supportDirectory: directory)
            XCTAssertEqual(restored.totalTrend, expected, "The comparison must survive a restart")
            if value == "missing" {
                XCTAssertEqual(store.total, 8, "Failure retains the previous successful value")
                XCTAssertNil(store.refreshTotals.last?.count)
            }
        }
        XCTAssertEqual(try storage.loadAttempts(accountID: account.id).count, observations.count)
        XCTAssertEqual(try storage.loadRefreshTotals().map(\.count), [9, 10])
        XCTAssertTrue(store.menuBarTitle.hasSuffix(" ↑"))
    }
}
