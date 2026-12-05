import Foundation

struct DiscoveredRepository: Codable, Identifiable, Equatable, Sendable {
    var githubID: String?
    var owner: String
    var name: String
    var url: String
    var stars: Int? = nil
    var fork: Bool = false
    var archived: Bool = false

    var id: String { githubID ?? ((try? RepositoryTracking.canonicalURL(url)) ?? url) }
}

struct GitHubRepository: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString.lowercased()
    var accountID: String
    var githubID: String?
    var owner: String
    var name: String
    var url: String
    var enabled: Bool = true
    var createdAt: Date = Date()
    var samples: [AudienceSample] = []
    var lastAttemptAt: Date?
    var lastStatus: InsightStatus?
    var lastReason: String?
    var lastAttemptProducedCount: Bool = false

    var latest: AudienceSample? { samples.last }
    var selectionID: String { githubID ?? url }
    var preciseChange: Int? {
        guard samples.count >= 2 else { return nil }
        let current = samples[samples.count - 1], previous = samples[samples.count - 2]
        guard current.metric == .stars, previous.metric == .stars,
              current.approximate == false, previous.approximate == false,
              current.date > previous.date else { return nil }
        return current.count - previous.count
    }
    func isStale(interval: TimeInterval, now: Date = Date()) -> Bool {
        guard let latest else { return false }
        return !lastAttemptProducedCount || now.timeIntervalSince(latest.date) > interval
    }
    mutating func record(_ result: FetchedAudience, attemptedAt: Date = Date()) {
        lastAttemptAt = attemptedAt; lastStatus = result.status; lastReason = result.reason
        lastAttemptProducedCount = false
        guard let count = result.count else { return }
        guard result.metric == .stars, count >= 0, count <= RepositoryTracking.maximumCount,
              result.date.timeIntervalSinceReferenceDate.isFinite else {
            lastStatus = .extractionError; lastReason = "invalid_count"; return
        }
        lastAttemptProducedCount = true
        samples.append(AudienceSample(date: result.date, count: count, metric: .stars,
                                      approximate: result.approximate, source: result.source))
        let cutoff = attemptedAt.addingTimeInterval(-365 * 86_400)
        samples.removeAll { $0.date < cutoff }
        if samples.count > 40_000 { samples.removeFirst(samples.count - 40_000) }
    }
}

enum RepositorySort: String, Codable, CaseIterable, Identifiable {
    case stars, change, name
    var id: String { rawValue }
    var label: String {
        switch self {
        case .stars: return L10n.text("Stars")
        case .change: return L10n.text("Veränderung")
        case .name: return L10n.text("Repository-Name")
        }
    }
    func sorted(_ repositories: [GitHubRepository]) -> [GitHubRepository] {
        repositories.sorted { first, second in
            switch self {
            case .stars:
                if first.latest?.count != second.latest?.count { return (first.latest?.count ?? -1) > (second.latest?.count ?? -1) }
            case .change:
                if first.preciseChange != second.preciseChange {
                    if let left = first.preciseChange, let right = second.preciseChange { return left > right }
                    return first.preciseChange != nil
                }
            case .name: break
            }
            let left = first.name.lowercased(), right = second.name.lowercased()
            return left == right ? first.id < second.id : left < right
        }
    }
}

struct RepositoryRefreshTotal: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString.lowercased()
    var accountID: String
    var completedAt: Date
    var cohortKey: String
    var count: Int?
    var approximate: Bool?
}

struct RepositorySummary {
    let total: Int?
    let activeCount: Int
    let measuredCount: Int
    let uncertainPrecision: Bool
    let preciseChange: Int?

    init(repositories: [GitHubRepository], totals: [RepositoryRefreshTotal], interval: TimeInterval,
         now: Date = Date(), isRefreshing: Bool = false) {
        let active = repositories.filter(\.enabled), samples = active.compactMap(\.latest)
        activeCount = active.count; measuredCount = samples.count
        var sum = 0, validSum = true
        for sample in samples {
            let addition = sum.addingReportingOverflow(sample.count)
            guard sample.count >= 0, sample.count <= RepositoryTracking.maximumCount, !addition.overflow else { validSum = false; break }
            sum = addition.partialValue
        }
        total = samples.isEmpty || !validSum ? nil : sum
        uncertainPrecision = measuredCount < activeCount || samples.contains { $0.approximate != false }
        let cohort = RepositoryTracking.cohortKey(repositories: active)
        guard !isRefreshing, !active.isEmpty, measuredCount == activeCount, !uncertainPrecision,
              active.allSatisfy({ !$0.isStale(interval: interval, now: now) }), totals.count >= 2 else {
            preciseChange = nil; return
        }
        let current = totals[totals.count - 1], previous = totals[totals.count - 2]
        guard current.accountID == previous.accountID, active.allSatisfy({ $0.accountID == current.accountID }),
              current.cohortKey == cohort, previous.cohortKey == cohort,
              active.allSatisfy({ $0.lastAttemptAt.map { $0 <= current.completedAt } == true }),
              current.approximate == false, previous.approximate == false,
              current.completedAt > previous.completedAt, now.timeIntervalSince(current.completedAt) <= interval,
              let currentCount = current.count, let previousCount = previous.count, currentCount == total else {
            preciseChange = nil; return
        }
        let change = currentCount.subtractingReportingOverflow(previousCount)
        preciseChange = change.overflow ? nil : change.partialValue
    }
}

