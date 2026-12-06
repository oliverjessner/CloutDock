import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import CloutDock

private final class ImageFixtureState: @unchecked Sendable {
    enum Response {
        case body(Data, headers: [String: String], status: Int = 200, finalURL: URL? = nil)
        case pending
    }
    private let lock = NSLock()
    private var response: Response = .body(Data(), headers: [:])
    private var received: [URLRequest] = []
    private var stopped = 0
    private var generation = UUID()
    private var pendingStarted = false

    func reset(_ response: Response) {
        lock.lock(); defer { lock.unlock() }
        self.response = response
        received = []
        stopped = 0
        generation = UUID()
        pendingStarted = false
    }

    func begin(_ request: URLRequest) -> (Response, UUID) {
        lock.lock(); defer { lock.unlock() }
        received.append(request)
        return (response, generation)
    }

    func didStartPending(_ generation: UUID) {
        lock.lock(); defer { lock.unlock() }
        if self.generation == generation { pendingStarted = true }
    }
    func stop(_ generation: UUID?) {
        lock.lock(); defer { lock.unlock() }
        if generation == self.generation { stopped += 1 }
    }
    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return received }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stopped }
    var hasPendingTransport: Bool { lock.lock(); defer { lock.unlock() }; return pendingStarted }
}

/// Intercepts the real URLSession client at a trusted CDN hostname. No fixture
/// request reaches DNS, a socket, the shared cookie jar or a persistent cache.
private final class ImageFixtureProtocol: URLProtocol, @unchecked Sendable {
    static let state = ImageFixtureState()
    private var generation: UUID?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (response, generation) = Self.state.begin(request)
        self.generation = generation
        switch response {
        case let .body(data, headers, status, finalURL):
            let response = HTTPURLResponse(url: finalURL ?? request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .pending:
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            Self.state.didStartPending(generation)
        }
    }

    override func stopLoading() { Self.state.stop(generation) }
}

final class PostImageLoaderTests: XCTestCase {
    private let url = URL(string: "https://pbs.twimg.com/media/local-fixture.png")!

