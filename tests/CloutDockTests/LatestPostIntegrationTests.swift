import AppKit
import Darwin
import Foundation
import XCTest
@testable import CloutDock

/// A real local NDJSON child and a temporary SQLite store exercise the native
/// scheduling/cache boundary without network access, browsers or user data.
final class LatestPostIntegrationTests: XCTestCase {
    private struct Event: Decodable {
        var operation: String
        var id: String?
        var overlap: Bool?
    }

    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockPosts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
            root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
            "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for native latest-post integration tests")
        }
        let script = directory.appendingPathComponent("fixture.cjs")
        try #"""
        const fs = require('node:fs');
        const lines = require('node:readline').createInterface({input:process.stdin});
        const lock = __dirname + '/active-worker';
        let request, config, finished = false;
        const operation = process.argv[2];
        const finish = (value, code = 0) => {
          if (finished) return;
          finished = true;
          try { fs.unlinkSync(lock); } catch {}
          process.stdout.write(value ? JSON.stringify(value) + '\n' : '', () => process.exit(code));
        };
        process.on('SIGTERM', () => finish());
        lines.on('line', line => {
          const value = JSON.parse(line);
          if (request) {
            if (value.action === 'confirm') finish({type:'login_complete',accountId:request.account.id});
            return;
          }
          request = value;
          const account = request.account || request.repository;
          try { fs.closeSync(fs.openSync(lock, 'wx')); }
          catch {
            fs.appendFileSync(__dirname + '/events', JSON.stringify({operation,overlap:true}) + '\n');
            return finish({type:'error',code:'operation_failed'}, 1);
          }
          fs.appendFileSync(__dirname + '/events', JSON.stringify({operation,id:account.id}) + '\n');
          config = JSON.parse(fs.readFileSync(__dirname + '/behavior.json', 'utf8'));
          const complete = () => {
            if (operation === 'logout') return finish({type:'logout_complete',accountId:account.id});
            if (operation === 'login') { process.stdout.write(JSON.stringify({type:'login_ready'}) + '\n'); return; }
            if (operation === 'discover_repositories') return finish({type:'repositories',accountId:account.id,repositories:[]});
            if (operation === 'fetch' || operation === 'fetch_repository') {
              const repository = operation === 'fetch_repository';
              return finish({type:repository ? 'repository_result' : 'result',
                ...(repository ? {repositoryId:account.id,accountId:account.accountId} : {accountId:account.id}),
                count:77,metric:repository ? 'stars' : 'followers',approximate:false,status:'available',
                fetchedAt:new Date().toISOString(),source:'fixture'});
            }
            const settings = (config.posts || {})[account.id] || {};
            if (settings.errorCode) return finish({type:'error',code:settings.errorCode,message:'UNTRUSTED secret diagnostic'}, 1);
            const post = Object.hasOwn(settings, 'post') ? settings.post : {
              id:'200',platform:account.platform,url:account.url + '/status/200',authorName:null,
              authorHandle:account.url.split('/').pop(),text:'New post',publishedAt:'2026-01-02T03:04:05.000Z',media:[],source:'link'
            };
            const response = {type:'latest_post',accountId:settings.accountId || account.id,
              post,fetchedAt:new Date().toISOString()};
            if (settings.omitPost) delete response.post;
            finish(response);
          };
          if (config.pauseOperation === operation || (config.pauseIDs || []).includes(account.id)) {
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

    private func post(_ account: SocialAccount, id: String = "100", text: String = "Cached post") throws -> LatestPost {
        let payload: [String: Any] = ["id": id, "platform": account.platform.rawValue,
            "url": account.url + "/status/" + id, "authorHandle": URL(string: account.url)!.lastPathComponent,
            "text": text, "publishedAt": "2026-01-01T00:00:00Z", "media": [], "source": "link"]
        return try JSONDecoder().decode(LatestPost.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func release(_ directory: URL) throws { try Data().write(to: directory.appendingPathComponent("release")) }

    @MainActor
    private func key(_ value: String = "r", modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: 0, windowNumber: 0, context: nil, characters: value,
            charactersIgnoringModifiers: value, isARepeat: false, keyCode: 15))
    }

    @MainActor
    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !predicate() && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(predicate(), "Timed out waiting for the local latest-post worker")
    }

    @MainActor
    func testFreshCacheIsImmediateAndForcedRefreshIsDeduplicatedAndPostOnly() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        var account = SocialAccount(platform: .x, url: "https://x.com/example")
        account.record(FetchedAudience(count: 12, metric: .followers, approximate: false,
            status: .available, reason: nil, date: Date(), source: "fixture"))
        let cache = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date())
        try storage.save(SavedState(accounts: [account], latestPosts: [cache]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(account)
        XCTAssertEqual(store.accountDetailID, account.id)
        XCTAssertEqual(store.latestPostState(for: account.id).cache, cache)
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty)
        try configure(["pauseOperation": "fetch_latest_post"], in: directory)
        store.refreshLatestPost(account)
        store.refreshLatestPost(account)
        store.openAccountDetail(account)
        XCTAssertTrue(store.latestPostState(for: account.id).isLoading)
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "100")
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        try release(directory)
        try await waitFor { !store.isFetchingLatestPost }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post"])
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "200")
        XCTAssertEqual(store.accounts, [account], "Post extraction must not append an audience sample")
        XCTAssertEqual(store.total, 12)
        XCTAssertTrue(store.refreshTotals.isEmpty)
        XCTAssertNil(store.lastRefreshFinishedAt)
        XCTAssertNil(store.nextRefreshAt)
        XCTAssertEqual(try storage.load().latestPosts, store.latestPosts)
        let restored = AppStore(supportDirectory: directory)
        restored.openAccountDetail(account)
        XCTAssertEqual(restored.latestPostState(for: account.id).post?.id, "200")
        XCTAssertFalse(restored.isBusy)
    }

    @MainActor
    func testSuccessfulEmptyIsCachedAndAnExpiredEntryRefreshesWithoutHidingMetrics() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let old = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date().addingTimeInterval(-901))
        try storage.save(SavedState(accounts: [account], latestPosts: [old]))
        try configure(["posts": [account.id: ["post": NSNull()]]], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(account)
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "100")
        XCTAssertTrue(store.latestPostState(for: account.id).isLoading)
        try await waitFor { !store.isFetchingLatestPost }
        let empty = try XCTUnwrap(store.latestPostState(for: account.id).cache)
        XCTAssertNil(empty.post)
        XCTAssertTrue(empty.isFresh())
        XCTAssertGreaterThan(empty.checkedAt, old.checkedAt)
        store.closeAccountDetail()
        store.openAccountDetail(account)
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(try events(in: directory).count, 1)
        XCTAssertEqual(try storage.load().latestPosts, [empty])
    }

    @MainActor
    func testNetworkTimeoutAndMalformedResponsesRetainTheLastSuccessfulPostAndTimestamp() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let cache = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date())
        try storage.save(SavedState(accounts: [account], latestPosts: [cache]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let settings: [[String: Any]] = [["errorCode": "latest_post_network"], ["errorCode": "latest_post_timeout"], ["errorCode": "latest_post_blocked"], ["errorCode": "latest_post_unavailable"],
            ["accountId": UUID().uuidString], ["omitPost": true],
            ["post": ["id": "1", "platform": "x", "url": "javascript:alert(1)", "media": []]]]
        let expected: [LatestPostFailure] = [.network, .timeout, .blocked, .unavailable, .failed, .failed, .failed]
        for (index, behavior) in settings.enumerated() {
            try configure(["posts": [account.id: behavior]], in: directory)
            store.refreshLatestPost(account)
            try await waitFor { !store.isFetchingLatestPost }
            let state = store.latestPostState(for: account.id)
            XCTAssertEqual(state.cache, cache)
            XCTAssertEqual(state.error, expected[index])
            XCTAssertFalse(state.errorDescription?.contains("UNTRUSTED") ?? true)
            XCTAssertEqual(try storage.load().latestPosts, [cache])
            XCTAssertTrue(store.accounts[0].samples.isEmpty)
        }
    }

    @MainActor
    func testUnavailableTikTokExtractionPreservesEveryPriorCacheStateAndFollowerSchedule() async throws {
        for previousState in 0..<3 {
            let directory = try fixture(), storage = StatePersistence(directory: directory)
            var account = SocialAccount(platform: .tiktok, url: "https://www.tiktok.com/@example")
            account.samples = [AudienceSample(date: Date(), count: 15, metric: .followers, approximate: false)]
            account.lastAttemptProducedCount = true
            account.lastStatus = .available
            let old = CachedLatestPost(accountID: account.id,
                post: previousState == 0 ? LatestPost(id: "123", platform: .tiktok,
                    url: "https://www.tiktok.com/@example/video/123", authorHandle: "example", text: "Cached caption") : nil,
                checkedAt: Date().addingTimeInterval(-901))
            let caches = previousState == 2 ? [] : [old]
            let finished = Date().addingTimeInterval(-60)
            try storage.save(SavedState(accounts: [account], lastRefreshFinishedAt: finished, latestPosts: caches))
            try configure(["posts": [account.id: ["errorCode": "latest_post_unavailable"]]], in: directory)
            let store = AppStore(supportDirectory: directory)
            defer { store.shutdown() }
            let next = store.nextRefreshAt
            store.openAccountDetail(account)
            try await waitFor { !store.isBusy }
            let state = store.latestPostState(for: account.id)
            XCTAssertEqual(state.error, .unavailable)
            XCTAssertEqual(state.cache, caches.first)
            XCTAssertEqual(store.latestPosts, caches)
            XCTAssertEqual(try storage.load().latestPosts, caches)
            XCTAssertEqual(store.accounts, [account])
            XCTAssertEqual(store.total, 15)
            XCTAssertEqual(store.lastRefreshFinishedAt, finished)
            XCTAssertEqual(store.nextRefreshAt, next)
            XCTAssertTrue(try storage.loadAttempts(accountID: account.id).isEmpty)
            XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post"])
        }
    }

    @MainActor
    func testBoundedUnicodeCaptionAndMediaCanCrossTheSmallAudienceLineLimit() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let caption = String(repeating: "文", count: 20_000)
        let media = (1...8).map { index in ["type": "image", "url": "https://pbs.twimg.com/media/" + String(repeating: "a", count: 1500) + "\(index).jpg"] }
        let value: [String: Any] = ["id": "201", "platform": "x", "url": "https://x.com/example/status/201",
            "authorHandle": "example", "text": caption, "media": media, "source": "embedded-json"]
        let data = try JSONSerialization.data(withJSONObject: ["type": "latest_post", "accountId": account.id,
            "post": value, "fetchedAt": "2026-01-01T00:00:00Z"])
        XCTAssertGreaterThan(data.count, 65_536)
        XCTAssertLessThan(data.count, 262_144)
        try storage.save(SavedState(accounts: [account]))
        try configure(["posts": [account.id: ["post": value]]], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(account)
        try await waitFor { !store.isBusy }
        XCTAssertNil(store.latestPostState(for: account.id).error)
        XCTAssertEqual(store.latestPostState(for: account.id).post?.text, caption)
        XCTAssertEqual(store.latestPostState(for: account.id).post?.media.count, 8)
        XCTAssertEqual(try storage.load().latestPosts, store.latestPosts)
    }

    @MainActor
    func testLazyPostWaitsForGlobalAudienceRefreshAndNeverJoinsLaterGlobalCycles() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        try storage.save(SavedState(accounts: [account]))
        try configure(["pauseOperation": "fetch"], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.requestRefresh()
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        store.openAccountDetail(account)
        store.openAccountDetail(account)
        XCTAssertTrue(store.latestPostState(for: account.id).isQueued)
        XCTAssertFalse(store.isFetchingLatestPost)
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch"])
        try release(directory)
        try await waitFor { !store.isBusy }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch", "fetch_latest_post"])
        XCTAssertFalse(try events(in: directory).contains { $0.overlap == true })
        XCTAssertEqual(store.accounts.first?.samples.map(\.count), [77])
        XCTAssertEqual(store.refreshTotals.count, 1)
        XCTAssertNotNil(store.lastRefreshFinishedAt)
        let cache = store.latestPosts
        store.requestRefresh()
        try await waitFor { !store.isBusy }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch", "fetch_latest_post", "fetch"])
        XCTAssertEqual(store.latestPosts, cache)
        XCTAssertEqual(store.accounts.first?.samples.count, 2)
    }

    @MainActor
    func testRapidAccountChangesCancelOldWorkAndReopeningCancelledAccountStillLoads() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let first = SocialAccount(platform: .x, url: "https://x.com/first")
        let second = SocialAccount(platform: .x, url: "https://x.com/second")
        try storage.save(SavedState(accounts: [first, second]))
        try configure(["pauseIDs": [first.id]], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(first)
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        store.openAccountDetail(second)
        store.openAccountDetail(first)
        try await waitFor { (try? self.events(in: directory).count) == 2 }
        XCTAssertEqual(store.accountDetailID, first.id)
        XCTAssertTrue(store.latestPostState(for: first.id).isLoading)
        XCTAssertNil(store.latestPostState(for: second.id).post)
        try release(directory)
        try await waitFor { !store.isBusy }
        XCTAssertEqual(store.latestPosts.map(\.accountID), [first.id])
        XCTAssertFalse(try events(in: directory).contains { $0.overlap == true })
        store.openAccountDetail(second)
        XCTAssertNil(store.latestPostState(for: second.id).post, "The previous account's content must never bleed into this detail")
        try await waitFor { !store.isBusy }
        XCTAssertEqual(store.latestPostState(for: second.id).post?.authorHandle, "second")
        XCTAssertEqual(Set(store.latestPosts.map(\.accountID)), Set([first.id, second.id]))
        XCTAssertTrue(store.accounts.allSatisfy { $0.samples.isEmpty })
    }

    @MainActor
    func testUnsupportedPlatformsAndGitHubKeepTheirExistingNavigationAndNeverRequestPosts() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let github = SocialAccount(platform: .github, url: "https://github.com/example")
        let twitch = SocialAccount(platform: .twitch, url: "https://www.twitch.tv/example")
        var manual = SocialAccount(platform: .manual, url: "", label: "List")
        manual.record(FetchedAudience(count: 23, metric: .followers, approximate: false,
            status: .available, reason: nil, date: Date(), source: "manual"))
        try storage.save(SavedState(accounts: [github, twitch, manual]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(github)
        XCTAssertEqual(store.accountDetailID, github.id)
        store.openAccountDetail(twitch)
        store.openAccountDetail(manual)
        XCTAssertEqual(store.accountDetailID, github.id)
        for account in [github, twitch, manual] { store.refreshLatestPost(account) }
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty)
        store.beginRepositoryDiscovery(github)
        try await waitFor { !store.isDiscoveringRepositories }
        XCTAssertEqual(store.repositoryDiscovery?.repositories, [])
        XCTAssertEqual(try events(in: directory).map(\.operation), ["discover_repositories"])
        XCTAssertTrue(store.latestPosts.isEmpty)
        XCTAssertTrue(store.accounts.filter { !$0.isStatic }.allSatisfy { $0.samples.isEmpty })
        XCTAssertEqual(store.accounts.first(where: { $0.id == manual.id })?.samples.map(\.count), [23])
        XCTAssertEqual(store.total, 23)
    }

    @MainActor
    func testYouTubeVideoUsesTheExistingCacheAndCommandRWithoutChangingSubscribers() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        var account = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        account.samples = [AudienceSample(date: Date(), count: 42, metric: .subscribers, approximate: false)]
        account.lastAttemptProducedCount = true
        account.lastStatus = .available
        let video: [String: Any] = ["id": "dQw4w9WgXcQ", "platform": "youtube",
            "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "authorHandle": "@example", "title": "A real declared video title", "text": "A separately supplied description",
            "publishedAt": "2026-01-02T03:04:05.000Z",
            "media": [["type": "image", "url": "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"]], "source": "embedded-json"]
        try configure(["posts": [account.id: ["post": video]]], in: directory)
        try storage.save(SavedState(accounts: [account]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.openAccountDetail(account)
        XCTAssertEqual(store.accountDetailID, account.id)
        XCTAssertTrue(store.isFetchingLatestPost)
        try await waitFor { !store.isBusy }
        let cache = try XCTUnwrap(store.latestPostState(for: account.id).cache)
        XCTAssertEqual(cache.post?.url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(cache.post?.title, "A real declared video title")
        XCTAssertEqual(cache.post?.text, "A separately supplied description")
        XCTAssertEqual(cache.post?.publishedAt, DisplayFormat.parseISO8601("2026-01-02T03:04:05.000Z"))
        XCTAssertEqual(cache.post?.media.first?.url, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        XCTAssertEqual(store.accounts, [account])
        XCTAssertEqual(store.total, 42)
        XCTAssertEqual(try storage.load().latestPosts, [cache])
        store.closeAccountDetail()
        store.openAccountDetail(account)
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post"])
        try configure(["posts": [account.id: ["errorCode": "latest_post_network"]]], in: directory)
        let application = ApplicationDelegate(store: store)
        XCTAssertNil(application.handlePopoverKeyDown(try key(), isPopoverShown: true))
        try await waitFor { !store.isBusy }
        XCTAssertEqual(store.latestPostState(for: account.id).cache, cache)
        XCTAssertEqual(store.latestPostState(for: account.id).error, .network)
        XCTAssertEqual(LatestPostFailure.network.description(for: .youtube), L10n.text("Das Video konnte wegen eines Netzwerkfehlers nicht geladen werden."))
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post", "fetch_latest_post"])
        XCTAssertEqual(store.accounts, [account])
        XCTAssertEqual(store.total, 42)
        XCTAssertNil(store.lastRefreshFinishedAt)
        XCTAssertNil(store.nextRefreshAt)
        XCTAssertTrue(try storage.loadAttempts(accountID: account.id).isEmpty)
    }

    @MainActor
    func testLabelEditsKeepCacheWhileIdentityChangesAndRemovalInvalidateIt() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let cache = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date())
        try storage.save(SavedState(accounts: [account], latestPosts: [cache]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        var draft = AccountDraft(account: account)
        draft.label = "Renamed label"
        try await store.save(draft)
        try await waitFor { !store.isBusy }
        XCTAssertEqual(store.accounts.first?.id, account.id)
        XCTAssertEqual(store.latestPosts, [cache])
        store.openAccountDetail(store.accounts[0])
        draft = AccountDraft(account: store.accounts[0])
        draft.profileName = "replacement"
        try await store.save(draft)
        try await waitFor { !store.isBusy }
        let replacement = try XCTUnwrap(store.accounts.first)
        XCTAssertNotEqual(replacement.id, account.id)
        XCTAssertTrue(store.latestPosts.isEmpty)
        XCTAssertNil(store.accountDetailID)
        XCTAssertTrue(try storage.load().latestPosts.isEmpty)
        store.openAccountDetail(replacement)
        try await waitFor { !store.isBusy }
        XCTAssertEqual(store.latestPosts.map(\.accountID), [replacement.id])
        store.remove(replacement)
        try await waitFor { !store.isBusy }
        XCTAssertTrue(store.accounts.isEmpty)
        XCTAssertTrue(store.latestPosts.isEmpty)
        XCTAssertTrue(try storage.load().latestPosts.isEmpty)
        XCTAssertNil(store.accountDetailID)
    }

    @MainActor
    func testDiscoveryAndLoginDeferPostsAndClosingDetailsDiscardsQueuedWork() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let github = SocialAccount(platform: .github, url: "https://github.com/example")
        let social = SocialAccount(platform: .x, url: "https://x.com/example")
        try storage.save(SavedState(accounts: [github, social]))
        try configure(["pauseOperation": "discover_repositories"], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        store.beginRepositoryDiscovery(github)
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        store.openAccountDetail(social)
        XCTAssertTrue(store.latestPostState(for: social.id).isQueued)
        store.closeAccountDetail()
        try await waitFor { !store.isBusy }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["discover_repositories"])
        XCTAssertTrue(store.latestPosts.isEmpty)
        try configure([:], in: directory)
        store.beginLogin(social)
        try await waitFor { store.loginFlow?.ready == true }
        store.openAccountDetail(social)
        XCTAssertTrue(store.latestPostState(for: social.id).isQueued)
        store.confirmLogin()
        try await waitFor { !store.isBusy }
        let operations = try events(in: directory).map(\.operation)
        XCTAssertEqual(operations, ["discover_repositories", "login", "fetch", "fetch", "fetch_latest_post"])
        XCTAssertFalse(try events(in: directory).contains { $0.overlap == true })
        XCTAssertEqual(store.latestPostState(for: social.id).post?.id, "200")
    }

    @MainActor
    func testAppKitCommandRInPostDetailOnlyRefreshesThePostAndPreservesFollowerSchedule() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let other = SocialAccount(platform: .github, url: "https://github.com/other")
        let finished = try XCTUnwrap(DisplayFormat.parseISO8601("2026-01-01T10:00:00Z"))
        let cached = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date())
        try storage.save(SavedState(accounts: [account, other], lastRefreshFinishedAt: finished, latestPosts: [cached]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let application = ApplicationDelegate(store: store)
        store.openAccountDetail(account)
        let next = store.nextRefreshAt
        let commandR = try key()
        XCTAssertNil(application.handlePopoverKeyDown(commandR, isPopoverShown: true))
        XCTAssertTrue(store.isFetchingLatestPost)
        XCTAssertFalse(store.isRefreshing)
        // The second event uses the very same AppKit handler and must dedupe.
        XCTAssertNil(application.handlePopoverKeyDown(commandR, isPopoverShown: true))
        try await waitFor { !store.isBusy }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post"])
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "200")
        XCTAssertTrue(store.accounts.allSatisfy { $0.samples.isEmpty })
        XCTAssertEqual(store.lastRefreshFinishedAt, finished)
        XCTAssertEqual(store.nextRefreshAt, next)
        XCTAssertTrue(store.refreshTotals.isEmpty)
        for account in [account, other] { XCTAssertTrue(try storage.loadAttempts(accountID: account.id).isEmpty) }
    }

    @MainActor
    func testAppKitCommandRScopesGitHubToItsChildrenAndOverviewToTheGlobalCycle() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let first = SocialAccount(platform: .github, url: "https://github.com/first")
        let second = SocialAccount(platform: .github, url: "https://github.com/second")
        let social = SocialAccount(platform: .x, url: "https://x.com/example")
        let child = GitHubRepository(accountID: first.id, githubID: "11", owner: "first", name: "project", url: "https://github.com/first/project")
        let other = GitHubRepository(accountID: second.id, githubID: "22", owner: "second", name: "other", url: "https://github.com/second/other")
        let cached = CachedLatestPost(accountID: social.id, post: try post(social), checkedAt: Date())
        try storage.save(SavedState(accounts: [first, second, social], repositories: [child, other], latestPosts: [cached]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let application = ApplicationDelegate(store: store)
        store.openAccountDetail(first)
        XCTAssertTrue(try events(in: directory).isEmpty)
        XCTAssertNil(application.handlePopoverKeyDown(try key(), isPopoverShown: true))
        try await waitFor { !store.isBusy }
        let scoped = try events(in: directory)
        XCTAssertEqual(scoped.map(\.operation), ["fetch", "fetch_repository"])
        XCTAssertEqual(scoped.compactMap(\.id), [first.id, child.id])
        XCTAssertNil(store.lastRefreshFinishedAt)
        XCTAssertNil(store.nextRefreshAt)
        XCTAssertEqual(store.latestPosts, [cached])
        store.closeAccountDetail()
        XCTAssertNil(application.handlePopoverKeyDown(try key(), isPopoverShown: true))
        try await waitFor { !store.isBusy }
        let global = Array(try events(in: directory).dropFirst(scoped.count))
        XCTAssertEqual(global.filter { $0.operation == "fetch" }.compactMap(\.id), [first.id, second.id, social.id])
        XCTAssertEqual(Set(global.filter { $0.operation == "fetch_repository" }.compactMap(\.id)), Set([child.id, other.id]))
        XCTAssertFalse(global.contains { $0.operation == "fetch_latest_post" || $0.overlap == true })
        XCTAssertNotNil(store.lastRefreshFinishedAt)
        XCTAssertNotNil(store.nextRefreshAt)
        XCTAssertEqual(store.latestPosts, [cached])
    }

    @MainActor
    func testAppKitShortcutFilterAndSettingsNeverStartAnInvisibleRefresh() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let cached = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: Date())
        try storage.save(SavedState(accounts: [account], latestPosts: [cached]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let application = ApplicationDelegate(store: store)
        store.openAccountDetail(account)
        let hidden = try key()
        XCTAssertTrue(application.handlePopoverKeyDown(hidden, isPopoverShown: false) === hidden)
        for event in [try key(modifiers: []), try key(modifiers: [.command, .shift]), try key("z")] {
            XCTAssertTrue(application.handlePopoverKeyDown(event, isPopoverShown: true) === event)
        }
        XCTAssertNil(application.handlePopoverKeyDown(try key(), isPopoverShown: true, hasAttachedSheet: true))
        store.showingSettings = true
        XCTAssertNil(application.handlePopoverKeyDown(try key(), isPopoverShown: true))
        store.refreshVisibleContent() // SwiftUI uses this identical guarded intent.
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty)
        XCTAssertEqual(store.latestPosts, [cached])
        XCTAssertTrue(store.accounts[0].samples.isEmpty)
    }

    @MainActor
    func testAppKitPopoverDidShowRechecksTheSelectedDetailTTLAndDeduplicatesRefresh() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let account = SocialAccount(platform: .x, url: "https://x.com/example")
        let initial = Date()
        let cached = CachedLatestPost(accountID: account.id, post: try post(account), checkedAt: initial.addingTimeInterval(-840))
        try storage.save(SavedState(accounts: [account], latestPosts: [cached]))
        try configure(["pauseOperation": "fetch_latest_post"], in: directory)
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        var now = initial
        let application = ApplicationDelegate(store: store, currentDate: { now })
        let didShow = Notification(name: NSPopover.didShowNotification)
        store.openAccountDetail(account)
        application.popoverDidShow(didShow)
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty)
        // Advance only this isolated callback's date provider, without changing
        // the system clock or altering the initial fixture's SQLite cache row.
        now = initial.addingTimeInterval(61)
        application.popoverDidShow(didShow)
        application.popoverDidShow(didShow)
        XCTAssertEqual(store.accountDetailID, account.id)
        XCTAssertTrue(store.latestPostState(for: account.id).isLoading)
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "100")
        try await waitFor { FileManager.default.fileExists(atPath: directory.appendingPathComponent("active-worker").path) }
        try release(directory)
        try await waitFor { !store.isBusy }
        XCTAssertEqual(try events(in: directory).map(\.operation), ["fetch_latest_post"])
        XCTAssertEqual(store.latestPostState(for: account.id).post?.id, "200")
        application.popoverDidShow(didShow)
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(try events(in: directory).count, 1, "A refreshed selected detail must remain cached on the next presentation")
        XCTAssertTrue(store.accounts[0].samples.isEmpty)
        XCTAssertNil(store.lastRefreshFinishedAt)
        XCTAssertNil(store.nextRefreshAt)
    }

    @MainActor
    func testAppKitPopoverDidShowLeavesGitHubAndSettingsPassive() async throws {
        let directory = try fixture(), storage = StatePersistence(directory: directory)
        let github = SocialAccount(platform: .github, url: "https://github.com/example")
        let social = SocialAccount(platform: .x, url: "https://x.com/example")
        try storage.save(SavedState(accounts: [github, social]))
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        let application = ApplicationDelegate(store: store)
        let didShow = Notification(name: NSPopover.didShowNotification)
        store.openAccountDetail(github)
        application.popoverDidShow(didShow)
        XCTAssertFalse(store.isBusy)
        XCTAssertNil(application.handlePopoverKeyDown(try key(","), isPopoverShown: true))
        XCTAssertTrue(store.showingSettings)
        store.openAccountDetail(social)
        application.popoverDidShow(didShow)
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(try events(in: directory).isEmpty)
        XCTAssertTrue(store.latestPosts.isEmpty)
        XCTAssertNil(store.lastRefreshFinishedAt)
    }
}
