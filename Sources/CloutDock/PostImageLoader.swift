import Foundation
import ImageIO

/// No platform cookies, persistent downloads or unrestricted URL redirects.
/// Image processing runs off the UI actor and returns one small static frame.
actor PostImageLoader {
    static let shared = PostImageLoader()
    private let maximumBytes = 8 * 1024 * 1024
    private let configuration: @Sendable () -> URLSessionConfiguration

    init(configuration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }) {
        self.configuration = configuration
    }

    enum Failure: Error { case unavailable }

    func load(url: URL, platform: SocialPlatform) async throws -> Data {
        guard LatestPostURL.isSafeMedia(url.absoluteString, platform: platform) else { throw Failure.unavailable }
        let configuration = configuration()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        let redirects = PostImageRedirectPolicy(platform: platform)
        let session = URLSession(configuration: configuration, delegate: redirects, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let finalURL = http.url, LatestPostURL.isSafeMedia(finalURL.absoluteString, platform: platform),
              response.expectedContentLength <= maximumBytes else { throw Failure.unavailable }
        var data = Data()
        for try await byte in bytes {
            if data.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
            guard data.count < maximumBytes else { throw Failure.unavailable }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_000, height <= 16_000,
              width * height <= 16_000_000,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200,
              ] as CFDictionary) else { throw Failure.unavailable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw Failure.unavailable
        }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unavailable }
        return output as Data
    }
}

final class PostImageRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let platform: SocialPlatform
    init(platform: SocialPlatform) { self.platform = platform }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { LatestPostURL.isSafeMedia($0.absoluteString, platform: platform) } == true ? request : nil)
    }
}
