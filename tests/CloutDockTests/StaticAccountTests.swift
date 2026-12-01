import Foundation
import XCTest
@testable import CloutDock

final class StaticAccountTests: XCTestCase {
    private let measuredAt = Date(timeIntervalSince1970: 1_790_000_000)
    private var originalLanguage = AppLanguage.system

    override func setUp() {
        originalLanguage = L10n.language
        L10n.language = .german
    }

    override func tearDown() { L10n.language = originalLanguage }

    func testStaticIdentityIsStoredExplicitlyWithoutAProfileURL() throws {
        let account = staticAccount(name: "Newsletter", count: 1_250)
        let encoded = try JSONEncoder().encode(account)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["platform"] as? String, "static")
        XCTAssertEqual(object["url"] as? String, "")
        let restored = try JSONDecoder().decode(SocialAccount.self, from: encoded)
        XCTAssertEqual(restored, account)
        XCTAssertTrue(restored.isStatic)
        XCTAssertEqual(restored.displayName, "Newsletter")
        XCTAssertFalse(restored.useSession)
        XCTAssertEqual(restored.latest?.count, 1_250)
        XCTAssertEqual(restored.latest?.source, "manual")
        XCTAssertEqual(restored.latest?.approximate, false)
    }

    func testStaticEntriesCannotBeTurnedIntoNetworkProfileAddresses() {
        XCTAssertTrue(SocialPlatform.manual.profileKinds.isEmpty)
        XCTAssertEqual(SocialPlatform.manual.defaultProfileKind, .profile)
        XCTAssertThrowsError(try SocialPlatform.manual.profileURL(for: "newsletter", kind: .profile))
        XCTAssertThrowsError(try SocialPlatform.manual.canonicalURL("https://github.com/newsletter"))
        XCTAssertThrowsError(try SocialPlatform.manual.profileIdentity(from: ""))
    }

    func testFixedCountAcceptsZeroAndTheSafeIntegerBoundary() throws {
        for (input, expected) in [("0", 0), ("000", 0), ("1250", 1_250),
                                  (" \n1250\t", 1_250), ("9007199254740991", 9_007_199_254_740_991)] {
            var draft = AccountDraft()
            draft.platform = .manual
            draft.staticCount = input
            XCTAssertEqual(try draft.validatedStaticCount(), expected, input)
        }
    }

    func testFixedCountRejectsMissingFractionalNegativeGroupedAndOverflowingInput() {
        for input in ["", " ", "-1", "+1", "1.5", "1,5", "1.000", "1,000", "1 000", "1e3",
                      "NaN", "∞", "１２", "١٢", "12\u{0000}", "9007199254740992", "9223372036854775807",
                      String(repeating: "9", count: 100)] {
            var draft = AccountDraft()
            draft.platform = .manual
            draft.staticCount = input
            XCTAssertThrowsError(try draft.validatedStaticCount(), input)
        }
    }

    func testEditingRestoresUngroupedStaticCountAndName() {
        var account = staticAccount(name: "My newsletter", count: 1_234_567)
        account.enabled = false
        let draft = AccountDraft(account: account)
        XCTAssertEqual(draft.editingID, account.id)
        XCTAssertEqual(draft.platform, .manual)
        XCTAssertEqual(draft.label, "My newsletter")
        XCTAssertEqual(draft.staticCount, "1234567")
        XCTAssertEqual(draft.profileName, "")
    }

    func testStaticValuesNeverBecomeStaleOrPretendToHaveAFetchDelta() {
        var account = staticAccount(name: "Offline audience", count: 125)
        account.samples.append(AudienceSample(date: measuredAt.addingTimeInterval(60), count: 150,
                                              metric: .followers, approximate: false, source: "manual"))
        account.lastAttemptProducedCount = false
        XCTAssertFalse(account.isStale(interval: 1, now: measuredAt.addingTimeInterval(10 * 365 * 86_400)))
        XCTAssertNil(account.preciseChange)
        XCTAssertEqual(account.latest?.count, 150)
    }

    func testAnAutomaticResultCannotReplaceAManuallyEnteredValue() {
        var account = staticAccount(name: "Newsletter", count: 125)
        let original = account
        account.record(FetchedAudience(count: 999, metric: .followers, approximate: false,
                                       status: .available, reason: nil, date: measuredAt.addingTimeInterval(60),
                                       source: "http"))
        XCTAssertEqual(account, original)
    }

    func testExplicitManualEditsRecordRealValuesIncludingZero() {
        var account = staticAccount(name: "Newsletter", count: 125)
        let updatedAt = measuredAt.addingTimeInterval(60)
        account.record(FetchedAudience(count: 0, metric: .followers, approximate: false,
                                       status: .available, reason: nil, date: updatedAt, source: "manual"),
                       attemptedAt: updatedAt)
        XCTAssertEqual(account.samples.map(\.count), [125, 0])
        XCTAssertEqual(account.latest?.date, updatedAt)
        XCTAssertEqual(account.latest?.source, "manual")
        XCTAssertEqual(account.latest?.approximate, false)
        XCTAssertNil(account.preciseChange)
    }

    func testTotalIncludesEnabledStaticAndAutomaticValuesWithoutAgeingStaticEntries() {
        let fixed = staticAccount(name: "Newsletter", count: 1_000)
        var automatic = SocialAccount(platform: .github, url: "https://github.com/example")
        automatic.samples = [AudienceSample(date: measuredAt, count: 76, metric: .followers,
                                            approximate: false, source: "http")]
        automatic.lastAttemptProducedCount = true
        var paused = staticAccount(name: "Paused", count: 9_000)
        paused.enabled = false
        let summary = MenuBarSummary(accounts: [fixed, automatic, paused], refreshInterval: 1_800,
                                    now: measuredAt.addingTimeInterval(1_801))
        XCTAssertEqual(summary.total, 1_076)
        XCTAssertEqual(summary.enabledCount, 2)
        XCTAssertEqual(summary.measuredCount, 2)
        XCTAssertEqual(summary.staleCount, 1, "Only the fetched GitHub value can age.")
        XCTAssertFalse(summary.uncertainPrecision)
        XCTAssertEqual(summary.title, "1.076·")
    }

    func testStaticZeroIsMeasuredAndDoesNotMaskUnknownAutomaticAccounts() {
        let fixed = staticAccount(name: "Zero audience", count: 0)
        let unknown = SocialAccount(platform: .github, url: "https://github.com/example")
        let now = measuredAt.addingTimeInterval(20 * 365 * 86_400)
        let fixedOnly = MenuBarSummary(accounts: [fixed], refreshInterval: 1_800, now: now)
        XCTAssertEqual(fixedOnly.total, 0)
        XCTAssertEqual(fixedOnly.title, "0")
        XCTAssertEqual(fixedOnly.measuredCount, 1)
        XCTAssertEqual(fixedOnly.staleCount, 0)
        let incomplete = MenuBarSummary(accounts: [fixed, unknown], refreshInterval: 1_800, now: now)
        XCTAssertEqual(incomplete.total, 0)
        XCTAssertEqual(incomplete.title, "0·")
        XCTAssertTrue(incomplete.accessibilityLabel.contains("unvollständig"))
    }

    func testStaticEditorAndThirtyMinuteOptionAreLocalized() {
        let cases: [(AppLanguage, String, String, String)] = [
            (.german, "Statisch", "Fester Wert", "Alle 30 Minuten"),
            (.english, "Static", "Fixed value", "Every 30 minutes"),
            (.spanish, "Estático", "Valor fijo", "Cada 30 minutos"),
        ]
        for (language, name, fixedValue, interval) in cases {
            L10n.language = language
            XCTAssertEqual(SocialPlatform.manual.name, name)
            XCTAssertEqual(L10n.text("Fester Wert"), fixedValue)
            XCTAssertEqual(L10n.text("Alle 30 Minuten"), interval)
            let source = "Bitte eine ganze Zahl zwischen 0 und 9.007.199.254.740.991 ohne Trennzeichen eingeben."
            if language != .german { XCTAssertNotEqual(L10n.text(source), source) }
        }
    }

    private func staticAccount(name: String, count: Int) -> SocialAccount {
        var account = SocialAccount(platform: .manual, url: "", label: name)
        account.samples = [AudienceSample(date: measuredAt, count: count, metric: .followers,
                                         approximate: false, source: "manual")]
        account.lastAttemptAt = measuredAt
        account.lastAttemptProducedCount = true
        account.lastStatus = .available
        return account
    }
}
