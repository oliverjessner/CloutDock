import Darwin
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
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
            "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for the local fetch integration test")
        }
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
        try Data().write(to: directory.appendingPathComponent("release"))
        try await waitFor { !store.isRefreshing }
        let failed = try XCTUnwrap(storage.loadAttempts(accountID: second.id).last)
        XCTAssertNil(failed.count)
        XCTAssertNil(failed.measuredAt)
        XCTAssertEqual(failed.status, .blocked)
        XCTAssertEqual(try storage.load().accounts[1].samples, second.samples,
                       "A failure must retain the old successful sample without inventing a new one")

        store.requestRefresh()
        try await waitFor { !store.isRefreshing }
        let repeated = try storage.loadAttempts(accountID: first.id)
        XCTAssertEqual(repeated.map(\.count), [12, 12])
        XCTAssertEqual(Set(repeated.map(\.id)).count, 2)
        XCTAssertEqual(try storage.loadAttempts(accountID: second.id).count, 2)
    }
}
