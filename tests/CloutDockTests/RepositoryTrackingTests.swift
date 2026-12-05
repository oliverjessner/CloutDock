import Foundation
import XCTest
@testable import CloutDock

final class RepositoryTrackingTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private func account(_ owner: String = "example") -> SocialAccount {
        SocialAccount(platform: .github, url: "https://github.com/\(owner)")
    }
    private func repository(_ parent: SocialAccount, name: String = "project", id: String? = "42") -> GitHubRepository {
        GitHubRepository(accountID: parent.id, githubID: id, owner: "example", name: name,
                         url: "https://github.com/example/\(name)", createdAt: date)
    }
    private func result(_ count: Int?, at: Date, approximate: Bool? = false,
                        status: InsightStatus = .available, metric: AudienceMetric = .stars) -> FetchedAudience {
        FetchedAudience(count: count, metric: metric, approximate: approximate, status: status,
                        reason: count == nil ? "network_or_parser_error" : nil, date: at, source: "stargazerCount")
    }

    func testCanonicalRepositoryIdentityRejectsOtherRoutesAndUntrustedAuthorities() throws {
        for value in ["https://github.com/Example/Project", "https://www.github.com/example/project/?tab=readme#section",
                      "https://github.com/example/project.git", "https://github.com/Example/Project.GIT"] {
            XCTAssertEqual(try RepositoryTracking.canonicalURL(value), "https://github.com/example/project")
        }
        for value in ["https://github.com/example", "https://github.com/example/project/issues", "http://github.com/example/project",
                      "https://github.com:443/example/project", "https://secret@github.com/example/project",
                      "https://github.com.evil.example/example/project", "https://github.com/example/%2e%2e",
                      "https://github.com/example/pro%2fject", "https://github.com/example/..", "https://github.com/login/project"] {
            XCTAssertThrowsError(try RepositoryTracking.canonicalURL(value), value)
        }
    }

    func testExplicitSelectionPreservesHistoryAcrossRenameDeselectionAndReactivation() throws {
        let parent = account(), other = account("another")
        var old = repository(parent)
        old.record(result(5, at: date), attemptedAt: date)
        let originalID = old.id, originalHistory = old.samples
        var unrelated = repository(other, name: "other", id: "9")
        unrelated.owner = "another"; unrelated.url = "https://github.com/another/other"
        let renamed = DiscoveredRepository(githubID: "42", owner: "Example", name: "Renamed", url: "https://github.com/Example/Renamed", stars: 999)
        let fresh = DiscoveredRepository(githubID: "43", owner: "Example", name: "New", url: "https://github.com/example/new", stars: 888)
        let merged = try RepositoryTracking.applyingSelection(discovered: [renamed, fresh], selectedIDs: [renamed.id], account: parent,
            to: [old, unrelated], now: date.addingTimeInterval(10))
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].id, originalID)
        XCTAssertEqual(merged[0].url, "https://github.com/example/renamed")
        XCTAssertEqual(merged[0].createdAt, old.createdAt)
        XCTAssertEqual(merged[0].samples, originalHistory)
        XCTAssertEqual(merged[1], unrelated)
        let deselected = try RepositoryTracking.applyingSelection(discovered: [renamed], selectedIDs: [], account: parent, to: merged)
        XCTAssertFalse(deselected[0].enabled)
        XCTAssertEqual(deselected[0].samples, originalHistory)
        let reactivated = try RepositoryTracking.applyingSelection(discovered: [renamed, fresh], selectedIDs: [renamed.id, fresh.id], account: parent, to: deselected)
        XCTAssertEqual(reactivated[0].id, originalID)
        XCTAssertTrue(reactivated[0].enabled)
        XCTAssertEqual(reactivated[0].samples, originalHistory)
        XCTAssertTrue(reactivated.last!.samples.isEmpty, "Discovery stars must never become measurement history")
    }

    func testCanonicalVariantsDoNotDuplicateRepositoriesAndSelectionCannotAddUnknownOrForeignRows() throws {
        let parent = account()
        let first = DiscoveredRepository(githubID: nil, owner: "Example", name: "Project", url: "https://github.com/Example/Project")
        let alias = DiscoveredRepository(githubID: nil, owner: "example", name: "project", url: "https://www.github.com/example/project.git?source=test")
        let selected = try RepositoryTracking.applyingSelection(discovered: [first, alias], selectedIDs: [first.id], account: parent, to: [])
        XCTAssertEqual(selected.count, 1)
        XCTAssertThrowsError(try RepositoryTracking.applyingSelection(discovered: [first], selectedIDs: ["missing"], account: parent, to: []))
        let foreign = DiscoveredRepository(githubID: "1", owner: "another", name: "project", url: "https://github.com/another/project")
        XCTAssertThrowsError(try RepositoryTracking.applyingSelection(discovered: [foreign], selectedIDs: [foreign.id], account: parent, to: []))
    }

    func testStarsRecordZeroAndRetainLastMeasurementThroughMissingWrongMetricOrFailedResults() {
        var repo = repository(account())
        repo.record(result(0, at: date), attemptedAt: date)
        XCTAssertEqual(repo.latest?.count, 0)
        XCTAssertNil(repo.preciseChange)
        repo.record(result(nil, at: date.addingTimeInterval(1), status: .extractionError), attemptedAt: date.addingTimeInterval(1))
        XCTAssertEqual(repo.latest?.count, 0)
        XCTAssertFalse(repo.lastAttemptProducedCount)
        XCTAssertTrue(repo.isStale(interval: 3600, now: date.addingTimeInterval(1)))
        repo.record(result(100, at: date.addingTimeInterval(2), metric: .followers), attemptedAt: date.addingTimeInterval(2))
        XCTAssertEqual(repo.samples.count, 1)
        XCTAssertEqual(repo.lastReason, "invalid_count")
        var parent = account()
        parent.record(result(100, at: date), attemptedAt: date)
        XCTAssertTrue(parent.samples.isEmpty, "Stars cannot enter follower history or totals")
    }

    func testExactStarChangesAllowGrowthLossAndZeroButNotApproximateValues() {
        var repo = repository(account())
        for (index, count, change) in [(0, 10, nil as Int?), (1, 12, 2), (2, 11, -1), (3, 11, 0)] {
            repo.record(result(count, at: date.addingTimeInterval(Double(index))), attemptedAt: date.addingTimeInterval(Double(index)))
            XCTAssertEqual(repo.preciseChange, change)
        }
        repo.record(result(20, at: date.addingTimeInterval(4), approximate: true), attemptedAt: date.addingTimeInterval(4))
        XCTAssertNil(repo.preciseChange)
        repo.record(result(21, at: date.addingTimeInterval(5), approximate: false), attemptedAt: date.addingTimeInterval(5))
        XCTAssertNil(repo.preciseChange)
    }

    func testSampleHistoryIsBoundedByAgeAndCount() {
        var repo = repository(account())
        repo.samples = [AudienceSample(date: date.addingTimeInterval(-366 * 86_400), count: 10, metric: .stars, approximate: false)]
        repo.record(result(11, at: date), attemptedAt: date)
        XCTAssertEqual(repo.samples.count, 1)
        repo.samples = Array(repeating: repo.samples[0], count: 40_000)
        repo.record(result(12, at: date.addingTimeInterval(1)), attemptedAt: date.addingTimeInterval(1))
        XCTAssertEqual(repo.samples.count, 40_000)
        XCTAssertEqual(repo.latest?.count, 12)
    }

    func testAggregateComparisonRequiresCompleteExactSameCohortMeasurements() {
        let parent = account()
        var first = repository(parent), second = repository(parent, name: "second", id: "43")
        first.record(result(10, at: date), attemptedAt: date)
        second.record(result(5, at: date), attemptedAt: date)
        let cohort = RepositoryTracking.cohortKey(repositories: [first, second])
        let previous = RepositoryRefreshTotal(accountID: parent.id, completedAt: date, cohortKey: cohort, count: 15, approximate: false)
        let currentDate = date.addingTimeInterval(1)
        first.record(result(12, at: currentDate), attemptedAt: currentDate)
        let current = RepositoryRefreshTotal(accountID: parent.id, completedAt: currentDate, cohortKey: cohort, count: 17, approximate: false)
        func summary(_ repos: [GitHubRepository], _ totals: [RepositoryRefreshTotal]) -> RepositorySummary {
            RepositorySummary(repositories: repos, totals: totals, interval: 3600, now: currentDate)
        }
        XCTAssertEqual(summary([first, second], [previous, current]).preciseChange, 2)
        XCTAssertEqual(summary([first, second], [previous, current]).total, 17)
        var disabled = second; disabled.enabled = false
        XCTAssertNil(summary([first, disabled], [previous, current]).preciseChange)
        let added = repository(parent, name: "added", id: "44")
        XCTAssertNil(summary([first, second, added], [previous, current]).preciseChange)
        var failed = current; failed.count = nil
        XCTAssertNil(summary([first, second], [failed, current]).preciseChange)
        var rounded = previous; rounded.approximate = true
        XCTAssertNil(summary([first, second], [rounded, current]).preciseChange)
        first.record(result(13, at: date.addingTimeInterval(2)), attemptedAt: date.addingTimeInterval(2))
        XCTAssertNil(summary([first, second], [previous, current]).preciseChange, "A scoped refresh cannot reuse an older aggregate delta")
    }

    func testPartialSummaryMarksTheKnownSumUncertainUntilEveryActiveRepositoryHasAMeasurement() {
        let parent = account()
        var measured = repository(parent)
        measured.record(result(37, at: date), attemptedAt: date)
        let pending = repository(parent, name: "pending", id: "43")
        let cohort = RepositoryTracking.cohortKey(repositories: [measured, pending])
        let previous = RepositoryRefreshTotal(accountID: parent.id, completedAt: date.addingTimeInterval(-1),
            cohortKey: cohort, count: 35, approximate: false)
        let current = RepositoryRefreshTotal(accountID: parent.id, completedAt: date,
            cohortKey: cohort, count: 37, approximate: false)
        let summary = RepositorySummary(repositories: [measured, pending], totals: [previous, current], interval: 3600, now: date)
        XCTAssertEqual(summary.total, 37)
        XCTAssertEqual(summary.measuredCount, 1)
        XCTAssertEqual(summary.activeCount, 2)
        XCTAssertTrue(summary.uncertainPrecision)
        XCTAssertNil(summary.preciseChange)
    }

    func testRepositorySortUsesStarsChangeAndCaseInsensitiveNamesWithoutChangingHistory() {
        let parent = account()
        var alpha = repository(parent, name: "Alpha"), beta = repository(parent, name: "beta", id: "43")
        alpha.record(result(20, at: date), attemptedAt: date); alpha.record(result(19, at: date.addingTimeInterval(1)), attemptedAt: date)
        beta.record(result(2, at: date), attemptedAt: date); beta.record(result(4, at: date.addingTimeInterval(1)), attemptedAt: date)
        XCTAssertEqual(RepositorySort.stars.sorted([beta, alpha]).map(\.id), [alpha.id, beta.id])
        XCTAssertEqual(RepositorySort.change.sorted([alpha, beta]).map(\.id), [beta.id, alpha.id])
        XCTAssertEqual(RepositorySort.name.sorted([beta, alpha]).map(\.id), [alpha.id, beta.id])
    }
}
