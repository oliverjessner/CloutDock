import Foundation

extension SocialPlatform {
    var supportsLatestPost: Bool { [.instagram, .tiktok, .threads, .x, .linkedin, .youtube].contains(self) }
    var supportsAccountDetail: Bool { self == .github || supportsLatestPost }
}

enum LatestPostMediaType: String, Codable, Sendable { case image, video }

struct LatestPostMedia: Codable, Equatable, Sendable {
    var type: LatestPostMediaType
    var url: String
    var previewURL: String? = nil
}

struct LatestPost: Identifiable, Equatable, Sendable {
    var id: String
    var platform: SocialPlatform
    var url: String
    var title: String? = nil
    var authorName: String? = nil
    var authorHandle: String? = nil
    var text: String? = nil
    var textTruncated: Bool = false
    var publishedAt: Date? = nil
    var media: [LatestPostMedia] = []
    var source: String? = nil

    func validated(for account: SocialAccount) throws -> LatestPost {
        guard account.platform.supportsLatestPost, platform == account.platform,
              !id.isEmpty, id.utf8.count <= 256, id.rangeOfCharacter(from: .controlCharacters) == nil,
              title.map({ $0.utf16.count <= 1000 }) ?? true,
              authorName.map({ $0.utf16.count <= 200 }) ?? true, authorHandle.map({ $0.utf8.count <= 2048 }) ?? true,
              text.map({ $0.utf16.count <= 32_000 }) ?? true,
              source == nil || ["link", "embedded-json", "json-ld"].contains(source!),
              publishedAt.map({ $0.timeIntervalSince1970.isFinite && $0.timeIntervalSince1970 >= 0
                  && $0.timeIntervalSince1970 <= 253402300799 }) ?? true,
              LatestPostURL.matchesAccount(self, account: account) else { throw LatestPostValidationError.invalidPost }
        var result = self
        result.media = media.prefix(20).compactMap { item in
            guard LatestPostURL.isSafeMedia(item.url, platform: platform) else { return nil }
            var safe = item
            if let preview = item.previewURL, !LatestPostURL.isSafeMedia(preview, platform: platform) { safe.previewURL = nil }
            return safe
        }
        guard try JSONEncoder().encode(result).count <= 262_144 else { throw LatestPostValidationError.invalidPost }
        return result
    }
}

enum LatestPostValidationError: Error { case invalidPost }

extension LatestPost: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, platform, url, title, authorName, authorHandle, text, textTruncated, publishedAt, media, source
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        platform = try values.decode(SocialPlatform.self, forKey: .platform)
        url = try values.decode(String.self, forKey: .url)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        authorName = try values.decodeIfPresent(String.self, forKey: .authorName)
        authorHandle = try values.decodeIfPresent(String.self, forKey: .authorHandle)
        text = try values.decodeIfPresent(String.self, forKey: .text)
        textTruncated = try values.decodeIfPresent(Bool.self, forKey: .textTruncated) ?? false
        if let timestamp = try values.decodeIfPresent(String.self, forKey: .publishedAt) {
            guard let date = DisplayFormat.parseISO8601(timestamp) else { throw LatestPostValidationError.invalidPost }
            publishedAt = date
        } else { publishedAt = nil }
        media = try values.decodeIfPresent([LatestPostMedia].self, forKey: .media) ?? []
        source = try values.decodeIfPresent(String.self, forKey: .source)
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(platform, forKey: .platform); try values.encode(url, forKey: .url)
        try values.encodeIfPresent(title, forKey: .title)
        try values.encodeIfPresent(authorName, forKey: .authorName); try values.encodeIfPresent(authorHandle, forKey: .authorHandle)
        try values.encodeIfPresent(text, forKey: .text); try values.encode(textTruncated, forKey: .textTruncated)
        try values.encode(media, forKey: .media); try values.encodeIfPresent(source, forKey: .source)
        if let publishedAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try values.encode(formatter.string(from: publishedAt), forKey: .publishedAt)
        }
    }
}

struct CachedLatestPost: Codable, Equatable, Sendable {
    static let defaultTTL: TimeInterval = 15 * 60
    var accountID: String
    var post: LatestPost?
    // A successful empty extraction also has a checkedAt and a fresh cache.
    // Failures retain the previous cache and never advance this timestamp.
    var checkedAt: Date

    func isFresh(now: Date = Date(), ttl: TimeInterval = Self.defaultTTL) -> Bool {
        let age = now.timeIntervalSince(checkedAt)
        return age >= 0 && age < ttl
    }
}

