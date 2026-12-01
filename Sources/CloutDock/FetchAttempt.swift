import Foundation

/// One completed extraction, including absent counts and failures. Repeated
/// equal counts are observations too; a failed fetch never copies a last-known
/// value into this record. Legacy measurements have no known interval.
struct FetchAttempt: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString.lowercased()
    var accountID: String
    var attemptedAt: Date
    var interval: TimeInterval?
    var count: Int?
    var metric: AudienceMetric
    var approximate: Bool?
    var status: InsightStatus
    var reason: String?
    var source: String?
    var measuredAt: Date?
}
