import Foundation
import XCTest
@testable import CloutDock

final class ProfileNamesTests: XCTestCase {
    func testDefaultNameRoutesAcrossEveryPlatform() throws {
        let cases: [(SocialPlatform, String)] = [
            (.instagram, "https://www.instagram.com/exampleuser"),
            (.tiktok, "https://www.tiktok.com/@exampleuser"),
            (.linkedin, "https://www.linkedin.com/in/exampleuser"),
            (.youtube, "https://www.youtube.com/@exampleuser"),
            (.x, "https://x.com/exampleuser"),
            (.threads, "https://www.threads.com/@exampleuser"),
            (.twitch, "https://www.twitch.tv/exampleuser"),
            (.github, "https://github.com/exampleuser"),
            (.telegram, "https://t.me/exampleuser"),
        ]
        XCTAssertEqual(cases.count, SocialPlatform.allCases.filter { $0 != .manual }.count)
        for (platform, expected) in cases {
            XCTAssertEqual(try platform.profileURL(for: "ExampleUser", kind: platform.defaultProfileKind), expected)
            XCTAssertEqual(try platform.profileURL(for: " \n@ExampleUser\t ", kind: platform.defaultProfileKind), expected)
        }
    }

    func testNamesCannotSmuggleAURLPathQueryOrEncodedIdentity() {
        let invalid = ["", " ", "@", "@@example", "https://example.com/name", "//example.com/name",
                       "example/", "example/name", "example\\name", "example?tab=followers",
                       "example#fragment", "example%2fname", "example name", "example\tname",
                       "example\u{0000}name", "example:name", "name@host"]
        for platform in SocialPlatform.allCases {
            for kind in platform.profileKinds {
                for name in invalid {
                    XCTAssertThrowsError(try platform.profileURL(for: name, kind: kind), "\(platform) \(kind) \(name)")
                }
            }
        }
        for (platform, name) in [(SocialPlatform.instagram, "accounts"), (.github, "login"),
                                  (.x, "home"), (.twitch, "directory"), (.telegram, "share")] {
            XCTAssertThrowsError(try platform.profileURL(for: name, kind: platform.defaultProfileKind))
        }
        XCTAssertThrowsError(try SocialPlatform.instagram.profileURL(for: "example", kind: .company))
        XCTAssertThrowsError(try SocialPlatform.linkedin.profileURL(for: "example", kind: .profile))
        XCTAssertThrowsError(try SocialPlatform.youtube.profileURL(for: "example", kind: .person))
    }

    func testTypedLinkedInAndYouTubeRoutesRoundTripWithoutIdentityChanges() throws {
        let cases: [(SocialPlatform, ProfileKind, String, String)] = [
            (.linkedin, .person, "Example-Person", "https://www.linkedin.com/in/example-person"),
            (.linkedin, .company, "Example-Co", "https://www.linkedin.com/company/example-co"),
            (.linkedin, .school, "Example-School", "https://www.linkedin.com/school/example-school"),
            (.linkedin, .showcase, "Example-Showcase", "https://www.linkedin.com/showcase/example-showcase"),
            (.youtube, .handle, "Köln", "https://www.youtube.com/@k%C3%B6ln"),
            (.youtube, .channel, "UCAbCdEfGh123", "https://www.youtube.com/channel/UCAbCdEfGh123"),
            (.youtube, .custom, "ExampleName", "https://www.youtube.com/c/examplename"),
            (.youtube, .user, "ExampleName", "https://www.youtube.com/user/examplename"),
        ]
        for (platform, kind, name, expected) in cases {
            let url = try platform.profileURL(for: name, kind: kind)
            XCTAssertEqual(url, expected)
            let identity = try platform.profileIdentity(from: url)
            XCTAssertEqual(identity.kind, kind)
            XCTAssertEqual(try platform.profileURL(for: identity.name, kind: identity.kind), expected)
            let account = SocialAccount(platform: platform, url: expected, label: "My existing label", enabled: false)
            let draft = AccountDraft(account: account)
            XCTAssertEqual(draft.editingID, account.id)
            XCTAssertEqual(draft.label, account.label)
            XCTAssertEqual(draft.profileKind, kind)
            XCTAssertEqual(try draft.platform.profileURL(for: draft.profileName, kind: draft.profileKind), account.url)
        }
    }

    func testEveryAcceptedURLFixtureCanBeEditedThroughNameFields() throws {
        struct Fixture: Decodable { let platform: SocialPlatform; let url: String; let canonical: String? }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixtures = try JSONDecoder().decode([Fixture].self,
            from: Data(contentsOf: root.appendingPathComponent("tests/fixtures/profile-urls.json")))
        for fixture in fixtures where fixture.canonical != nil {
            let identity = try fixture.platform.profileIdentity(from: fixture.url)
            XCTAssertEqual(try fixture.platform.profileURL(for: identity.name, kind: identity.kind), fixture.canonical, fixture.url)
        }
    }

    func testAddingSameNameWithAtAndDifferentCaseRemainsADuplicate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockNames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = SocialAccount(platform: .github, url: "https://github.com/exampleuser", enabled: false)
        try StatePersistence(directory: directory).save(SavedState(accounts: [existing]))
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        var draft = AccountDraft()
        draft.platform = .github
        draft.profileName = "@ExampleUser"
        do {
            try await store.save(draft)
            XCTFail("The constructed canonical URL must retain duplicate protection")
        } catch { XCTAssertEqual(error.localizedDescription, L10n.text("Dieser Account ist bereits hinzugefügt.")) }
        let saved = try StatePersistence(directory: directory).load()
        XCTAssertEqual(saved.accounts, [existing])
    }

    func testLabelOnlyEditPreservesLegacyRouteAndMeasurements() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockNames-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var existing = SocialAccount(platform: .youtube, url: "https://www.youtube.com/channel/UCAbCdEfGh123", enabled: false)
        existing.samples = [AudienceSample(date: Date(timeIntervalSince1970: 1_790_000_000), count: 42,
                                           metric: .subscribers, approximate: false)]
        try StatePersistence(directory: directory).save(SavedState(accounts: [existing]))
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        var draft = AccountDraft(account: existing)
        draft.label = "New label"
        try await store.save(draft)
        let updated = try StatePersistence(directory: directory).load().accounts[0]
        XCTAssertEqual(updated.id, existing.id)
        XCTAssertEqual(updated.url, existing.url)
        XCTAssertEqual(updated.samples, existing.samples)
        XCTAssertFalse(updated.enabled)
        XCTAssertEqual(updated.label, "New label")
    }
}
