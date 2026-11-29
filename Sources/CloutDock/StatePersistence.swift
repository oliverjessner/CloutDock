import Darwin
import Foundation

/// Validates the complete on-disk contract and publishes files with an atomic
/// rename. Failed writes never truncate the previous successful state.
struct StatePersistence {
    static let maxBytes = 200 * 1024 * 1024
    static let intervals: [TimeInterval] = [900, 3_600, 21_600, 86_400]
    let directory: URL
    var stateURL: URL { directory.appendingPathComponent("state.json") }

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    func load() throws -> SavedState {
        try prepareDirectory()
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return SavedState() }
        let size = try FileManager.default.attributesOfItem(atPath: stateURL.path)[.size] as? NSNumber
        guard let size, size.int64Value <= Int64(Self.maxBytes) else {
            throw AppFailure.message("Die Datendatei ist zu groß.")
        }
        let data = try Data(contentsOf: stateURL, options: .mappedIfSafe)
        guard data.count <= Self.maxBytes else { throw AppFailure.message("Die Datendatei ist zu groß.") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(SavedState.self, from: data)
        try Self.validate(saved)
        return saved
    }

    func save(_ saved: SavedState) throws {
        try Self.validate(saved)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(saved)
        guard data.count <= Self.maxBytes else { throw AppFailure.message("Die Datendatei ist zu groß.") }
        try prepareDirectory()
        // Also preserve a corrupt file discovered after app startup, instead of
        // replacing diagnostic evidence with the in-memory state.
        if FileManager.default.fileExists(atPath: stateURL.path) { _ = try load() }
        let temporary = directory.appendingPathComponent(".state-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temporary.path, stateURL.path) == 0 else { throw posixError() }
    }

    static func validate(_ saved: SavedState) throws {
        guard saved.version == 1, saved.accounts.count <= 20,
              Set(saved.accounts.map { $0.id.lowercased() }).count == saved.accounts.count,
              intervals.contains(saved.refreshInterval),
              saved.lastRefreshFinishedAt?.timeIntervalSince1970.isFinite != false else {
            throw AppFailure.message("Die gespeicherte Version oder ihre Einstellungen sind ungültig.")
        }
        var identities = Set<String>()
        for account in saved.accounts {
            let identity = account.platform.rawValue + ":" + account.url
            guard UUID(uuidString: account.id) != nil,
                  try account.platform.canonicalURL(account.url) == account.url,
                  identities.insert(identity).inserted,
                  account.label.count <= 80, account.samples.count <= 40_000,
                  account.lastAttemptAt?.timeIntervalSince1970.isFinite != false,
                  account.samples.allSatisfy({ $0.count >= 0 && $0.count <= 9_007_199_254_740_991
                      && $0.metric == account.platform.metric && $0.date.timeIntervalSince1970.isFinite }) else {
                throw AppFailure.message("Ein gespeicherter Account oder Messwert ist ungültig.")
            }
        }
    }

    private func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
    }
}
