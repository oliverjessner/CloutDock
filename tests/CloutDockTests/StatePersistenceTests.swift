import AppKit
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
        let saved = SavedState(accounts: [account], refreshInterval: 900, showDockBadge: false)
        try storage.save(saved)
        let loaded = try storage.load()
        XCTAssertEqual(loaded.accounts, saved.accounts)
        XCTAssertEqual(loaded.refreshInterval, 900)
        XCTAssertFalse(loaded.showDockBadge)
        let file = try FileManager.default.attributesOfItem(atPath: storage.stateURL.path)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["state.json"])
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
        try storage.save(SavedState(refreshInterval: 900))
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
            XCTAssertFalse(store.showDockBadge)
        }
    }

    func testStoreRollsBackSettingsWhenFileBecomesCorrupt() async throws {
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState())
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        let corrupt = Data("do not overwrite this evidence".utf8)
        try corrupt.write(to: storage.stateURL)
        await MainActor.run {
            store.setInterval(900)
            store.setDockBadge(false)
            XCTAssertEqual(store.refreshInterval, 21_600)
            XCTAssertTrue(store.showDockBadge)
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
        draft.platform = .github; draft.url = "https://github.com/example"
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
}