    private func loader() -> PostImageLoader {
        PostImageLoader(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ImageFixtureProtocol.self]
            return configuration
        })
    }

    private func image(width: Int, height: Int, red: CGFloat = 1, blue: CGFloat = 0) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func encoded(_ images: [CGImage], type: String = "public.png") throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(destination, image, nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func decoded(_ data: Data) throws -> (CGImageSource, CGImage) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (source, image)
    }

    private func assertUnavailable(_ loader: PostImageLoader, url: URL? = nil,
                                   file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await loader.load(url: url ?? self.url, platform: .x)
            XCTFail("Expected the image client to reject this fixture", file: file, line: line)
        } catch is PostImageLoader.Failure {
            // This is the client's validation failure, rather than a fixture's
            // missing transport or some unrelated URLSession startup failure.
        } catch {
            XCTFail("Unexpected failure: \(error)", file: file, line: line)
        }
    }

    func testStillImageIsReencodedAsAStaticBoundedPNG() async throws {
        let input = try encoded([image(width: 2400, height: 1200)])
        ImageFixtureProtocol.state.reset(.body(input, headers: ["Content-Type": "image/png"]))
        let output = try await loader().load(url: url, platform: .x)
        let (source, thumbnail) = try decoded(output)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        XCTAssertEqual(thumbnail.width, 1200)
        XCTAssertEqual(thumbnail.height, 600)
        XCTAssertLessThan(output.count, input.count)
        XCTAssertEqual(ImageFixtureProtocol.state.requests.count, 1)
        XCTAssertEqual(ImageFixtureProtocol.state.requests.first?.value(forHTTPHeaderField: "Accept"), "image/*")
    }

    func testAnimatedGIFUsesOnlyItsFirstStaticFrame() async throws {
        let input = try encoded([image(width: 20, height: 20), image(width: 20, height: 20, red: 0, blue: 1)],
            type: "com.compuserve.gif")
        let original = try XCTUnwrap(CGImageSourceCreateWithData(input as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(original), 2)
        ImageFixtureProtocol.state.reset(.body(input, headers: ["Content-Type": "image/gif"]))
        let (source, frame) = try decoded(await loader().load(url: url, platform: .x))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
            bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(pixel[0], 200, "The first red frame must be displayed")
        XCTAssertLessThan(pixel[2], 30, "The second blue frame must never animate")
    }

    func testHTMLAndNonSuccessfulResponsesAreNotDisplayedAsImages() async throws {
        let loader = loader()
        ImageFixtureProtocol.state.reset(.body(Data("<html><script>external()</script></html>".utf8),
            headers: ["Content-Type": "image/png"]))
        await assertUnavailable(loader)
        ImageFixtureProtocol.state.reset(.body(try encoded([image(width: 10, height: 10)]),
            headers: ["Content-Type": "image/png"], status: 403))
        await assertUnavailable(loader)
    }

    func testDeclaredAndStreamedBodyLimitsRejectAnOtherwiseValidImage() async throws {
        let loader = loader()
        let input = try encoded([image(width: 10, height: 10)])
        ImageFixtureProtocol.state.reset(.body(input, headers: ["Content-Length": String(8 * 1024 * 1024 + 1)]))
        await assertUnavailable(loader)
        var padded = input
        padded.append(Data(repeating: 0, count: 8 * 1024 * 1024 + 1 - input.count))
        // ImageIO still recognizes this valid PNG with trailing bytes. Rejection
        // must come from the streamed byte budget, not an invalid image header.
        XCTAssertNoThrow(try decoded(padded))
        ImageFixtureProtocol.state.reset(.body(padded, headers: ["Content-Type": "image/png"]))
        await assertUnavailable(loader)
    }

    func testImageDimensionsAndDecodedPixelBudgetAreBoundedBeforeThumbnailing() async throws {
        let loader = loader()
        for (width, height) in [(5000, 4000), (16001, 1)] {
            let input = try encoded([image(width: width, height: height)])
            let (_, original) = try decoded(input)
            XCTAssertEqual(original.width, width)
            XCTAssertEqual(original.height, height)
            XCTAssertLessThan(input.count, 8 * 1024 * 1024)
            ImageFixtureProtocol.state.reset(.body(input, headers: ["Content-Type": "image/png"]))
            await assertUnavailable(loader)
        }
    }

    func testUnsafeOriginalIsRejectedBeforeStartingAnyTransport() async throws {
        ImageFixtureProtocol.state.reset(.body(try encoded([image(width: 10, height: 10)]), headers: [:]))
        for value in ["http://pbs.twimg.com/media/a.png", "https://evil.example/a.png",
                      "https://127.0.0.1/a.png", "https://pbs.twimg.com@evil.example/a.png"] {
            await assertUnavailable(loader(), url: try XCTUnwrap(URL(string: value)))
        }
        XCTAssertTrue(ImageFixtureProtocol.state.requests.isEmpty)
    }

    func testRedirectPolicyRefusesUnsafeDestinationsAndAllowsThePlatformsCDN() throws {
        // URLProtocol redirection callbacks are unsupported by some Foundation
        // implementations, so exercise the actual session delegate directly on
        // an unresumed task. No redirect target is ever contacted.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil))
        let policy = PostImageRedirectPolicy(platform: .x)
        for value in ["http://pbs.twimg.com/a.png", "https://evil.example/a.png", "https://127.0.0.1/a.png",
                      "https://pbs.twimg.com.evil.example/a.png", "https://cdninstagram.com/a.png"] {
            let request = URLRequest(url: try XCTUnwrap(URL(string: value)))
            var result: URLRequest?
            policy.urlSession(session, task: task, willPerformHTTPRedirection: response,
                newRequest: request, completionHandler: { result = $0 })
            XCTAssertNil(result, value)
        }
        let safe = URLRequest(url: URL(string: "https://video.twimg.com/static-preview.png")!)
        var result: URLRequest?
        policy.urlSession(session, task: task, willPerformHTTPRedirection: response,
            newRequest: safe, completionHandler: { result = $0 })
        XCTAssertEqual(result?.url, safe.url)
    }

    func testUnexpectedFinalResponseURLCannotBypassTheRedirectGuard() async throws {
        ImageFixtureProtocol.state.reset(.body(try encoded([image(width: 10, height: 10)]), headers: [:],
            finalURL: URL(string: "https://evil.example/a.png")!))
        await assertUnavailable(loader())
        XCTAssertEqual(ImageFixtureProtocol.state.requests.count, 1)
    }

    func testInjectedSessionStillCannotUseCookiesOrCachedDownloads() async throws {
        let input = try encoded([image(width: 10, height: 10)])
        let transient = URLSessionConfiguration.ephemeral
        let cookies = try XCTUnwrap(transient.httpCookieStorage)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.domain: "pbs.twimg.com", .path: "/", .name: "fixture_cookie", .value: "never-send"]))
        cookies.setCookie(cookie)
        let cache = URLCache(memoryCapacity: 1024 * 1024, diskCapacity: 0, diskPath: nil)
        let stale = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "max-age=3600", "Content-Type": "text/html"]))
        cache.storeCachedResponse(CachedURLResponse(response: stale, data: Data("<html>cached</html>".utf8)), for: URLRequest(url: url))
        let loader = PostImageLoader(configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ImageFixtureProtocol.self]
            configuration.httpCookieStorage = cookies
            configuration.httpShouldSetCookies = true
            configuration.urlCache = cache
            return configuration
        })
        ImageFixtureProtocol.state.reset(.body(input, headers: ["Content-Type": "image/png",
            "Set-Cookie": "new_fixture_cookie=never-store; Path=/; Secure", "Cache-Control": "max-age=3600"]))
        _ = try await loader.load(url: url, platform: .x)
        _ = try await loader.load(url: url, platform: .x)
        XCTAssertEqual(ImageFixtureProtocol.state.requests.count, 2)
        XCTAssertTrue(ImageFixtureProtocol.state.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        XCTAssertEqual(cookies.cookies?.map(\.name), ["fixture_cookie"])
    }

    func testCancellationStopsThePendingImageRequest() async throws {
        ImageFixtureProtocol.state.reset(.pending)
        let loader = loader()
        let load = Task { try await loader.load(url: url, platform: .x) }
        defer { load.cancel() }
        let deadline = Date().addingTimeInterval(3)
        while !ImageFixtureProtocol.state.hasPendingTransport && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(ImageFixtureProtocol.state.hasPendingTransport)
        XCTAssertEqual(ImageFixtureProtocol.state.requests.count, 1)
        load.cancel()
        do {
            _ = try await load.value
            XCTFail("A cancelled image request must not return a preview")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        // URLSession delivers its async completion independently of the
        // URLProtocol stop callback. Wait for actual transport cleanup before
        // asserting it or allowing the next fixture to reset shared state.
        let stopDeadline = Date().addingTimeInterval(3)
        while ImageFixtureProtocol.state.stopCount == 0 && Date() < stopDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThan(ImageFixtureProtocol.state.stopCount, 0)
    }
}
