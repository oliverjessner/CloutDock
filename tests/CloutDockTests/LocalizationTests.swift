import Foundation
import XCTest
@testable import CloutDock

final class LocalizationTests: XCTestCase {
    private var originalLanguage = AppLanguage.system
    override func setUp() { originalLanguage = L10n.language }
    override func tearDown() { L10n.language = originalLanguage }

    func testSystemLanguageResolutionHonorsSupportedPreferenceOrder() {
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["es-MX", "de-AT"]), .spanish)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["fr-FR", "de_AT", "en-US"]), .german)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["en-GB"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: ["ja-JP"]), .english)
        XCTAssertEqual(AppLanguage.resolve(preferredLanguages: []), .english)
    }

    func testGermanAudienceCountsUseDotsFromOneThousandOnward() {
        L10n.language = .german
        for (value, expected) in [(0, "0"), (999, "999"), (1_000, "1.000"),
                                  (1_056, "1.056"), (4_326, "4.326"), (15_655, "15.655"),
                                  (23_277, "23.277"), (1_234_567, "1.234.567"), (-1_056, "-1.056")] {
            XCTAssertEqual(DisplayFormat.count(value), expected)
        }
        XCTAssertEqual(L10n.locale.identifier, "de_AT", "The count convention must not change date formatting.")
        L10n.language = .english
        XCTAssertEqual(DisplayFormat.count(23_277), "23,277")
        L10n.language = .spanish
        XCTAssertEqual(DisplayFormat.count(23_277), "23.277")
    }

    func testEveryBundledTranslationMatchesCatalogAndPreservesFormatArguments() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CloutDock/Localization")
        var catalogs: [AppLanguage: [String: String]] = [:]
        for language in [AppLanguage.german, .english, .spanish] {
            let file = root.appendingPathComponent(language.rawValue + ".lproj/Localizable.strings")
            catalogs[language] = try XCTUnwrap(PropertyListSerialization.propertyList(
                from: Data(contentsOf: file), format: nil) as? [String: String])
        }
        let source = try XCTUnwrap(catalogs[.german])
        XCTAssertGreaterThan(source.count, 200)
        for language in [AppLanguage.german, .english, .spanish] {
            let catalog = try XCTUnwrap(catalogs[language])
            XCTAssertEqual(Set(catalog.keys), Set(source.keys))
            for (key, value) in catalog {
                XCTAssertFalse(value.isEmpty, key)
                XCTAssertEqual(formatArguments(value), formatArguments(source[key]!), "\(language): \(key)")
                XCTAssertEqual(L10n.translated(key, language: language), value, "\(language): \(key)")
            }
        }
    }

    func testLegacyStateWithoutLanguageLoadsWithoutRewritingAccounts() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = StatePersistence(directory: directory)
        try persistence.prepareDirectory()
        let old = Data(#"{"version":1,"accounts":[],"refreshInterval":900,"showDockBadge":false}"#.utf8)
        try persistence.prepareDirectory()
        try old.write(to: persistence.legacyStateURL)
        let state = try persistence.load()
        XCTAssertNil(state.language)
        XCTAssertEqual(state.refreshInterval, 1_800)
        XCTAssertFalse(state.showDockBadge)
        XCTAssertEqual(try Data(contentsOf: persistence.legacyStateURL), old)
    }

    func testLanguageChangePersistsImmediatelyWithoutChangingMeasurements() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var account = SocialAccount(platform: .github, url: "https://github.com/example")
        account.samples = [AudienceSample(date: Date(timeIntervalSince1970: 1_790_000_000), count: 123_456,
                                         metric: .followers, approximate: false)]
        let persistence = StatePersistence(directory: directory)
        try persistence.save(SavedState(accounts: [account], refreshInterval: 1_800, showDockBadge: false, language: .german))
        let expected = account
        await MainActor.run {
            let store = AppStore(supportDirectory: directory)
            XCTAssertEqual(store.language, .german)
            store.setLanguage(.english)
            XCTAssertEqual(L10n.text("Einstellungen"), "Settings")
            XCTAssertEqual(store.menuBarTitle, "123,456·")
            store.setLanguage(.spanish)
            XCTAssertEqual(L10n.text("Einstellungen"), "Ajustes")
            XCTAssertEqual(DisplayFormat.count(123_456), "123.456")
            XCTAssertEqual(store.accounts, [expected])
            let restored = AppStore(supportDirectory: directory)
            XCTAssertEqual(restored.language, .spanish)
            XCTAssertEqual(restored.accounts, [expected])
            XCTAssertEqual(restored.refreshInterval, 1_800)
        }
        XCTAssertEqual(try persistence.load().language, .spanish)
        XCTAssertFalse(try persistence.load().showDockBadge)
    }

    func testFailedLanguageSaveRollsBackAndPreservesOriginalFile() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = StatePersistence(directory: directory)
        try persistence.save(SavedState(language: .german))
        let store = await MainActor.run { AppStore(supportDirectory: directory) }
        let corrupt = Data("preserve this broken state".utf8)
        try corrupt.write(to: persistence.stateURL)
        await MainActor.run {
            store.setLanguage(.spanish)
            XCTAssertEqual(store.language, .german)
            XCTAssertEqual(L10n.language, .german)
            XCTAssertNotNil(store.storageIssue)
        }
        XCTAssertEqual(try Data(contentsOf: persistence.stateURL), corrupt)
    }

    func testWorkerErrorCodesTranslateAndIgnoreUntrustedMessageText() throws {
        let invalid = try JSONDecoder().decode(WorkerMessage.self, from: Data(
            #"{"type":"error","code":"invalid_profile","message":"RAW SECRET TEXT"}"#.utf8))
        let unknown = try JSONDecoder().decode(WorkerMessage.self, from: Data(
            #"{"type":"error","code":"future_unknown_code","message":"RAW SECRET TEXT"}"#.utf8))
        let blocked = try JSONDecoder().decode(WorkerMessage.self, from: Data(
            #"{"type":"error","code":"login_blocked","message":"RAW SECRET TEXT"}"#.utf8))
        for language in [AppLanguage.german, .english, .spanish] {
            L10n.language = language
            XCTAssertEqual(invalid.localizedFailure.localizedDescription,
                           L10n.text("Bitte einen gültigen Profil- oder Kanalnamen für die ausgewählte Plattform verwenden."))
            XCTAssertEqual(unknown.localizedFailure.localizedDescription,
                           L10n.text("Der Vorgang konnte nicht abgeschlossen werden. Bitte später erneut versuchen."))
            XCTAssertEqual(blocked.localizedFailure.localizedDescription,
                           L10n.text("Die Plattform hat das Anmeldefenster blockiert. Bitte später erneut versuchen."))
            XCTAssertFalse(unknown.localizedFailure.localizedDescription.contains("RAW SECRET TEXT"))
        }
    }

    func testStatusRelativeTimeAndFormattedAccountNamesFollowLanguage() {
        let names: [(AppLanguage, String, String)] = [(.german, "Anmeldung erforderlich", "gerade eben"),
            (.english, "Sign-in required", "just now"), (.spanish, "Inicio de sesión necesario", "ahora mismo")]
        for (language, status, relative) in names {
            L10n.language = language
            XCTAssertEqual(InsightStatus.loginRequired.label, status)
            XCTAssertEqual(DisplayFormat.relative(Date()), relative)
            let rendered = L10n.text("Anmelden: %1$@", "person%name")
            XCTAssertTrue(rendered.contains("person%name"))
            XCTAssertFalse(rendered.contains("%1$@"))
        }
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockLocalization-\(UUID().uuidString)")
    }

    private func formatArguments(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:(\d+)\$)?(lld|@)"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).enumerated().map { index, match in
            let position = Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? String(index + 1)
            let type = String(text[Range(match.range(at: 2), in: text)!])
            return position + ":" + type
        }.sorted()
    }
}
