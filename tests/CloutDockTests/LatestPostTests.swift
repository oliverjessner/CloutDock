import Foundation
import XCTest
@testable import CloutDock

final class LatestPostTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_800_000_000.125)
    private func account(_ platform: SocialPlatform = .x) -> SocialAccount {
        let paths: [SocialPlatform: String] = [.x: "https://x.com/example", .instagram: "https://www.instagram.com/example",
            .threads: "https://www.threads.com/@example", .tiktok: "https://www.tiktok.com/@example",
            .linkedin: "https://www.linkedin.com/in/example"]
        return SocialAccount(platform: platform, url: paths[platform]!)
    }
    private func post() -> LatestPost {
        LatestPost(id: "123", platform: .x, url: "https://x.com/example/status/123", authorHandle: "example",
                   text: "A plain text caption", publishedAt: date, source: "embedded-json")
    }

    func testCentralCapabilitiesKeepGitHubAndUnsupportedAccountsOutOfPostExtraction() {
        for platform in SocialPlatform.allCases {
            XCTAssertEqual(platform.supportsLatestPost, [.instagram, .tiktok, .threads, .x, .linkedin, .youtube].contains(platform))
            XCTAssertEqual(platform.supportsAccountDetail, platform == .github || platform.supportsLatestPost)
        }
    }

    func testFivePlatformPostIdentitiesRequireTheRequestedAccountAndMatchingPostID() throws {
        let posts = [
            LatestPost(id: "ABC_1", platform: .instagram, url: "https://www.instagram.com/p/ABC_1/", authorHandle: "example"),
            LatestPost(id: "123", platform: .tiktok, url: "https://www.tiktok.com/@example/video/123"),
            LatestPost(id: "ABC_1", platform: .threads, url: "https://www.threads.com/@example/post/ABC_1"),
            post(),
            LatestPost(id: "activity:123", platform: .linkedin, url: "https://www.linkedin.com/feed/update/urn:li:activity:123/", authorHandle: "in/example"),
        ]
        for value in posts { XCTAssertEqual(try value.validated(for: account(value.platform)), value) }
        var foreign = post(); foreign.authorHandle = "another"
        XCTAssertThrowsError(try foreign.validated(for: account()))
        foreign = post(); foreign.url = "https://x.com/another/status/123"
        XCTAssertThrowsError(try foreign.validated(for: account()))
        foreign = post(); foreign.id = "124"
        XCTAssertThrowsError(try foreign.validated(for: account()))
        var unowned = posts[0]; unowned.authorHandle = nil
        XCTAssertThrowsError(try unowned.validated(for: account(.instagram)))
    }

    func testOriginalPostURLsRejectUntrustedHostsCredentialsPortsAndNonHTTPS() {
        for url in ["http://x.com/example/status/123", "https://x.com.evil.example/example/status/123",
                    "https://secret@x.com/example/status/123", "https://x.com:443/example/status/123",
                    "https://x.com/example/status/123?secret=token", "javascript:alert(1)"] {
            var value = post(); value.url = url
            XCTAssertThrowsError(try value.validated(for: account()), url)
        }
    }

    func testYouTubeVideosBindToEverySupportedChannelIdentityWithoutInventingMetadata() throws {
        let identities = [
            ("https://www.youtube.com/@Example", "@example"),
            ("https://www.youtube.com/channel/UCAbCdEfGhIjKlMnOpQrStUv", "channel/UCAbCdEfGhIjKlMnOpQrStUv"),
            ("https://www.youtube.com/c/Example", "c/example"),
            ("https://www.youtube.com/user/Example", "user/example"),
            ("https://www.youtube.com/@M%C3%BCnchen", "@münchen"),
        ]
        for (profile, author) in identities {
            let account = SocialAccount(platform: .youtube, url: profile)
            var video = LatestPost(id: "AbCdEf_12-3", platform: .youtube,
                url: "https://www.youtube.com/watch?v=AbCdEf_12-3", authorHandle: author, source: "link")
            let validated = try video.validated(for: account)
            XCTAssertEqual(validated, video)
            XCTAssertNil(validated.text)
            XCTAssertNil(validated.publishedAt)
            XCTAssertTrue(validated.media.isEmpty)
            XCTAssertEqual(account.platform.metric, .subscribers, "Video support must not change the account metric")
            XCTAssertEqual(try JSONDecoder().decode(LatestPost.self, from: JSONEncoder().encode(validated)), validated)
            video.authorHandle = nil
            XCTAssertThrowsError(try video.validated(for: account), "Watch URLs do not establish channel ownership")
            video.authorHandle = "@another"
            XCTAssertThrowsError(try video.validated(for: account))
            if author.hasPrefix("channel/") {
                video.authorHandle = author.lowercased()
                XCTAssertThrowsError(try video.validated(for: account), "Channel ID case is part of the identity")
            }
        }
    }

    func testYouTubeRequiresTheExactCanonicalWatchIDAndRejectsTrackingAmbiguityAndOtherOrigins() {
        let account = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        let urls = [
            "https://www.youtube.com/watch?v=ZbCdEf_12-3",
            "https://www.youtube.com/watch?v=AbCdEf_12-3&v=AbCdEf_12-3",
            "https://www.youtube.com/watch?v=AbCdEf_12-3&list=PLother",
            "https://www.youtube.com/watch?v=AbCdEf_12-3#fragment",
            "https://www.youtube.com/watch?%76=AbCdEf_12-3",
            "https://www.youtube.com/watch?v=%41bCdEf_12-3",
            "https://www.youtube.com/watch?v=AbCdEf_12-3&",
            "https://www.youtube.com/%77atch?v=AbCdEf_12-3",
            "https://www.youtube.com/shorts/AbCdEf_12-3",
            "https://www.youtube.com/embed/AbCdEf_12-3",
            "https://youtu.be/AbCdEf_12-3",
            "https://youtube.com/watch?v=AbCdEf_12-3",
            "https://www.youtube.com.evil.example/watch?v=AbCdEf_12-3",
            "https://secret@www.youtube.com/watch?v=AbCdEf_12-3",
            "https://www.youtube.com:443/watch?v=AbCdEf_12-3",
            "http://www.youtube.com/watch?v=AbCdEf_12-3",
        ]
        for url in urls {
            let video = LatestPost(id: "AbCdEf_12-3", platform: .youtube, url: url, authorHandle: "@example", source: "link")
            XCTAssertThrowsError(try video.validated(for: account), url)
        }
        for id in ["short", "AbCdEf_12-34", "AbCdEf/12-3"] {
            let video = LatestPost(id: id, platform: .youtube, url: "https://www.youtube.com/watch?v=\(id)", authorHandle: "@example")
            XCTAssertThrowsError(try video.validated(for: account))
        }
    }

    func testYouTubeOnlyAcceptsSuppliedImagesFromTheYouTubePosterCDN() throws {
        let account = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        var video = LatestPost(id: "AbCdEf_12-3", platform: .youtube,
            url: "https://www.youtube.com/watch?v=AbCdEf_12-3", authorHandle: "@example", source: "link")
        let supplied = LatestPostMedia(type: .image, url: "https://i.ytimg.com/fixture-supplied-image.jpg")
        video.media = [supplied,
            LatestPostMedia(type: .image, url: "https://i.ytimg.com.evil.example/image.jpg"),
            LatestPostMedia(type: .image, url: "https://www.youtube.com/image.jpg"),
            LatestPostMedia(type: .video, url: "https://rr1.googlevideo.com/videoplayback"),
            LatestPostMedia(type: .image, url: "https://127.0.0.1/image.jpg")]
        XCTAssertEqual(try video.validated(for: account).media, [supplied])
        XCTAssertFalse(LatestPostURL.isSafeMedia("https://user@i.ytimg.com/image.jpg", platform: .youtube))
        XCTAssertFalse(LatestPostURL.isSafeMedia("https://i.ytimg.com:443/image.jpg", platform: .youtube))
        XCTAssertFalse(LatestPostURL.isSafeMedia("http://i.ytimg.com/image.jpg", platform: .youtube))
    }

    func testUnsafeMediaIsDroppedWithoutDiscardingThePostAndVideoURLsStayTypedAsVideo() throws {
        var value = post()
        value.media = [
            LatestPostMedia(type: .image, url: "https://pbs.twimg.com/media/photo.jpg"),
            LatestPostMedia(type: .video, url: "https://video.twimg.com/video/movie.mp4", previewURL: "http://127.0.0.1/preview.jpg"),
            LatestPostMedia(type: .image, url: "https://secret.example/image.jpg"),
            LatestPostMedia(type: .image, url: "file:///private/secret.jpg"),
        ]
        let safe = try value.validated(for: account())
        XCTAssertEqual(safe.media.count, 2)
        XCTAssertEqual(safe.media.map(\.type), [.image, .video])
        XCTAssertNil(safe.media[1].previewURL)
        XCTAssertEqual(safe.text, value.text)
        XCTAssertTrue(LatestPostURL.isSafeMedia("https://scontent.cdninstagram.com/photo.jpg", platform: .instagram))
        for unsafe in ["https://pbs.twimg.com.evil.example/image", "https://user@pbs.twimg.com/image", "https://pbs.twimg.com:443/image",
                       "https://127.0.0.1/image", "https://localhost/image", "https://2130706433/image", "https://host.local/image"] {
            XCTAssertFalse(LatestPostURL.isSafeMedia(unsafe, platform: .x), unsafe)
        }
    }

    func testPostMetadataAndUnknownDatesRoundTripWithoutInventingTimestamps() throws {
        var value = post(); value.text = "<script>external text stays text</script>\nCaption"
        XCTAssertEqual(try JSONDecoder().decode(LatestPost.self, from: JSONEncoder().encode(value)), value)
        value.publishedAt = nil; value.text = nil; value.media = []
        let encoded = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(LatestPost.self, from: encoded)
        XCTAssertNil(decoded.publishedAt); XCTAssertNil(decoded.text); XCTAssertTrue(decoded.media.isEmpty)
        XCTAssertFalse(decoded.textTruncated)
        let oldWire = Data("{\"id\":\"123\",\"platform\":\"x\",\"url\":\"https://x.com/example/status/123\",\"publishedAt\":null}".utf8)
        XCTAssertFalse(try JSONDecoder().decode(LatestPost.self, from: oldWire).textTruncated)
        XCTAssertNil(try JSONDecoder().decode(LatestPost.self, from: oldWire).title)
    }

    func testYouTubeTitleIsSeparateFromDescriptionBoundedByUTF16AndBackwardCompatible() throws {
        let account = SocialAccount(platform: .youtube, url: "https://www.youtube.com/@example")
        var video = LatestPost(id: "AbCdEf_12-3", platform: .youtube,
            url: "https://www.youtube.com/watch?v=AbCdEf_12-3", title: "A supplied video title",
            authorHandle: "@example", text: "A separately supplied description", source: "embedded-json")
        let verified = try video.validated(for: account)
        XCTAssertEqual(verified.title, "A supplied video title")
        XCTAssertEqual(verified.text, "A separately supplied description")
        XCTAssertNil(verified.publishedAt, "A title or relative upload label cannot establish an absolute publication time")
        XCTAssertEqual(try JSONDecoder().decode(LatestPost.self, from: JSONEncoder().encode(verified)), verified)
        video.title = String(repeating: "🎬", count: 500)
        XCTAssertEqual(try video.validated(for: account).title?.utf16.count, 1000)
        video.title = String(repeating: "🎬", count: 501)
        XCTAssertThrowsError(try video.validated(for: account))
        video.title = String(repeating: "x", count: 1001)
        XCTAssertThrowsError(try video.validated(for: account))
        let oldWire = Data("{\"id\":\"AbCdEf_12-3\",\"platform\":\"youtube\",\"url\":\"https://www.youtube.com/watch?v=AbCdEf_12-3\",\"authorHandle\":\"@example\",\"text\":null,\"publishedAt\":null,\"media\":[],\"source\":\"link\"}".utf8)
        let oldVideo = try JSONDecoder().decode(LatestPost.self, from: oldWire).validated(for: account)
        XCTAssertNil(oldVideo.title)
        XCTAssertNil(oldVideo.text)
        XCTAssertNil(oldVideo.publishedAt)
        for unavailableInstant in ["2026-12-01", "2 days ago"] {
            let dateOnly = Data("{\"id\":\"AbCdEf_12-3\",\"platform\":\"youtube\",\"url\":\"https://www.youtube.com/watch?v=AbCdEf_12-3\",\"authorHandle\":\"@example\",\"publishedAt\":\"\(unavailableInstant)\"}".utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(LatestPost.self, from: dateOnly), "A partial/relative date must not become an invented instant")
        }
    }

    func testCaptionAndSerializedBoundsAreValidatedBeforePersistence() throws {
        var value = post(); value.text = String(repeating: "a", count: 25_000)
        XCTAssertEqual(try value.validated(for: account()).text?.count, 25_000)
        value.text = String(repeating: "a", count: 32_000); value.textTruncated = true
        XCTAssertTrue(try value.validated(for: account()).textTruncated)
        value.text = String(repeating: "a", count: 32_001)
        XCTAssertThrowsError(try value.validated(for: account()))
        value.text = String(repeating: "\0", count: 32_000)
        let largeURL = "https://pbs.twimg.com/" + String(repeating: "a", count: 1900)
        value.media = Array(repeating: LatestPostMedia(type: .image, url: largeURL, previewURL: largeURL), count: 20)
        XCTAssertThrowsError(try value.validated(for: account()), "Escaped text plus media must remain within the cache byte bound")
    }

    func testSuccessfulEmptyChecksHaveTheSameFifteenMinuteTTLAndClockRollbackIsNotFresh() {
        let cache = CachedLatestPost(accountID: account().id, post: nil, checkedAt: date)
        XCTAssertTrue(cache.isFresh(now: date.addingTimeInterval(899)))
        XCTAssertFalse(cache.isFresh(now: date.addingTimeInterval(900)))
        XCTAssertFalse(cache.isFresh(now: date.addingTimeInterval(-1)))
        XCTAssertNil(cache.post)
    }
}
