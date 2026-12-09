import AppKit
import Darwin
import XCTest
@testable import CloutDock

final class ScreenshotCaptureTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("CloutDockScreenshotTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testScreenshotArgumentsLeaveNormalStartupAloneAndSelectOnlyKnownViews() throws {
        XCTAssertNil(try ScreenshotRequest.parse(arguments: []))
        XCTAssertNil(try ScreenshotRequest.parse(arguments: ["-psn_0_12345"]))
        let all = try XCTUnwrap(ScreenshotRequest.parse(arguments: ["--capture-screenshots", "--output-dir", "/tmp/native-shots"]))
        XCTAssertEqual(all.views, [.overview, .settings])
        XCTAssertEqual(all.outputDirectory.path, "/tmp/native-shots")
        let subset = try XCTUnwrap(ScreenshotRequest.parse(arguments: ["--capture-screenshots", "--only", "settings", "--output-dir", "/tmp/native-shots"]))
        XCTAssertEqual(subset.views.map(\.filename), ["settings.png"])
        let reversed = try XCTUnwrap(ScreenshotRequest.parse(arguments: ["--capture-screenshots", "--only", "settings,overview", "--output-dir", "/tmp/native-shots"]))
        XCTAssertEqual(reversed.views, [.overview, .settings], "Stable output order is independent of option order")
    }

    func testInvalidArgumentsFailWithoutCreatingAnyOutputOrFixtureState() throws {
        let root = try temporaryDirectory(), output = root.appendingPathComponent("must-not-exist")
        let cases: [[String]] = [
            ["--capture-screenshots"],
            ["--capture-screenshots", "--output-dir", "relative"],
            ["--capture-screenshots", "--output-dir", "/"],
            ["--capture-screenshots", "--output-dir", "/tmp/.."],
            ["--capture-screenshots", "--output-dir", "/tmp/./.."],
            ["--capture-screenshots", "--output-dir", "/tmp/nested/../.."],
            ["--capture-screenshots", "--output-dir", "/tmp/../native-shots"],
            ["--capture-screenshots", "--output-dir", output.path, "--only", "unknown"],
            ["--capture-screenshots", "--output-dir", output.path, "--only", "overview,"],
            ["--capture-screenshots", "--output-dir", output.path, "--only", "overview,overview"],
            ["--capture-screenshots", "--output-dir", output.path, "--only", "settings", "--only", "overview"],
            ["--capture-screenshots", "--capture-screenshots", "--output-dir", output.path],
            ["--capture-screenshots", "--output-dir", output.path, "--unknown"],
            ["--output-dir", output.path],
            ["--capture-screenshots=true", "--output-dir", output.path],
        ]
        for arguments in cases {
            XCTAssertThrowsError(try ScreenshotRequest.parse(arguments: arguments), "Arguments: \(arguments)") { error in
                guard let failure = error as? ScreenshotCaptureError, case .invalidArguments = failure else {
                    return XCTFail("Expected invalidArguments for \(arguments), got \(error)")
                }
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testFixtureDataIsFictionalStableValidatedAndUsesTheCorrectAudienceMetric() throws {
        let first = ScreenshotFixture.savedState(), second = ScreenshotFixture.savedState()
        try StatePersistence.validate(first)
        XCTAssertEqual(first.accounts, second.accounts)
        XCTAssertEqual(first.accounts.count, 3)
        XCTAssertEqual(first.accounts.compactMap(\.latest).map(\.count).reduce(0, +), 24790)
        XCTAssertEqual(first.language, .german)
        XCTAssertTrue(first.accounts.allSatisfy { $0.url.contains("demo_creator") && !$0.useSession && $0.samples.count == 2 })
        XCTAssertTrue(first.accounts.allSatisfy { account in account.samples.allSatisfy { $0.metric == account.platform.metric } })
        XCTAssertTrue(first.latestPosts.isEmpty)
        XCTAssertTrue(first.repositories.isEmpty)
        XCTAssertEqual(ScreenshotFixture.totals(for: first), ScreenshotFixture.totals(for: second))
    }

    @MainActor
    func testCaptureClockScopeKeepsFixturesFreshAndRestoresLanguageTimezoneAndClock() throws {
        let language = L10n.language, timezone = NSTimeZone.default
        let initialClock = DisplayClock.referenceDate, initialDisplayZone = DisplayClock.timeZone
        let previousClock = Date(timeIntervalSince1970: 123)
        DisplayClock.$referenceDate.withValue(previousClock) {
            let previousZone = TimeZone(secondsFromGMT: -3600)!
            DisplayClock.$timeZone.withValue(previousZone) {
                ScreenshotCapture.withEnvironment {
                    XCTAssertEqual(DisplayClock.now, ScreenshotFixture.referenceDate)
                    XCTAssertEqual(DisplayClock.timeZone, ScreenshotFixture.timeZone)
                    XCTAssertEqual(L10n.language, .german)
                    XCTAssertEqual(NSTimeZone.default.identifier, "Europe/Vienna")
                    let fixture = ScreenshotFixture.savedState()
                    XCTAssertTrue(fixture.accounts.allSatisfy { !$0.isStale(interval: fixture.refreshInterval) })
                    XCTAssertEqual(TotalTrend.evaluate(totals: ScreenshotFixture.totals(for: fixture), accounts: fixture.accounts,
                        interval: fixture.refreshInterval, isRefreshing: false), .up)
                    XCTAssertEqual(DisplayFormat.relative(ScreenshotFixture.referenceDate), L10n.text("gerade eben"))
                    XCTAssertTrue(DisplayFormat.timestamp(ScreenshotFixture.referenceDate).contains("11:30"))
                }
                XCTAssertEqual(DisplayClock.timeZone, previousZone)
            }
            XCTAssertEqual(DisplayClock.now, previousClock)
        }
        XCTAssertEqual(DisplayClock.referenceDate, initialClock)
        XCTAssertEqual(DisplayClock.timeZone, initialDisplayZone)
        XCTAssertEqual(L10n.language, language)
        XCTAssertEqual(NSTimeZone.default, timezone)
    }

    @MainActor
    func testFixtureStoreIgnoresInheritedUserDataDirectoryAndRemovesItsPrivateWorkspace() throws {
        let root = try temporaryDirectory(), sentinel = root.appendingPathComponent("untouched-user-data")
        try FileManager.default.createDirectory(at: sentinel, withIntermediateDirectories: false)
        let marker = sentinel.appendingPathComponent("cloutdock.sqlite"), markerData = Data("not a real user database".utf8)
        try markerData.write(to: marker)
        let old = getenv("CLOUTDOCK_DATA_DIR").map { String(cString: $0) }
        setenv("CLOUTDOCK_DATA_DIR", sentinel.path, 1)
        defer {
            if let old { setenv("CLOUTDOCK_DATA_DIR", old, 1) } else { unsetenv("CLOUTDOCK_DATA_DIR") }
        }
        var fixtureDirectory: URL?
        try ScreenshotCapture.withEnvironment {
            try ScreenshotCapture.withFixtureStore(temporaryRoot: root) { store in
                fixtureDirectory = store.supportDirectory
                XCTAssertNotEqual(store.supportDirectory, sentinel)
                XCTAssertEqual(store.supportDirectory.deletingLastPathComponent().path, root.path)
                let attributes = try FileManager.default.attributesOfItem(atPath: store.supportDirectory.path)
                XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
                XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionDirectory.path))
                XCTAssertNil(store.storageIssue)
                XCTAssertFalse(store.isBusy)
                XCTAssertEqual(store.total, 24790)
                XCTAssertTrue(store.accounts.allSatisfy { !$0.isStale(interval: store.refreshInterval) })
                XCTAssertEqual(store.nextRefreshAt, ScreenshotFixture.savedState().lastRefreshFinishedAt?.addingTimeInterval(21600))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(fixtureDirectory).path))
        XCTAssertEqual(try Data(contentsOf: marker), markerData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sentinel.path), ["cloutdock.sqlite"])
    }

    @MainActor
    func testProductionRasterGuardRejectsBlankAndTransparentCaptures() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        func bitmap() throws -> CGContext {
            try XCTUnwrap(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        }
        let blank = try bitmap()
        blank.setFillColor(CGColor(colorSpace: space, components: [0.06, 0.07, 0.09, 1])!)
        blank.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        XCTAssertFalse(ScreenshotCapture.hasRenderablePixels(blank))
        blank.setFillColor(CGColor(colorSpace: space, components: [1, 1, 1, 1])!)
        blank.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        XCTAssertFalse(ScreenshotCapture.hasRenderablePixels(blank), "Bright but flat images are also invalid")
        let colorful = try bitmap(), transparent = try bitmap(), darkGradient = try bitmap()
        let buffers: [(CGContext, CGFloat)] = [(colorful, 1), (transparent, 0.5)]
        for row in 0..<16 {
            for column in 0..<16 {
                for (context, alpha) in buffers {
                    context.setFillColor(CGColor(colorSpace: space,
                        components: [CGFloat(column) / 15, CGFloat(row) / 15, 0.3, alpha])!)
                    context.fill(CGRect(x: CGFloat(column * 16), y: CGFloat(row * 16), width: 16, height: 16))
                }
                darkGradient.setFillColor(CGColor(colorSpace: space,
                    components: [0.02 + CGFloat(column) / 15 * 0.28, 0.02 + CGFloat(row) / 15 * 0.28, 0.1, 1])!)
                darkGradient.fill(CGRect(x: CGFloat(column * 16), y: CGFloat(row * 16), width: 16, height: 16))
            }
        }
        XCTAssertTrue(ScreenshotCapture.hasRenderablePixels(colorful))
        XCTAssertFalse(ScreenshotCapture.hasRenderablePixels(transparent))
        XCTAssertFalse(ScreenshotCapture.hasRenderablePixels(darkGradient), "The dark gradient alone does not establish that text/controls rendered")
    }

    @MainActor
    func testNativeViewsProduceDistinctOpaqueNonblankTwoTimesPNGs() throws {
        let root = try temporaryDirectory(), output = root.appendingPathComponent("output")
        let application = NSApplication.shared, oldPolicy = NSApplication.shared.activationPolicy()
        defer { application.setActivationPolicy(oldPolicy) }
        let manifest = try ScreenshotCapture.capture(ScreenshotRequest(outputDirectory: output, views: [.overview, .settings]), temporaryRoot: root)
        XCTAssertEqual(manifest.screenshots.map(\.file), ["overview.png", "settings.png"])
        var files: [Data] = []
        for item in manifest.screenshots {
            let data = try Data(contentsOf: output.appendingPathComponent(item.file))
            files.append(data)
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            XCTAssertEqual(image.pixelsWide, 1280)
            XCTAssertEqual(image.pixelsHigh, 1380)
            var colors = Set<String>(), opaque = 0, sampled = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 23) {
                for x in stride(from: 0, to: image.pixelsWide, by: 23) {
                    let color = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    sampled += 1
                    if color.alphaComponent > 0.99 { opaque += 1 }
                    colors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255))")
                }
            }
            XCTAssertGreaterThan(colors.count, 32, "A solid/empty render must not become a release screenshot")
            XCTAssertGreaterThan(Double(opaque) / Double(sampled), 0.99)
        }
        XCTAssertNotEqual(files[0], files[1], "Settings must render its actual route, not a second overview or blank view")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["output"])
    }
}