enum RepositoryTracking {
    static let maximumCount = 9_007_199_254_740_991
    static let maximumRepositories = 1000

    static func canonicalURL(_ input: String) throws -> String {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count <= 2048, raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !raw.contains("\\"), let url = URLComponents(string: raw),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              ["github.com", "www.github.com"].contains(host), url.user == nil, url.password == nil, url.port == nil,
              !["%2f", "%5c", "%2e"].contains(where: { url.percentEncodedPath.lowercased().contains($0) }) else {
            throw invalidURL()
        }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 2 else { throw invalidURL() }
        _ = try SocialPlatform.github.canonicalURL("https://github.com/" + parts[0])
        let name = parts[1].lowercased().hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        guard name != ".", name != "..", name.range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil else {
            throw invalidURL()
        }
        return "https://github.com/\(parts[0].lowercased())/\(name.lowercased())"
    }

    static func validGitHubID(_ value: String?) -> Bool {
        guard let value else { return true }
        guard let number = Int64(value), number > 0 else { return false }
        return String(number) == value
    }

    static func cohortKey(repositories: [GitHubRepository]) -> String {
        repositories.filter(\.enabled).map(\.id).sorted().joined(separator: "|")
    }

    static func applyingSelection(discovered: [DiscoveredRepository], selectedIDs: Set<String>, account: SocialAccount,
                                  to existing: [GitHubRepository], now: Date = Date()) throws -> [GitHubRepository] {
        guard account.platform == .github else { throw invalidSelection() }
        let accountURL = try SocialPlatform.github.canonicalURL(account.url)
        let owner = URL(string: accountURL)!.lastPathComponent
        var candidates: [DiscoveredRepository] = [], candidateURLs = Set<String>(), candidateIDs = Set<String>()
        for item in discovered {
            var candidate = item
            candidate.url = try canonicalURL(item.url)
            guard validGitHubID(item.githubID), candidate.url == (try canonicalURL("https://github.com/\(item.owner)/\(item.name)")),
                  item.owner.lowercased() == owner,
                  item.stars.map({ $0 >= 0 && $0 <= maximumCount }) ?? true else { throw invalidSelection() }
            if candidateURLs.contains(candidate.url) || candidateIDs.contains(candidate.id) { continue }
            candidateURLs.insert(candidate.url); candidateIDs.insert(candidate.id); candidates.append(candidate)
        }
        let prior = existing.filter { $0.accountID == account.id }
        let allowedIDs = Set(candidates.map(\.id)).union(prior.map(\.selectionID))
        guard selectedIDs.isSubset(of: allowedIDs) else { throw invalidSelection() }
        var output = existing
        for index in output.indices where output[index].accountID == account.id {
            output[index].enabled = selectedIDs.contains(output[index].selectionID)
        }
        for candidate in candidates {
            let match = output.firstIndex { repository in
                guard repository.accountID == account.id else { return false }
                if let id = candidate.githubID, let previousID = repository.githubID { return id == previousID }
                return repository.url == candidate.url
            }
            if let index = match {
                output[index].githubID = candidate.githubID ?? output[index].githubID
                output[index].owner = candidate.owner; output[index].name = candidate.name; output[index].url = candidate.url
                output[index].enabled = selectedIDs.contains(candidate.id)
            } else if selectedIDs.contains(candidate.id) {
                output.append(GitHubRepository(accountID: account.id, githubID: candidate.githubID,
                    owner: candidate.owner, name: candidate.name, url: candidate.url, createdAt: now))
            }
        }
        guard output.count <= maximumRepositories else { throw invalidSelection() }
        let target = output.filter { $0.accountID == account.id }
        guard Set(target.map(\.url)).count == target.count,
              Set(target.compactMap(\.githubID)).count == target.compactMap(\.githubID).count else { throw invalidSelection() }
        return output
    }

    private static func invalidURL() -> AppFailure { .message(L10n.text("Die Repository-Adresse ist ungültig.")) }
    private static func invalidSelection() -> AppFailure { .message(L10n.text("Die Repository-Auswahl ist ungültig.")) }
}
