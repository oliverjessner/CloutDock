import AppKit
import SwiftUI
import XCTest
@testable import CloutDock

/// An offscreen host exercises the production SwiftUI text measurement. It
/// never opens a window, launches CloutDock or reads the user's data directory.
@MainActor
private final class CaptionHost {
    private let window: NSWindow
    private let host: NSHostingView<AnyView>
    private(set) var truncated: Bool?
    private var text: String
    private var width: CGFloat
    private var expanded = false

    init(_ text: String, width: CGFloat) {
        self.text = text
        self.width = width
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false)
        host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host
        update()
    }

    func update(width: CGFloat? = nil, expanded: Bool? = nil) {
        if let width { self.width = width }
        if let expanded { self.expanded = expanded }
        host.rootView = AnyView(PostCaptionText(text: text, expanded: self.expanded) { [weak self] value in
            self?.truncated = value
        }.frame(width: self.width, alignment: .leading))
        window.setContentSize(NSSize(width: self.width, height: 900))
    }

    func settle() -> (truncated: Bool?, height: CGFloat) {
        for _ in 0..<10 {
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return (truncated, host.fittingSize.height)
    }
}

final class LatestPostViewTests: XCTestCase {
    private var originalLanguage = AppLanguage.system
    override func setUp() { originalLanguage = L10n.language; L10n.language = .german }
    override func tearDown() { L10n.language = originalLanguage }

    @MainActor
    func testSixShortRenderedLinesOfferExpansionForEverySupportedLineSeparator() {
        for separator in ["\n", "\r", "\r\n", "\u{2028}", "\u{2029}"] {
            let text = ["One", "Two", "Three", "Four", "Five", "Six"].joined(separator: separator)
            XCTAssertLessThan(text.count, 180)
            let host = CaptionHost(text, width: 430)
            XCTAssertEqual(host.settle().truncated, true, "Separator \(separator.debugDescription) must not hide the sixth line")
        }
    }

    @MainActor
    func testFewerThanFiveRenderedLinesDoNotOfferAnUnneededExpansion() {
        let host = CaptionHost(String(repeating: "Readable caption with ordinary words. ", count: 6), width: 800)
        XCTAssertEqual(host.settle().truncated, false, "Length alone must not imply visible truncation")
    }

    @MainActor
    func testWidthChangesRecomputeActualWrappingInBothDirections() {
        let host = CaptionHost(String(repeating: "one two three four five six seven eight nine ten ", count: 4), width: 105)
        XCTAssertEqual(host.settle().truncated, true)
        host.update(width: 460)
        XCTAssertEqual(host.settle().truncated, false)
        host.update(width: 105)
        XCTAssertEqual(host.settle().truncated, true)
    }

    @MainActor
    func testExpandedCaptionShowsTheSixthLineAndKeepsCollapseAvailable() {
        let host = CaptionHost("One\u{2028}Two\u{2028}Three\u{2028}Four\u{2028}Five\u{2028}Six", width: 430)
        let collapsed = host.settle()
        XCTAssertEqual(collapsed.truncated, true)
        host.update(expanded: true)
        let expanded = host.settle()
        XCTAssertEqual(expanded.truncated, true, "The collapse control still needs the limited-layout measurement")
        XCTAssertGreaterThan(expanded.height, collapsed.height)
        host.update(expanded: false)
        XCTAssertEqual(host.settle().height, collapsed.height, accuracy: 0.5)
    }

    func testAccountActionLabelCombinesIdentityCountDeltaMeasurementTimeAndSession() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var account = SocialAccount(platform: .instagram, url: "https://www.instagram.com/example")
        account.samples = [AudienceSample(date: now.addingTimeInterval(-60), count: 42, metric: .followers, approximate: false),
                           AudienceSample(date: now, count: 47, metric: .followers, approximate: false)]
        account.lastAttemptProducedCount = true
        account.lastStatus = .available
        account.useSession = true
        let label = AccountRowAccessibility(account: account, detail: "Aktuell", interval: 1800, now: now).label
        for expected in ["Instagram", account.displayName, "47", "Follower", "+5", DisplayFormat.timestamp(now),
                         L10n.text("Eigene lokale Fetchary-Sitzung")] { XCTAssertTrue(label.contains(expected), expected) }
    }

    func testUnknownZeroAndStaleMeasurementsRemainDistinctInCombinedLabels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var account = SocialAccount(platform: .x, url: "https://x.com/example")
        let unknown = AccountRowAccessibility(account: account, detail: "", interval: 1800, now: now).label
        XCTAssertTrue(unknown.contains(L10n.text("Noch keine Messung")))
        account.samples = [AudienceSample(date: now.addingTimeInterval(-60), count: 1, metric: .followers, approximate: false),
                           AudienceSample(date: now, count: 0, metric: .followers, approximate: false)]
        account.lastAttemptProducedCount = true
        let exact = AccountRowAccessibility(account: account, detail: "", interval: 1800, now: now).label
        XCTAssertTrue(exact.contains("0 Follower"))
        XCTAssertFalse(exact.contains(L10n.text("Noch keine Messung")))
        XCTAssertTrue(exact.contains("-1"))
        let stale = AccountRowAccessibility(account: account, detail: "", interval: 1800, now: now.addingTimeInterval(1801)).label
        XCTAssertTrue(stale.contains(L10n.text("Messwert veraltet")))
        XCTAssertFalse(stale.contains("-1 seit"), "Stale data must not announce an actionable current change")
    }

    func testSeparateSignInActionOnlyAppearsForEnabledLoginRequiredSocialAccounts() {
        var account = SocialAccount(platform: .linkedin, url: "https://www.linkedin.com/in/example")
        account.lastStatus = .loginRequired
        func showsSignIn(_ value: SocialAccount) -> Bool {
            AccountRowAccessibility(account: value, detail: "", interval: 1800).showsSignIn
        }
        XCTAssertTrue(showsSignIn(account))
        account.enabled = false
        XCTAssertFalse(showsSignIn(account))
        account.enabled = true
        account.lastStatus = .extractionError
        XCTAssertFalse(showsSignIn(account))
        account.lastStatus = .loginRequired
        account.platform = .github
        XCTAssertFalse(showsSignIn(account))
        account.platform = .manual
        XCTAssertFalse(showsSignIn(account))
    }
}
