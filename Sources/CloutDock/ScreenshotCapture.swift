import AppKit
import SwiftUI

enum ScreenshotID: String, CaseIterable, Codable {
    case overview, settings
    var filename: String { rawValue + ".png" }
}

struct ScreenshotRequest: Equatable {
    var outputDirectory: URL
    var views: [ScreenshotID]

    /// Parse before creating NSApplication, a store, or any directories.
    static func parse(arguments: [String]) throws -> ScreenshotRequest? {
        guard arguments.contains("--capture-screenshots") else {
            if arguments.contains(where: { $0.hasPrefix("--capture-screenshots=") || $0 == "--output-dir" || $0 == "--only" }) {
                throw ScreenshotCaptureError.invalidArguments
            }
            return nil
        }
        var output: String?, selected: [ScreenshotID]?, sawFlag = false
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--capture-screenshots":
                guard !sawFlag else { throw ScreenshotCaptureError.invalidArguments }
                sawFlag = true
            case "--output-dir":
                guard output == nil, index + 1 < arguments.count else { throw ScreenshotCaptureError.invalidArguments }
                index += 1
                output = arguments[index]
            case "--only":
                guard selected == nil, index + 1 < arguments.count else { throw ScreenshotCaptureError.invalidArguments }
                index += 1
                let values = arguments[index].split(separator: ",", omittingEmptySubsequences: false)
                let ids = values.compactMap { ScreenshotID(rawValue: String($0)) }
                guard !ids.isEmpty, ids.count == values.count, Set(ids).count == ids.count else {
                    throw ScreenshotCaptureError.invalidArguments
                }
                selected = ids
            default: throw ScreenshotCaptureError.invalidArguments
            }
            index += 1
        }
        guard let output, output.hasPrefix("/"), output != "/",
              output.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ScreenshotCaptureError.invalidArguments
        }
        // Validate parent segments before Foundation normalizes a file URL:
        // macOS aliases such as /tmp can otherwise change what /tmp/.. means.
        guard !output.split(separator: "/").contains("..") else {
            throw ScreenshotCaptureError.invalidArguments
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true).standardizedFileURL
        guard directory.path != "/" else { throw ScreenshotCaptureError.invalidArguments }
        let ids = selected.map(Set.init) ?? Set(ScreenshotID.allCases)
        return ScreenshotRequest(outputDirectory: directory, views: ScreenshotID.allCases.filter { ids.contains($0) })
    }
}

enum ScreenshotCaptureError: LocalizedError {
    case invalidArguments, invalidOutputDirectory, fixtureFailed, renderFailed, writeFailed
    var errorDescription: String? {
        switch self {
        case .invalidArguments:
            return "Usage: CloutDock --capture-screenshots --output-dir /absolute/directory [--only overview,settings]"
        case .invalidOutputDirectory: return "The screenshot output must be a writable directory, not a file or symbolic link."
        case .fixtureFailed: return "The isolated screenshot fixture could not be prepared."
        case .renderFailed: return "The native screenshot view could not be rendered."
        case .writeFailed: return "The screenshot PNG could not be written."
        }
    }
    var exitCode: Int32 { if case .invalidArguments = self { return 64 }; return 1 }
}

struct ScreenshotOutput: Codable, Equatable {
    let id: ScreenshotID
    let file: String
    let width: Int
    let height: Int
}

struct ScreenshotManifest: Encodable {
    let screenshots: [ScreenshotOutput]
    let scale = 2
}

/// Fictional demonstration identities and measurements, never fetched from any
/// service. Stable IDs, timestamps and counts keep generated product images
/// independent of the user's accounts, cookies and measurement history.
enum ScreenshotFixture {
    static let referenceDate = ISO8601DateFormatter().date(from: "2026-12-07T10:30:00Z")!
    static let timeZone = TimeZone(identifier: "Europe/Vienna")!

    static func savedState() -> SavedState {
        let measured = referenceDate.addingTimeInterval(-120)
        let examples: [(SocialPlatform, String, Int, Int)] = [
            (.instagram, "https://www.instagram.com/demo_creator", 1250, 20),
            (.tiktok, "https://www.tiktok.com/@demo_creator", 15400, 115),
            (.youtube, "https://www.youtube.com/@demo_creator", 8140, 40),
        ]
        let accounts = examples.enumerated().map { index, example in
            SocialAccount(id: String(format: "00000000-0000-4000-8000-%012d", index + 1),
                platform: example.0, url: example.1, label: "Demo Creator", samples: [
                    AudienceSample(date: measured.addingTimeInterval(-3600), count: example.2 - example.3,
                        metric: example.0.metric, approximate: false, source: "screenshot-demo"),
                    AudienceSample(date: measured, count: example.2,
                        metric: example.0.metric, approximate: false, source: "screenshot-demo"),
                ], lastAttemptAt: measured, lastStatus: .available, lastAttemptProducedCount: true)
        }
        return SavedState(accounts: accounts, refreshInterval: 21_600,
            lastRefreshFinishedAt: referenceDate.addingTimeInterval(-60), language: .german)
    }

    static func totals(for saved: SavedState) -> [RefreshTotal] {
        let cohort = TotalTrend.cohortKey(accounts: saved.accounts)
        return [
            RefreshTotal(id: "10000000-0000-4000-8000-000000000001",
                completedAt: referenceDate.addingTimeInterval(-3660), cohortKey: cohort, count: 24615),
            RefreshTotal(id: "10000000-0000-4000-8000-000000000002",
                completedAt: referenceDate.addingTimeInterval(-60), cohortKey: cohort, count: 24790),
        ]
    }
}

@MainActor
enum ScreenshotCapture {
    static let size = NSSize(width: 640, height: 690)
    static let pixelWidth = 1280
    static let pixelHeight = 1380

