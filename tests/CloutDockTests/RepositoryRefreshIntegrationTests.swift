import Darwin
import Foundation
import XCTest
@testable import CloutDock

/// Runs the native scheduler, NDJSON bridge and real SQLite persistence against
/// a local fixture worker. No GitHub request, browser or user data is involved.
final class RepositoryRefreshIntegrationTests: XCTestCase {
    private struct Event: Decodable {
        var operation: String
        var id: String?
        var url: String?
        var overlap: Bool?
    }

    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockRepositories-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
            "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for the native repository integration tests")
        }
        let script = directory.appendingPathComponent("fixture.cjs")
        try #"""
        const fs = require('node:fs');
        const lock = __dirname + '/active-worker';
        let finished = false;
        const finish = (value, code = 0) => {
          if (finished) return;
          finished = true;
          process.stdout.write(value ? JSON.stringify(value) + '\n' : '', () => {
            try { fs.unlinkSync(lock); } catch {}
            process.exit(code);
          });
        };
        process.on('SIGTERM', () => finish());
        require('node:readline').createInterface({input:process.stdin}).once('line', line => {
          const request = JSON.parse(line), operation = process.argv[2];
          const entity = request.repository || request.account;
          try { fs.closeSync(fs.openSync(lock, 'wx')); }
          catch {
            fs.appendFileSync(__dirname + '/events', JSON.stringify({operation,overlap:true}) + '\n');
            return finish({type:'error',code:'operation_failed'}, 1);
          }
          fs.appendFileSync(__dirname + '/events', JSON.stringify({operation,id:entity.id,url:entity.url}) + '\n');
          const config = JSON.parse(fs.readFileSync(__dirname + '/behavior.json', 'utf8'));
          const complete = () => {
            if (operation === 'logout') return finish({type:'logout_complete',accountId:entity.id});
            if (operation === 'discover_repositories') {
              if (config.discoveryError) return finish({type:'error',code:config.discoveryError,message:'untrusted fixture detail'}, 1);
              return finish({type:'repositories',accountId:entity.id,repositories:config.discovered || []});
            }
            const name = entity.url.split('/').pop();
            const settings = operation === 'fetch_repository' ? (config.repositories || {})[name] || {} : (config.accounts || {})[entity.id] || {};
            if (settings.errorCode) return finish({type:'error',code:settings.errorCode,message:'untrusted fixture detail'}, 1);
            const repository = operation === 'fetch_repository';
            const count = Object.hasOwn(settings, 'count') ? settings.count : 20;
            finish({type:repository ? 'repository_result' : 'result',
              ...(repository ? {repositoryId:entity.id,accountId:entity.accountId} : {accountId:entity.id}),
              count,metric:settings.metric || (repository ? 'stars' : 'followers'),
              approximate:count === null ? null : false,status:count === null ? 'unavailable' : 'available',
              reason:count === null ? 'not_exposed' : null,source:'local-fixture',fetchedAt:new Date().toISOString()});
          };
          if (config.pauseOperation === operation) {
            const timer = setInterval(() => {
              if (!fs.existsSync(__dirname + '/release')) return;
              clearInterval(timer); complete();
            }, 10);
          } else setTimeout(complete, 15);
        });
        """#.write(to: script, atomically: true, encoding: .utf8)
        let overrides = ["CLOUTDOCK_NODE_PATH": node, "CLOUTDOCK_ENGINE_PATH": script.path]
        let old = overrides.keys.reduce(into: [String: String]()) { values, key in
            if let value = getenv(key) { values[key] = String(cString: value) }
        }
        for (key, value) in overrides { setenv(key, value, 1) }
        addTeardownBlock {
            for key in overrides.keys {
                if let value = old[key] { setenv(key, value, 1) }
                else { unsetenv(key) }
            }
        }
        try configure([:], in: directory)
        return directory
    }

    private func configure(_ values: [String: Any], in directory: URL) throws {
        try JSONSerialization.data(withJSONObject: values).write(to: directory.appendingPathComponent("behavior.json"))
    }

    private func events(in directory: URL) throws -> [Event] {
        let file = directory.appendingPathComponent("events")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Data(contentsOf: file).split(separator: 0x0A).map { try JSONDecoder().decode(Event.self, from: Data($0)) }
    }

    private func repository(_ account: SocialAccount, name: String, githubID: String,
                            enabled: Bool = true, count: Int? = nil) -> GitHubRepository {
        let owner = URL(string: account.url)!.lastPathComponent
        var repository = GitHubRepository(accountID: account.id, githubID: githubID, owner: owner,
            name: name, url: "https://github.com/\(owner)/\(name)", enabled: enabled)
        if let count {
            let date = Date().addingTimeInterval(-90)
            repository.record(FetchedAudience(count: count, metric: .stars, approximate: false,
                status: .available, reason: nil, date: date, source: "fixture-history"), attemptedAt: date)
        }
        return repository
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !predicate() && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(predicate(), "Timed out waiting for the local repository worker")
    }

    @MainActor
    func testGlobalAccountAndRepositoryRefreshesShareOneSerialWorkerAndIsolateFailures() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let first = SocialAccount(platform: .github, url: "https://github.com/example")
        let second = SocialAccount(platform: .github, url: "https://github.com/another")
        let instagram = SocialAccount(platform: .instagram, url: "https://www.instagram.com/example")
        var paused = SocialAccount(platform: .github, url: "https://github.com/paused"); paused.enabled = false
        var fixed = SocialAccount(platform: .manual, url: "", label: "Mailing list")
        fixed.record(FetchedAudience(count: 7, metric: .followers, approximate: false, status: .available,
            reason: nil, date: Date(), source: "manual"))
        let good = repository(first, name: "good", githubID: "101")
        let failing = repository(first, name: "failing", githubID: "102", count: 3)
        let inactive = repository(first, name: "inactive", githubID: "103", enabled: false)
        let other = repository(second, name: "other", githubID: "201")
        let pausedChild = repository(paused, name: "paused-child", githubID: "301", count: 50)
        try storage.save(SavedState(accounts: [first, second, instagram, paused, fixed], repositories: [good, failing, inactive, other, pausedChild]))
        try configure(["accounts": [first.id: ["count": 11], second.id: ["count": 13], instagram.id: ["count": 17]],
            "repositories": ["good": ["count": 7], "failing": ["errorCode": "operation_failed"], "other": ["count": 9]]], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.requestRefresh()
        store.requestRefresh()
        store.requestRefresh(account: first)
        store.requestRefresh(repository: good)
        try await waitFor { !store.isRefreshing }
        let global = try events(in: directory)
        XCTAssertEqual(global.count, 6)
        XCTAssertFalse(global.contains { $0.overlap == true })
        XCTAssertEqual(Set(global.filter { $0.operation == "fetch" }.compactMap(\.id)), Set([first.id, second.id, instagram.id]))
        XCTAssertEqual(Set(global.filter { $0.operation == "fetch_repository" }.compactMap(\.id)), Set([good.id, failing.id, other.id]))
        XCTAssertEqual(store.total, 48, "Repository stars must never enter the audience total")
        XCTAssertEqual(store.repositories.first(where: { $0.id == failing.id })?.latest?.count, 3)
        XCTAssertEqual(store.repositories.first(where: { $0.id == failing.id })?.lastStatus, .extractionError)
        XCTAssertEqual(store.repositories.first(where: { $0.id == other.id })?.latest?.count, 9)
        XCTAssertNil(try XCTUnwrap(store.repositoryTotals.last(where: { $0.accountID == first.id })).count)
        XCTAssertEqual(store.repositoryTotals.last(where: { $0.accountID == second.id })?.count, 9)
        XCTAssertEqual(try storage.load().repositories, store.repositories)
        let finished = store.lastRefreshFinishedAt, next = store.nextRefreshAt

        try Data().write(to: directory.appendingPathComponent("events"))
        store.requestRefresh(account: first)
        try await waitFor { !store.isRefreshing }
        let scoped = try events(in: directory)
        XCTAssertEqual(scoped.count, 3)
        XCTAssertEqual(Set(scoped.compactMap(\.id)), Set([first.id, good.id, failing.id]))
        XCTAssertEqual(store.lastRefreshFinishedAt, finished)
        XCTAssertEqual(store.nextRefreshAt, next)

        try Data().write(to: directory.appendingPathComponent("events"))
        store.requestRefresh(repository: good)
        try await waitFor { !store.isRefreshing }
        XCTAssertEqual(try events(in: directory).map(\.id), [good.id])
        XCTAssertEqual(store.total, 48)
        XCTAssertNil(store.repositorySummary(for: first.id).preciseChange)
        XCTAssertEqual(store.lastRefreshFinishedAt, finished)
        XCTAssertNil(store.storageIssue)
    }

    @MainActor
    func testDiscoverySelectionRenameReactivationAndFirstMeasurementPersistWithoutSeedingAPICounts() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        let renamed = repository(account, name: "old-name", githubID: "101", count: 5)
        let reactivated = repository(account, name: "reactivated", githubID: "202", enabled: false, count: 8)
        let absent = repository(account, name: "absent", githubID: "303", count: 3)
        try storage.save(SavedState(accounts: [account], repositories: [renamed, reactivated, absent]))
        let discovered: [[String: Any]] = [
            ["githubID": "101", "owner": "example", "name": "renamed", "url": "https://github.com/example/renamed", "stars": 9999, "fork": false, "archived": false],
            ["githubID": "202", "owner": "example", "name": "reactivated", "url": "https://github.com/example/reactivated", "stars": 8888, "fork": false, "archived": false],
            ["githubID": "404", "owner": "example", "name": "fresh", "url": "https://github.com/example/fresh", "stars": 7777, "fork": false, "archived": false],
        ]
        try configure(["discovered": discovered,
            "repositories": ["renamed": ["count": 6], "reactivated": ["count": 9], "fresh": ["count": 1]]], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(account)
        XCTAssertEqual(store.accountDetailID, account.id)
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty, "Opening details must use local data only")
        store.beginRepositoryDiscovery(account)
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertEqual(store.repositoryDiscovery?.initialSelectedIDs, Set(["101", "303"]))
        XCTAssertEqual(store.repositoryDiscovery?.repositories.count, 4, "Missing public entries must remain explicit selection options")
        XCTAssertEqual(try storage.load().repositories, [renamed, reactivated, absent], "Discovery must not save selection or API star metadata")
        try store.saveRepositorySelection(accountID: account.id, selectedIDs: ["101", "202", "303", "404"])
        XCTAssertTrue(store.isRefreshing)
        try await waitFor { !store.isRefreshing }
        let selected = store.repositories(for: account.id, activeOnly: false)
        let updated = try XCTUnwrap(selected.first(where: { $0.githubID == "101" }))
        let fresh = try XCTUnwrap(selected.first(where: { $0.githubID == "404" }))
        XCTAssertEqual(updated.id, renamed.id)
        XCTAssertEqual(updated.url, "https://github.com/example/renamed")
        XCTAssertEqual(updated.samples.map(\.count), [5, 6])
        XCTAssertEqual(selected.first(where: { $0.githubID == "202" })?.samples.map(\.count), [8, 9])
        XCTAssertEqual(fresh.samples.map(\.count), [1], "Only the regular worker builds measurement history")
        XCTAssertEqual(Set(selected.map(\.id)).count, 4)
        let measured = try events(in: directory).filter { $0.operation == "fetch_repository" }
        XCTAssertEqual(Set(measured.compactMap(\.id)), Set([renamed.id, reactivated.id, fresh.id]))
        XCTAssertFalse(try events(in: directory).contains { $0.operation == "fetch" })
        XCTAssertNil(store.repositorySummary(for: account.id).preciseChange)

        store.deactivateRepository(fresh)
        store.requestRefresh(repository: fresh)
        XCTAssertFalse(store.isRefreshing, "An inactive repository cannot be refreshed through a stale row value")
        XCTAssertEqual(store.repositories.first(where: { $0.id == fresh.id })?.samples.map(\.count), [1])
        store.beginRepositoryDiscovery(account)
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertFalse(store.repositoryDiscovery?.initialSelectedIDs.contains("404") ?? true)
        try store.saveRepositorySelection(accountID: account.id, selectedIDs: ["101", "202", "303", "404"])
        try await waitFor { !store.isRefreshing }
        XCTAssertEqual(store.repositories.first(where: { $0.id == fresh.id })?.samples.map(\.count), [1, 1])
        store.setRepositorySort(.name)
        let restored = AppStore(supportDirectory: directory)
        XCTAssertEqual(restored.repositorySort, .name)
        XCTAssertEqual(restored.repositories, store.repositories)
        XCTAssertEqual(restored.repositoryCount(for: account.id), 4)
        XCTAssertNil(store.storageIssue)
    }

    @MainActor
    func testDiscoveryRateLimitsAndCancellationReleaseTheSharedWorkerWithoutChangingTracking() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        let tracked = repository(account, name: "tracked", githubID: "101", count: 7)
        try storage.save(SavedState(accounts: [account], repositories: [tracked]))
        try configure(["discoveryError": "github_rate_limited"], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.beginRepositoryDiscovery(account)
        store.requestRefresh()
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertEqual(store.repositoryDiscovery?.errorCode, "github_rate_limited")
        XCTAssertNotNil(store.repositoryDiscovery?.errorDescription)
        XCTAssertThrowsError(try store.saveRepositorySelection(accountID: account.id, selectedIDs: []))
        XCTAssertEqual(try storage.load().repositories, [tracked])
        XCTAssertEqual(try events(in: directory).map(\.operation), ["discover_repositories"])
        store.cancelRepositoryDiscovery()
        try configure(["pauseOperation": "discover_repositories"], in: directory)
        store.beginRepositoryDiscovery(account)
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        store.cancelRepositoryDiscovery()
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertNil(store.repositoryDiscovery)
        try configure(["repositories": ["tracked": ["count": 8]]], in: directory)
        store.requestRefresh(repository: tracked)
        try await waitFor { !store.isRefreshing }
        XCTAssertEqual(store.repositories.first?.latest?.count, 8)
        XCTAssertEqual(store.repositories.first?.samples.map(\.count), [7, 8])
        XCTAssertFalse(try events(in: directory).contains { $0.overlap == true })
        XCTAssertNil(store.storageIssue)
    }

    @MainActor
    func testMissingAndWrongRepositoryMetricsRetainTheLastValidStars() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        let tracked = repository(account, name: "tracked", githubID: "101", count: 7)
        try storage.save(SavedState(accounts: [account], repositories: [tracked]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let failures: [[String: Any]] = [["count": NSNull()], ["count": 999, "metric": "followers"]]
        for settings in failures {
            try configure(["repositories": ["tracked": settings]], in: directory)
            store.requestRefresh(repository: tracked)
            try await waitFor { !store.isRefreshing }
            XCTAssertEqual(store.repositories.first?.latest?.count, 7)
            XCTAssertEqual(store.repositories.first?.samples.count, 1)
            XCTAssertFalse(store.repositories.first?.lastAttemptProducedCount ?? true)
            XCTAssertEqual(try storage.load().repositories, store.repositories)
        }
        XCTAssertNil(store.total, "A star failure must not create an account audience sample")
    }

    @MainActor
    func testDiscoveryAcceptsItsBoundedRepositoryArrayBeyondTheSmallResultLineLimit() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .github, url: "https://github.com/example")
        try storage.save(SavedState(accounts: [account]))
        let candidates: [[String: Any]] = (1...400).map { index in
            let name = "repository-" + String(repeating: "name", count: 16) + "-\(index)"
            return ["githubID": String(1000 + index), "owner": "example", "name": name,
                "url": "https://github.com/example/\(name)", "stars": index, "fork": false, "archived": false]
        }
        let response = try JSONSerialization.data(withJSONObject: ["type": "repositories", "accountId": account.id, "repositories": candidates])
        XCTAssertGreaterThan(response.count, 65_536)
        XCTAssertLessThan(response.count, 1_048_576)
        try configure(["discovered": candidates], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.beginRepositoryDiscovery(account)
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertNil(store.repositoryDiscovery?.errorCode)
        XCTAssertEqual(store.repositoryDiscovery?.repositories.count, 400)
        XCTAssertTrue(try storage.load().repositories.isEmpty, "Even a large discovery must wait for an explicit saved selection")
    }
}