enum LatestPostURL {
    private static let mediaDomains: [SocialPlatform: [String]] = [
        .instagram: ["cdninstagram.com", "fbcdn.net"], .threads: ["cdninstagram.com", "fbcdn.net"],
        .x: ["twimg.com"], .linkedin: ["licdn.com"],
        .youtube: ["ytimg.com"],
        .tiktok: ["tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com", "byteoversea.com", "ibytedtos.com", "ibyteimg.com", "byteimg.com", "muscdn.com"],
    ]

    static func isSafeMedia(_ value: String, platform: SocialPlatform) -> Bool {
        guard isSafeMedia(value), let host = URLComponents(string: value)?.host?.lowercased() else { return false }
        return (mediaDomains[platform] ?? []).contains { host == $0 || host.hasSuffix("." + $0) }
    }
    static func isSafeMedia(_ value: String) -> Bool {
        guard let url = components(value), let host = url.host?.lowercased(), host.contains("."), !host.contains(":"),
              !host.hasSuffix("."), !["localhost", "local", "internal", "home", "lan"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              host.split(separator: ".").allSatisfy({ $0.range(of: "^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$", options: .regularExpression) != nil }) else { return false }
        // Reject literal and nonstandard numeric IP forms as well as local DNS.
        return !host.split(separator: ".").allSatisfy { label in
            label.allSatisfy(\.isNumber) || label.range(of: "^0x[0-9a-f]+$", options: .regularExpression) != nil
        }
    }

    static func matchesAccount(_ post: LatestPost, account: SocialAccount) -> Bool {
        guard let url = components(post.url), url.fragment == nil,
              let host = url.host?.lowercased(), let profile = try? account.platform.canonicalURL(account.url),
              let accountURL = URLComponents(string: profile),
              !["%2f", "%5c", "%2e"].contains(where: { url.percentEncodedPath.lowercased().contains($0) }) else { return false }
        if post.platform == .youtube {
            // A watch URL carries no channel identity. The worker must bind its
            // scoped upload-grid result to the exact canonical requested channel
            // key. Channel IDs are case-sensitive; handles/custom/user paths are
            // already normalized by the account's canonical URL validator.
            let expected = String(accountURL.path.dropFirst())
            return host == "www.youtube.com" && url.percentEncodedPath == "/watch"
                && post.id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
                && url.percentEncodedQuery == "v=\(post.id)" && post.authorHandle == expected
        }
        guard url.query == nil else { return false }
        let expected = account.platform == .linkedin ? String(accountURL.path.dropFirst()).lowercased()
            : String(accountURL.path.dropFirst()).replacingOccurrences(of: "@", with: "").lowercased()
        if let author = post.authorHandle, author != expected { return false }
        func owned(_ author: String) -> Bool { author.lowercased() == expected }
        switch post.platform {
        case .instagram:
            guard ["instagram.com", "www.instagram.com"].contains(host),
                  let parts = capture(url.path, "^/(?:([A-Za-z0-9._]+)/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)/?$"), parts[1] == post.id else { return false }
            return parts[0].isEmpty ? post.authorHandle == expected : owned(parts[0])
        case .tiktok:
            guard ["tiktok.com", "www.tiktok.com"].contains(host),
                  let parts = capture(url.path, "^/@([A-Za-z0-9._]+)/(?:video|photo)/(\\d+)/?$"), parts[1] == post.id else { return false }
            return owned(parts[0])
        case .threads:
            guard ["threads.com", "www.threads.com", "threads.net", "www.threads.net"].contains(host),
                  let parts = capture(url.path, "^/@([A-Za-z0-9._]+)/post/([A-Za-z0-9_-]+)/?$"), parts[1] == post.id else { return false }
            return owned(parts[0])
        case .x:
            guard ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(host) else { return false }
            if let parts = capture(url.path, "^/i/(?:web/)?status/(\\d+)/?$"), parts[0] == post.id { return post.authorHandle == expected }
            guard let parts = capture(url.path, "^/([A-Za-z0-9_]+)/status/(\\d+)/?$"), parts[1] == post.id else { return false }
            return owned(parts[0])
        case .linkedin:
            guard ["linkedin.com", "www.linkedin.com"].contains(host), post.authorHandle == expected,
                  let parts = capture(url.path, "^/feed/update/urn:li:((?:activity|ugcPost):\\d+)/?$") else { return false }
            return parts[0] == post.id
        default: return false
        }
    }

    private static func components(_ value: String) -> URLComponents? {
        guard value.utf8.count <= 2048, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              value.rangeOfCharacter(from: .controlCharacters) == nil, !value.contains("\\"),
              let url = URLComponents(string: value), url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
    private static func capture(_ value: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              match.range.length == value.utf16.count else { return nil }
        return (1..<match.numberOfRanges).map { index in Range(match.range(at: index), in: value).map { String(value[$0]) } ?? "" }
    }
}
