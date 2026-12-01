import Foundation
import XCTest
@testable import CloutDock

final class ModelsTests: XCTestCase {
    func testURLFixturesMatchWorkerContract() throws {
        struct Fixture: Decodable { let platform: SocialPlatform; let url: String; let canonical: String? }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/profile-urls.json"))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: data)
        XCTAssertGreaterThan(fixtures.count, 30)
        for fixture in fixtures {
            if let canonical = fixture.canonical {
                XCTAssertEqual(try fixture.platform.canonicalURL(fixture.url), canonical, fixture.url)
            } else {
                XCTAssertThrowsError(try fixture.platform.canonicalURL(fixture.url), fixture.url)
            }
        }
    }

    func testFailurePreservesSuccessfulValueAndTimestamp() {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.record(result(count: 47, at: date), attemptedAt: date)
        let successful = account.samples
        account.record(result(count: nil, at: date.addingTimeInterval(60), status: .extractionError,
                              reason: "network_or_parser_error"), attemptedAt: date.addingTimeInterval(60))
        XCTAssertEqual(account.samples, successful)
        XCTAssertEqual(account.latest?.date, date)
        XCTAssertEqual(account.latest?.count, 47)
        XCTAssertFalse(account.lastAttemptProducedCount)
        XCTAssertTrue(account.isStale(interval: 21_600, now: date.addingTimeInterval(60)))
    }

    func testZeroIsMeasurementAndMissingRemainsUnknown() {
        let date = Date()
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.record(result(count: nil, at: date), attemptedAt: date)
        XCTAssertNil(account.latest)
        account.record(result(count: 0, at: date), attemptedAt: date)
        XCTAssertEqual(account.latest?.count, 0)
        XCTAssertTrue(account.lastAttemptProducedCount)
    }

    func testDeltaNeedsTwoExactComparableObservations() {
        let date = Date()
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.record(result(count: 10, at: date), attemptedAt: date)
        XCTAssertNil(account.preciseChange)
        account.record(result(count: 13, at: date.addingTimeInterval(1)), attemptedAt: date.addingTimeInterval(1))
        XCTAssertEqual(account.preciseChange, 3)
        account.record(result(count: 15, at: date.addingTimeInterval(2), approximate: nil), attemptedAt: date.addingTimeInterval(2))
        XCTAssertNil(account.preciseChange)
        account.record(result(count: 20, at: date.addingTimeInterval(3), approximate: true), attemptedAt: date.addingTimeInterval(3))
        XCTAssertNil(account.preciseChange)
    }

    func testWrongMetricCannotEnterAccountSeries() {
        let date = Date()
        var account = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        account.record(result(count: 100, at: date), attemptedAt: date)
        XCTAssertNil(account.latest)
        XCTAssertEqual(account.lastStatus, .extractionError)
        XCTAssertEqual(SocialPlatform.youtube.metric, .subscribers)
        XCTAssertEqual(SocialPlatform.telegram.metric, .subscribers)
        XCTAssertEqual(SocialPlatform.github.metric, .followers)
    }

    func testStalenessUsesOriginalMeasurementTime() {
        let date = Date()
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.record(result(count: 1, at: date), attemptedAt: date)
        XCTAssertFalse(account.isStale(interval: 900, now: date.addingTimeInterval(899)))
        XCTAssertTrue(account.isStale(interval: 900, now: date.addingTimeInterval(901)))
    }

    private func result(count: Int?, at date: Date, approximate: Bool? = false,
                        status: InsightStatus = .available, reason: String? = nil) -> FetchedAudience {
        FetchedAudience(count: count, metric: .followers, approximate: approximate,
                        status: status, reason: reason, date: date, source: "test")
    }
}
