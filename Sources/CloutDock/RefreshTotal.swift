import Foundation

/// A completed refresh, distinct from the per-account attempts committed during
/// it. A missing total records a failed/incomplete comparison baseline.
struct RefreshTotal: Equatable, Identifiable {
    var id: String = UUID().uuidString.lowercased()
    var completedAt: Date
    var cohortKey: String
    var count: Int?
}

enum TotalTrend: Equatable {
    case up, down, unchanged

    var symbol: String {
        switch self {
        case .up: return "↑"
        case .down: return "↓"
        case .unchanged: return "–"
        }
    }
    var localizedDescription: String {
        switch self {
        case .up: return L10n.text("Gemeldete Gesamtsumme gestiegen")
        case .down: return L10n.text("Gemeldete Gesamtsumme gesunken")
        case .unchanged: return L10n.text("Gemeldete Gesamtsumme unverändert")
        }
    }
    var help: String {
        L10n.text("Vergleich der gemeldeten Gesamtsumme mit dem unmittelbar vorherigen abgeschlossenen Abruf. Gerundete oder ungenaue Plattformwerte bleiben als solche gekennzeichnet.")
    }

    /// Account identities define the comparison population. A manual value
    /// change starts a new baseline, rather than pretending a fetch gained fans.
    static func cohortKey(accounts: [SocialAccount]) -> String {
        accounts.filter(\.enabled).map { account in
            account.id.lowercased() + (account.isStatic ? ":fixed:\(account.latest.map { String($0.count) } ?? "unknown")" : "")
        }.sorted().joined(separator: "|")
    }

    static func evaluate(totals: [RefreshTotal], accounts: [SocialAccount], interval: TimeInterval,
                         isRefreshing: Bool, now: Date = DisplayClock.now) -> TotalTrend? {
        let enabled = accounts.filter(\.enabled)
        guard !isRefreshing, totals.count >= 2, enabled.contains(where: { !$0.isStatic }),
              enabled.allSatisfy({ $0.latest != nil && !$0.isStale(interval: interval, now: now) }) else { return nil }
        let current = totals[totals.count - 1], previous = totals[totals.count - 2]
        let key = cohortKey(accounts: enabled)
        guard current.cohortKey == key, previous.cohortKey == key,
              current.completedAt > previous.completedAt,
              let currentCount = current.count, let previousCount = previous.count,
              currentCount == enabled.reduce(0, { $0 + ($1.latest?.count ?? 0) }),
              // A partial refresh interrupted before its final snapshot may
              // already have committed new account rows, even with equal counts.
              enabled.allSatisfy({ $0.isStatic || $0.lastAttemptAt.map { $0 <= current.completedAt } == true }) else { return nil }
        if currentCount > previousCount { return .up }
        if currentCount < previousCount { return .down }
        return .unchanged
    }
}
