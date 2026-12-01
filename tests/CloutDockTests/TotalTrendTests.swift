import Foundation
import XCTest
@testable import CloutDock

final class TotalTrendTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_790_000_000)

    private func account(_ count: Int, approximate: Bool? = false) -> SocialAccount {
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.record(FetchedAudience(count: count, metric: .followers, approximate: approximate,
            status: .available, reason: nil, date: time, source: "fixture"), attemptedAt: time)
        return account
    }
    private func totals(_ previous: Int?, _ current: Int?, accounts: [SocialAccount]) -> [RefreshTotal] {
        let key = TotalTrend.cohortKey(accounts: accounts)
        return [RefreshTotal(completedAt: time.addingTimeInterval(-60), cohortKey: key, count: previous),
                RefreshTotal(completedAt: time.addingTimeInterval(1), cohortKey: key, count: current)]
    }
    private func trend(_ snapshots: [RefreshTotal], _ accounts: [SocialAccount],
                       refreshing: Bool = false, now: Date? = nil) -> TotalTrend? {
        TotalTrend.evaluate(totals: snapshots, accounts: accounts, interval: 1800,
                            isRefreshing: refreshing, now: now ?? time.addingTimeInterval(2))
    }

    func testDirectionComparesReportedTotalsIncludingUnknownAndRoundedPrecision() {
        for precision: Bool? in [false, true, nil] {
            let accounts = [account(100, approximate: precision)]
            XCTAssertEqual(trend(totals(99, 100, accounts: accounts), accounts), .up)
            XCTAssertEqual(trend(totals(101, 100, accounts: accounts), accounts), .down)
            XCTAssertEqual(trend(totals(100, 100, accounts: accounts), accounts), .unchanged)
        }
        XCTAssertEqual(TotalTrend.up.symbol, "↑")
        XCTAssertEqual(TotalTrend.down.symbol, "↓")
        XCTAssertEqual(TotalTrend.unchanged.symbol, "–")
    }

    func testRealZeroRemainsComparable() {
        let accounts = [account(0)]
        XCTAssertEqual(trend(totals(0, 0, accounts: accounts), accounts), .unchanged)
        XCTAssertEqual(trend(totals(1, 0, accounts: accounts), accounts), .down)
    }

    func testFirstRefreshAndFailedImmediatelyPreviousRefreshHaveNoTrend() {
        let accounts = [account(100)]
        let baseline = totals(90, 100, accounts: accounts)
        XCTAssertNil(trend([], accounts))
        XCTAssertNil(trend([baseline.last!], accounts))
        XCTAssertNil(trend(totals(nil, 100, accounts: accounts), accounts))
        XCTAssertNil(trend(totals(100, nil, accounts: accounts), accounts))
        var simultaneous = baseline
        simultaneous[0].completedAt = simultaneous[1].completedAt
        XCTAssertNil(trend(simultaneous, accounts))
    }

    func testTrendIsHiddenDuringRefreshAndWhenCurrentMeasurementsAreStaleOrFailed() {
        let accounts = [account(100)]
        let snapshots = totals(99, 100, accounts: accounts)
        XCTAssertNil(trend(snapshots, accounts, refreshing: true))
        XCTAssertNil(trend(snapshots, accounts, now: time.addingTimeInterval(1801)))
        var failed = accounts
        failed[0].lastAttemptProducedCount = false
        failed[0].lastStatus = .extractionError
        XCTAssertNil(trend(snapshots, failed))
    }

    func testPartialInterruptedRefreshCannotReuseAnOlderSnapshotEvenWhenCountIsEqual() {
        var accounts = [account(100)]
        let snapshots = totals(99, 100, accounts: accounts)
        accounts[0].lastAttemptAt = time.addingTimeInterval(5)
        XCTAssertNil(trend(snapshots, accounts))
        accounts[0].lastAttemptAt = nil
        XCTAssertNil(trend(snapshots, accounts))
        accounts[0].lastAttemptAt = time
        accounts[0].samples[0].count = 101
        XCTAssertNil(trend(snapshots, accounts))
    }

    func testChangingActiveAccountsInvalidatesBaselineButRenamingDoesNot() {
        let first = account(100)
        var paused = account(20); paused.enabled = false
        let snapshots = totals(99, 100, accounts: [first, paused])
        var renamed = first; renamed.label = "Renamed"
        XCTAssertEqual(trend(snapshots, [renamed, paused]), .up)
        paused.enabled = true
        XCTAssertNil(trend(snapshots, [first, paused]))
        var replacement = first; replacement.id = UUID().uuidString.lowercased()
        XCTAssertNil(trend(snapshots, [replacement]))
    }

    func testStaticContributionsAreIncludedAndManualValueChangesInvalidateBaseline() {
        var manual = SocialAccount(platform: .manual, url: "", label: "Newsletter")
        manual.record(FetchedAudience(count: 10, metric: .followers, approximate: false,
            status: .available, reason: nil, date: time, source: "manual"), attemptedAt: time)
        let automatic = account(100)
        let snapshots = totals(109, 110, accounts: [automatic, manual])
        XCTAssertEqual(trend(snapshots, [automatic, manual]), .up)
        manual.lastAttemptAt = nil
        XCTAssertEqual(trend(snapshots, [automatic, manual]), .up)
        manual.samples[0].count = 11
        XCTAssertNil(trend(snapshots, [automatic, manual]))
        XCTAssertNil(trend(totals(9, 11, accounts: [manual]), [manual]))
    }

    func testAccountOrderDoesNotChangeCohortAndDescriptionsAreLocalized() {
        let one = account(50), two = account(50)
        let snapshots = totals(99, 100, accounts: [one, two])
        XCTAssertEqual(trend(snapshots, [two, one]), .up)
        let original = L10n.language
        defer { L10n.language = original }
        for (language, text) in [(AppLanguage.german, "Gemeldete Gesamtsumme gestiegen"),
                                 (.english, "Reported total increased"), (.spanish, "El total comunicado ha aumentado")] {
            L10n.language = language
            XCTAssertEqual(TotalTrend.up.localizedDescription, text)
            XCTAssertFalse(TotalTrend.down.localizedDescription.isEmpty)
            XCTAssertFalse(TotalTrend.unchanged.help.isEmpty)
        }
    }
}
