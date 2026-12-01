import Foundation
import XCTest
@testable import CloutDock

final class MenuBarSummaryTests: XCTestCase {
    private var originalLanguage = AppLanguage.system
    override func setUp() { originalLanguage = L10n.language; L10n.language = .german }
    override func tearDown() { L10n.language = originalLanguage }
    private let measuredAt = Date(timeIntervalSince1970: 1_790_000_000)

    func testNoActiveAccountsShowsEmptyTotalEvenWithPausedHistory() {
        let paused = account("paused", count: 12_345, enabled: false, approximate: nil)
        let summary = presentation([paused])
        XCTAssertEqual(summary.title, "0")
        XCTAssertEqual(summary.enabledCount, 0)
        XCTAssertTrue(summary.accessibilityLabel.contains("keine aktiven Accounts"))
    }

    func testUnknownMeasurementIsDistinctFromARealZero() {
        let unknown = presentation([account("unknown", count: nil)])
        XCTAssertEqual(unknown.title, "—")
        XCTAssertTrue(unknown.accessibilityLabel.contains("keine Messwerte"))
        let zero = presentation([account("zero", count: 0)])
        XCTAssertEqual(zero.title, "0")
        XCTAssertEqual(zero.total, 0)
        XCTAssertEqual(zero.measuredCount, 1)
    }

    func testFullGroupedTotalIncludesOnlyActiveAccounts() {
        let summary = presentation([
            account("first", count: 123_450), account("second", count: 6),
            account("paused", count: 9_000_000, enabled: false, approximate: true),
        ])
        XCTAssertEqual(summary.title, DisplayFormat.count(123_456))
        XCTAssertEqual(summary.total, 123_456)
        XCTAssertEqual(summary.enabledCount, 2)
        XCTAssertFalse(summary.title.contains("k"))
        XCTAssertFalse(summary.title.contains("M"))
    }

    func testMenuBarOmitsApproximationSignsButRetainsPrecisionDescriptions() {
        for precision in [true, nil] as [Bool?] {
            let summary = presentation([account("approximate", count: 76, approximate: precision)])
            XCTAssertEqual(summary.title, "76")
            XCTAssertFalse(summary.title.contains("≈"))
            XCTAssertFalse(summary.title.contains("~"))
            XCTAssertTrue(summary.accessibilityLabel.contains("ungefähr 76"))
            XCTAssertTrue(summary.toolTip.contains("Genauigkeit"))
            XCTAssertFalse(summary.toolTip.contains("Accounts mit Messwert"))
        }
    }

    func testMissingActiveAccountMarksKnownPartialTotal() {
        let summary = presentation([account("known", count: 76), account("unknown", count: nil)])
        XCTAssertEqual(summary.title, "76·")
        XCTAssertEqual(summary.total, 76)
        XCTAssertTrue(summary.accessibilityLabel.contains("unvollständig"))
        XCTAssertFalse(summary.toolTip.contains("1 von 2 Accounts"))
        XCTAssertFalse(summary.toolTip.contains("Accounts mit Messwert"))
        XCTAssertTrue(summary.toolTip.contains("Messwerte fehlen"))
    }

    func testTimeAndFailedRefreshMarkRetainedValuesStale() {
        let measured = account("known", count: 76)
        XCTAssertEqual(presentation([measured], secondsLater: 899).title, "76")
        let timedOut = presentation([measured], secondsLater: 901)
        XCTAssertEqual(timedOut.title, "76·")
        XCTAssertTrue(timedOut.toolTip.contains("1 veraltet"))
        var failed = measured
        failed.lastAttemptProducedCount = false
        failed.lastStatus = .extractionError
        XCTAssertEqual(presentation([failed], secondsLater: 1).title, "76·")
        XCTAssertEqual(presentation([failed], secondsLater: 1).total, 76)
    }

    func testLegacyHiddenDockBadgeDoesNotHideMenuBarTotal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockMenuBar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var measured = account("known", count: 123_456)
        measured.samples[0].date = Date()
        let storage = StatePersistence(directory: directory)
        try storage.save(SavedState(accounts: [measured], showDockBadge: false))
        await MainActor.run {
            let store = AppStore(supportDirectory: directory)
            XCTAssertEqual(store.menuBarTitle, DisplayFormat.count(123_456))
            store.setInterval(3_600)
            XCTAssertEqual(store.menuBarTitle, DisplayFormat.count(123_456))
        }
        // Preserve old serialized data without applying its former visibility rule.
        XCTAssertFalse(try storage.load().showDockBadge)
    }

    func testUnreadableDataDoesNotAppearAsKnownZero() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockMenuBar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = StatePersistence(directory: directory)
        try storage.prepareDirectory()
        let original = Data("broken state evidence".utf8)
        try original.write(to: storage.databaseURL)
        await MainActor.run {
            let store = AppStore(supportDirectory: directory)
            XCTAssertEqual(store.menuBarTitle, "—")
            XCTAssertTrue(store.menuBarAccessibilityLabel.contains("nicht lesbar"))
        }
        XCTAssertEqual(try Data(contentsOf: storage.databaseURL), original)
    }

    private func presentation(_ accounts: [SocialAccount], secondsLater: TimeInterval = 10) -> MenuBarSummary {
        MenuBarSummary(accounts: accounts, refreshInterval: 900,
                       now: measuredAt.addingTimeInterval(secondsLater))
    }

    private func account(_ name: String, count: Int?, enabled: Bool = true,
                         approximate: Bool? = false) -> SocialAccount {
        var account = SocialAccount(platform: .github, url: "https://github.com/\(name)", enabled: enabled)
        if let count {
            account.samples = [AudienceSample(date: measuredAt, count: count, metric: .followers,
                                              approximate: approximate)]
            account.lastAttemptProducedCount = true
        }
        return account
    }
}