    static func capture(_ request: ScreenshotRequest,
                        temporaryRoot: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotManifest {
        guard request.outputDirectory.isFileURL, request.outputDirectory.path.hasPrefix("/"),
              request.outputDirectory.path != "/", !request.views.isEmpty,
              Set(request.views).count == request.views.count else { throw ScreenshotCaptureError.invalidArguments }
        try prepareOutputDirectory(request.outputDirectory)
        // This is a separate CLI process. The normal delegate, status item,
        // startup timer and engine operations are never constructed or started.
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        return try withEnvironment {
            try withFixtureStore(temporaryRoot: temporaryRoot) { store in
                var outputs: [ScreenshotOutput] = []
                for id in request.views {
                    store.showingSettings = id == .settings
                    let data = try render(store: store)
                    do { try data.write(to: request.outputDirectory.appendingPathComponent(id.filename), options: .atomic) }
                    catch { throw ScreenshotCaptureError.writeFailed }
                    outputs.append(ScreenshotOutput(id: id, file: id.filename, width: pixelWidth, height: pixelHeight))
                }
                return ScreenshotManifest(screenshots: outputs)
            }
        }
    }

    static func withEnvironment<T>(_ operation: () throws -> T) rethrows -> T {
        let language = L10n.language, timezone = NSTimeZone.default
        L10n.language = .german
        NSTimeZone.default = ScreenshotFixture.timeZone
        defer { L10n.language = language; NSTimeZone.default = timezone }
        return try DisplayClock.$referenceDate.withValue(ScreenshotFixture.referenceDate) {
            try DisplayClock.$timeZone.withValue(ScreenshotFixture.timeZone, operation: operation)
        }
    }

    static func withFixtureStore<T>(temporaryRoot: URL, _ operation: (AppStore) throws -> T) throws -> T {
        let directory = temporaryRoot.appendingPathComponent("CloutDock-Screenshot-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]) }
        catch { throw ScreenshotCaptureError.fixtureFailed }
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = StatePersistence(directory: directory)
        let saved = ScreenshotFixture.savedState()
        do {
            for total in ScreenshotFixture.totals(for: saved) { try persistence.save(saved, refreshTotal: total) }
        } catch { throw ScreenshotCaptureError.fixtureFailed }
        // Explicit injection takes precedence over inherited CLOUTDOCK_DATA_DIR.
        let language = L10n.language
        defer { L10n.language = language }
        let store = AppStore(supportDirectory: directory)
        defer { store.shutdown() }
        guard store.storageIssue == nil else { throw ScreenshotCaptureError.fixtureFailed }
        return try operation(store)
    }

    private static func prepareOutputDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        do {
            if manager.fileExists(atPath: directory.path) {
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else { throw ScreenshotCaptureError.invalidOutputDirectory }
            } else {
                try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
        } catch { throw ScreenshotCaptureError.invalidOutputDirectory }
    }

    private static func render(store: AppStore) throws -> Data {
        let appearance = NSAppearance(named: .darkAqua)
        let root = DashboardView(onClose: {}, onQuit: {})
            .environmentObject(store)
            .environment(\.locale, Locale(identifier: "de_AT"))
            .environment(\.timeZone, ScreenshotFixture.timeZone)
            .environment(\.colorScheme, .dark)
            .transaction { $0.disablesAnimations = true }
            .frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: root)
        host.appearance = appearance
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.appearance = appearance
        window.backgroundColor = NSColor(srgbRed: 0.06, green: 0.07, blue: 0.09, alpha: 1)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        // Lay out and paint only this private view tree. No window is ordered
        // onscreen, no desktop image is read and no screen-capture API is used.
        for _ in 0..<20 {
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            host.needsDisplay = true
            host.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelWidth, pixelsHigh: pixelHeight,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw ScreenshotCaptureError.renderFailed }
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let image = bitmap.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                  bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw ScreenshotCaptureError.renderFailed
        }
        // An opaque, fixed backing replaces only the unavailable desktop behind
        // the native glass material; all app controls/assets come from the view.
        context.setFillColor(CGColor(colorSpace: space, components: [0.06, 0.07, 0.09, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        guard hasRenderablePixels(context), let final = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: final).representation(using: .png, properties: [:]) else {
            throw ScreenshotCaptureError.renderFailed
        }
        return data
    }

    /// Validate our RGBA bitmap before a caller can install a release image.
    /// Quantization ignores tiny color noise; a blank opaque backing cannot
    /// satisfy the content test. Sampling is bounded independently of view data.
    static func hasRenderablePixels(_ context: CGContext) -> Bool {
        guard context.width > 0, context.height > 0, context.bitsPerPixel == 32, context.bitsPerComponent == 8,
              context.bytesPerRow >= context.width * 4, context.alphaInfo == .premultipliedLast,
              context.bitmapInfo.contains(.byteOrder32Big), let data = context.data else { return false }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var colors = Set<UInt16>(), opaque = 0, bright = 0, sampled = 0
        for y in stride(from: 0, to: context.height, by: 11) {
            for x in stride(from: 0, to: context.width, by: 11) {
                let offset = y * context.bytesPerRow + x * 4
                let red = UInt16(bytes[offset]), green = UInt16(bytes[offset + 1]), blue = UInt16(bytes[offset + 2])
                colors.insert(((red >> 3) << 10) | ((green >> 3) << 5) | (blue >> 3))
                if bytes[offset + 3] >= 250 { opaque += 1 }
                if max(red, green, blue) > 166 && red + green + blue > 459 { bright += 1 }
                sampled += 1
            }
        }
        return sampled > 0 && colors.count > 32 && bright > 8 && Double(opaque) / Double(sampled) > 0.99
    }
}
