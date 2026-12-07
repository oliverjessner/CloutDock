import Foundation
import Darwin

private struct WorkerAccount: Encodable {
    let id: String
    let platform: String
    let url: String
    let useSession: Bool
    init(_ account: SocialAccount) {
        id = account.id
        platform = account.platform.rawValue
        url = account.url
        useSession = account.useSession
    }
}

private struct WorkerRequest: Encodable {
    let account: WorkerAccount
    let sessionDir: String
}

private struct WorkerRepositoryRequest: Encodable {
    struct Repository: Encodable {
        let id: String
        let accountId: String
        let url: String
    }
    let repository: Repository
    let sessionDir: String

    init(_ repository: GitHubRepository, sessionDirectory: URL) {
        self.repository = Repository(id: repository.id, accountId: repository.accountID, url: repository.url)
        sessionDir = sessionDirectory.path
    }
}

enum RepositoryDiscoveryFailure: String, LocalizedError, Sendable {
    case rateLimited = "github_rate_limited"
    case limitReached = "github_discovery_limit"
    case failed = "github_discovery_failed"

    var errorDescription: String? {
        switch self {
        case .rateLimited: return L10n.text("GitHub begrenzt die Anfragen. Bitte später erneut versuchen.")
        case .limitReached: return L10n.text("Dieser Account hat zu viele öffentliche Repositories für die Auswahl.")
        case .failed: return L10n.text("Repositories konnten nicht geladen werden. Bitte später erneut versuchen.")
        }
    }
}

enum LatestPostFailure: String, LocalizedError, Sendable {
    case network = "latest_post_network"
    case timeout = "latest_post_timeout"
    case blocked = "latest_post_blocked"
    case unavailable = "latest_post_unavailable"
    case failed = "latest_post_failed"
    case unsupported = "unsupported_posts"

    var errorDescription: String? {
        switch self {
        case .network: return L10n.text("Der Post konnte wegen eines Netzwerkfehlers nicht geladen werden.")
        case .timeout: return L10n.text("Das Laden des Posts hat zu lange gedauert. Bitte erneut versuchen.")
        case .blocked: return L10n.text("Die Plattform blockiert den Post-Abruf. Bitte später erneut versuchen.")
        case .unavailable: return L10n.text("Die Plattform hat keine auslesbaren Posts bereitgestellt. Bitte später erneut versuchen.")
        case .failed: return L10n.text("Der Post konnte nicht geladen werden. Bitte später erneut versuchen.")
        case .unsupported: return L10n.text("Diese Plattform unterstützt noch keine Post-Ansicht.")
        }
    }

    func description(for platform: SocialPlatform) -> String? {
        guard platform == .youtube else { return errorDescription }
        switch self {
        case .network: return L10n.text("Das Video konnte wegen eines Netzwerkfehlers nicht geladen werden.")
        case .timeout: return L10n.text("Das Laden des Videos hat zu lange gedauert. Bitte erneut versuchen.")
        case .blocked: return L10n.text("Die Plattform blockiert den Video-Abruf. Bitte später erneut versuchen.")
        case .unavailable: return L10n.text("Die Plattform hat keine auslesbaren Videos bereitgestellt. Bitte später erneut versuchen.")
        case .failed: return L10n.text("Das Video konnte nicht geladen werden. Bitte später erneut versuchen.")
        case .unsupported: return L10n.text("Diese Plattform unterstützt noch keine Video-Ansicht.")
        }
    }
}

struct WorkerMessage: Decodable, Sendable {
    var type: String
    var pid: Int32?
    var accountId: String?
    var repositoryId: String?
    var repositories: [DiscoveredRepository]?
    var post: LatestPost?
    var includesPost: Bool
    var count: Int?
    var metric: AudienceMetric?
    var approximate: Bool?
    var status: InsightStatus?
    var reason: String?
    var fetchedAt: String?
    var source: String?
    var message: String?
    var code: String?

    private enum CodingKeys: String, CodingKey {
        case type, pid, accountId, repositoryId, repositories, post, count, metric, approximate, status
        case reason, fetchedAt, source, message, code
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decode(String.self, forKey: .type)
        pid = try values.decodeIfPresent(Int32.self, forKey: .pid)
        accountId = try values.decodeIfPresent(String.self, forKey: .accountId)
        repositoryId = try values.decodeIfPresent(String.self, forKey: .repositoryId)
        repositories = try values.decodeIfPresent([DiscoveredRepository].self, forKey: .repositories)
        includesPost = values.contains(.post)
        post = try values.decodeIfPresent(LatestPost.self, forKey: .post)
        count = try values.decodeIfPresent(Int.self, forKey: .count)
        metric = try values.decodeIfPresent(AudienceMetric.self, forKey: .metric)
        approximate = try values.decodeIfPresent(Bool.self, forKey: .approximate)
        status = try values.decodeIfPresent(InsightStatus.self, forKey: .status)
        reason = try values.decodeIfPresent(String.self, forKey: .reason)
        fetchedAt = try values.decodeIfPresent(String.self, forKey: .fetchedAt)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        message = try values.decodeIfPresent(String.self, forKey: .message)
        code = try values.decodeIfPresent(String.self, forKey: .code)
    }

    var operationFailure: Error {
        if let code, let post = LatestPostFailure(rawValue: code) { return post }
        if let code, let discovery = RepositoryDiscoveryFailure(rawValue: code) { return discovery }
        return localizedFailure
    }

    /// Worker messages are diagnostics, never display text. Only stable,
    /// allowlisted protocol codes can select a native localized explanation.
    var localizedFailure: AppFailure {
        switch code {
        case "cancelled": return .cancelled
        case "deadline":
            return .message(L10n.text("Zeitüberschreitung. Der letzte bekannte Stand bleibt erhalten."))
        case "login_blocked":
            return .message(L10n.text("Die Plattform hat das Anmeldefenster blockiert. Bitte später erneut versuchen."))
        case "invalid_account", "invalid_id":
            return .message(L10n.text("Ein gültiger Account ist erforderlich."))
        case "unsupported":
            return .message(L10n.text("Diese Plattform unterstützt noch keine Follower-Zahlen."))
        case "invalid_url", "invalid_profile":
            return .message(L10n.text("Bitte einen gültigen Profil- oder Kanalnamen für die ausgewählte Plattform verwenden."))
        case "invalid_session_dir":
            return .message(L10n.text("Das lokale Sitzungsverzeichnis ist ungültig."))
        case "invalid_request", "invalid_json":
            return .message(L10n.text("Die App-Anfrage ist ungültig."))
        case "invalid_operation":
            return .message(L10n.text("Der angeforderte Vorgang ist unbekannt."))
        case "runtime_version":
            return .message(L10n.text("Fetchary benötigt Node.js 26 oder neuer. Bitte die App mit dieser Version erstellen."))
        case "engine_unavailable":
            return .message(L10n.text("Fetchary ist nicht vollständig installiert. Bitte die App erneut erstellen."))
        case "input_error":
            return .message(L10n.text("Die Verbindung zur Fetchary-Engine wurde unterbrochen."))
        case "request_too_large":
            return .message(L10n.text("Die Anfrage an Fetchary ist zu groß."))
        case "too_many_messages":
            return .message(L10n.text("Zu viele App-Anfragen."))
        default:
            return .message(L10n.text("Der Vorgang konnte nicht abgeschlossen werden. Bitte später erneut versuchen."))
        }
    }
}

struct FetchedAudience {
    let count: Int?
    let metric: AudienceMetric
    let approximate: Bool?
    let status: InsightStatus
    let reason: String?
    let date: Date
    let source: String?
}

/// There is exactly one child operation at a time. Shell commands and shell
/// interpolation are deliberately absent; Process gets individual arguments.
@MainActor
final class EngineBridge {
    private var active: WorkerProcess?

    private func worker() throws -> WorkerProcess {
        guard active == nil else { throw AppFailure.message(L10n.text("Ein anderer Abruf läuft noch.")) }
        let environment = ProcessInfo.processInfo.environment
        let node: URL
        if let override = environment["CLOUTDOCK_NODE_PATH"], !override.isEmpty {
            node = URL(fileURLWithPath: override)
        } else {
            node = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/runtime/node")
        }
        let script: URL
        if let override = environment["CLOUTDOCK_ENGINE_PATH"], !override.isEmpty {
            let path = URL(fileURLWithPath: override)
            script = path.pathExtension == "cjs" ? path : path.appendingPathComponent("worker.cjs")
        } else {
            guard let resources = Bundle.main.resourceURL else {
                throw AppFailure.message(L10n.text("Das App-Paket ist unvollständig. Bitte die App mit scripts/build-macos.sh bauen."))
            }
            script = resources.appendingPathComponent("engine/worker.cjs")
        }
        guard FileManager.default.isExecutableFile(atPath: node.path),
              FileManager.default.fileExists(atPath: script.path) else {
            throw AppFailure.message(L10n.text("Die mitgelieferte Fetchary-Engine fehlt. Bitte die App mit scripts/build-macos.sh bauen."))
        }
        return WorkerProcess(node: node, script: script)
    }

    func fetch(_ account: SocialAccount, sessionDirectory: URL) async throws -> FetchedAudience {
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(
            command: "fetch", account: account, sessionDirectory: sessionDirectory,
            timeout: 75, onMessage: { _ in }
        )
        guard let result = messages.last(where: { $0.type == "result" }),
              result.accountId == account.id,
              let metric = result.metric, metric == account.platform.metric,
              let status = result.status, let timestamp = result.fetchedAt,
              let date = DisplayFormat.parseISO8601(timestamp),
              result.count.map({ $0 >= 0 && $0 <= 9_007_199_254_740_991 }) ?? true else {
            throw AppFailure.message(L10n.text("Die Fetchary-Engine hat eine ungültige Antwort geliefert."))
        }
        return FetchedAudience(
            count: result.count, metric: metric, approximate: result.approximate,
            status: status, reason: result.reason, date: date, source: result.source
        )
    }

    func discoverRepositories(_ account: SocialAccount, sessionDirectory: URL) async throws -> [DiscoveredRepository] {
        guard account.platform == .github else { throw RepositoryDiscoveryFailure.failed }
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(command: "discover_repositories", account: account,
            sessionDirectory: sessionDirectory, timeout: 75, onMessage: { _ in })
        guard let result = messages.last(where: { $0.type == "repositories" }), result.accountId == account.id,
              let repositories = result.repositories, repositories.count <= RepositoryTracking.maximumRepositories else {
            throw RepositoryDiscoveryFailure.failed
        }
        let owner = URL(string: try SocialPlatform.github.canonicalURL(account.url))?.lastPathComponent.lowercased()
        var ids = Set<String>(), urls = Set<String>()
        for repository in repositories {
            guard repository.githubID != nil, RepositoryTracking.validGitHubID(repository.githubID),
                  repository.owner.lowercased() == owner,
                  try RepositoryTracking.canonicalURL(repository.url) == repository.url,
                  try RepositoryTracking.canonicalURL("https://github.com/\(repository.owner)/\(repository.name)") == repository.url,
                  repository.stars.map({ $0 >= 0 && $0 <= RepositoryTracking.maximumCount }) ?? true,
                  ids.insert(repository.id).inserted, urls.insert(repository.url).inserted else {
                throw RepositoryDiscoveryFailure.failed
            }
        }
        return repositories
    }

    func fetchLatestPost(_ account: SocialAccount, sessionDirectory: URL) async throws -> CachedLatestPost {
        guard account.platform.supportsLatestPost else { throw LatestPostFailure.unsupported }
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(command: "fetch_latest_post", account: account,
            sessionDirectory: sessionDirectory, timeout: 75, onMessage: { _ in })
        guard let result = messages.last(where: { $0.type == "latest_post" }),
              result.accountId == account.id, result.includesPost, let timestamp = result.fetchedAt,
              let date = DisplayFormat.parseISO8601(timestamp),
              date.timeIntervalSince1970 >= 0,
              date <= Date().addingTimeInterval(300) else { throw LatestPostFailure.failed }
        let post = try result.post?.validated(for: account)
        return CachedLatestPost(accountID: account.id, post: post, checkedAt: date)
    }

    func fetch(_ repository: GitHubRepository, sessionDirectory: URL) async throws -> FetchedAudience {
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(command: "fetch_repository", repository: repository,
            sessionDirectory: sessionDirectory, timeout: 75, onMessage: { _ in })
        guard let result = messages.last(where: { $0.type == "repository_result" }),
              result.repositoryId == repository.id, result.accountId == repository.accountID,
              result.metric == .stars, let status = result.status, let timestamp = result.fetchedAt,
              let date = DisplayFormat.parseISO8601(timestamp),
              result.count.map({ $0 >= 0 && $0 <= RepositoryTracking.maximumCount }) ?? true else {
            throw AppFailure.message(L10n.text("Die Fetchary-Engine hat eine ungültige Antwort geliefert."))
        }
        return FetchedAudience(count: result.count, metric: .stars, approximate: result.approximate,
            status: status, reason: result.reason, date: date, source: result.source)
    }

    func login(_ account: SocialAccount, sessionDirectory: URL,
               onReady: @escaping @MainActor @Sendable () -> Void) async throws {
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(
            command: "login", account: account, sessionDirectory: sessionDirectory,
            timeout: 315, onMessage: { message in
                if message.type == "login_ready" { onReady() }
            }
        )
        guard messages.contains(where: { $0.type == "login_complete" && $0.accountId == account.id }) else {
            throw AppFailure.message(L10n.text("Die Anmeldung wurde nicht gespeichert."))
        }
    }

    func confirmLogin() { active?.send(action: "confirm") }
    func cancel() { active?.cancel() }

    func logout(_ account: SocialAccount, sessionDirectory: URL) async throws {
        let operation = try worker()
        active = operation
        defer { if active === operation { active = nil } }
        let messages = try await operation.run(
            command: "logout", account: account, sessionDirectory: sessionDirectory,
            timeout: 15, onMessage: { _ in }
        )
        guard messages.contains(where: { $0.type == "logout_complete" && $0.accountId == account.id }) else {
            throw AppFailure.message(L10n.text("Die lokale Sitzung konnte nicht entfernt werden."))
        }
    }
}

/// All process state lives on this serial queue. Dedicated readers drain stdout
/// and stderr, so a full pipe never blocks the main/UI thread. stdout is bounded
/// and must contain NDJSON; arbitrary diagnostics are never shown as metrics.
final class WorkerProcess: @unchecked Sendable {
    private let node: URL
    private let script: URL
    private let queue = DispatchQueue(label: "at.oliverjessner.cloutdock.worker")
    private var process: Process?
    private var input: FileHandle?
    private var outputBuffer = Data()
    private var outputBytes = 0
    private var errorBytes = 0
    private var maximumLineBytes = 65_536
    private var browserPIDs: Set<Int32> = []
    private var messages: [WorkerMessage] = []
    private var completion: CheckedContinuation<[WorkerMessage], Error>?
    private var onMessage: (@MainActor @Sendable (WorkerMessage) -> Void)?
    private var exitCode: Int32?
    private var stdoutFinished = false
    private var stderrFinished = false
    private var completed = false
    private var cancellationRequested = false
    private var forcedError: Error?
    private var stopRequested = false
    private var browserCleanupStartedAt: Date?
    private var browserCleanupPollScheduled = false

    init(node: URL, script: URL) {
        self.node = node
        self.script = script
    }

    func run(command: String, account: SocialAccount, sessionDirectory: URL,
             timeout: TimeInterval,
             onMessage: @escaping @MainActor @Sendable (WorkerMessage) -> Void) async throws -> [WorkerMessage] {
        let request = WorkerRequest(account: WorkerAccount(account), sessionDir: sessionDirectory.path)
        return try await run(command: command, request: request, timeout: timeout, onMessage: onMessage)
    }

    func run(command: String, repository: GitHubRepository, sessionDirectory: URL,
             timeout: TimeInterval,
             onMessage: @escaping @MainActor @Sendable (WorkerMessage) -> Void) async throws -> [WorkerMessage] {
        try await run(command: command, request: WorkerRepositoryRequest(repository, sessionDirectory: sessionDirectory),
            timeout: timeout, onMessage: onMessage)
    }

    private func run<Request: Encodable>(command: String, request: Request, timeout: TimeInterval,
             onMessage: @escaping @MainActor @Sendable (WorkerMessage) -> Void) async throws -> [WorkerMessage] {
        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        guard payload.count <= 16_384 else {
            throw AppFailure.message(L10n.text("Die Anfrage an Fetchary ist zu groß."))
        }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.completion = continuation
                    self.onMessage = onMessage
                    if self.cancellationRequested {
                        self.finish(.failure(AppFailure.cancelled))
                        return
                    }
                    self.start(command: command, payload: payload, timeout: timeout)
                }
            }
        }, onCancel: { self.cancel() })
    }

    private func start(command: String, payload: Data, timeout: TimeInterval) {
        // Discovery and posts return bounded content, unlike the small audience
        // result/login messages. The overall stdout limit remains one MiB.
        maximumLineBytes = ["discover_repositories", "fetch_latest_post"].contains(command) ? 1_048_576 : 65_536
        let child = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        child.executableURL = node
        child.arguments = [script.path, command]
        child.currentDirectoryURL = script.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        // External Node startup hooks are inappropriate for a bundled engine.
        environment.removeValue(forKey: "NODE_OPTIONS")
        environment.removeValue(forKey: "NODE_PATH")
        environment.removeValue(forKey: "NODE_EXTRA_CA_CERTS")
        environment.removeValue(forKey: "NODE_TLS_REJECT_UNAUTHORIZED")
        for key in Array(environment.keys) where key.hasPrefix("PUPPETEER_") {
            environment.removeValue(forKey: key)
        }
        child.environment = environment
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr
        child.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.queue.async {
                self.exitCode = ended.terminationStatus
                // A crashed worker cannot perform its own browser cleanup. Do
                // this before waiting for EOF: Chrome may still hold the pipes.
                self.cleanUpBrowserGroups()
                self.finishIfDrained()
            }
        }
        process = child
        input = stdin.fileHandleForWriting
        do {
            try child.run()
        } catch {
            finish(.failure(AppFailure.message(L10n.text("Die Fetchary-Engine konnte nicht gestartet werden."))))
            return
        }

        drain(stdout.fileHandleForReading, isStandardOutput: true)
        drain(stderr.fileHandleForReading, isStandardOutput: false)
        do {
            try input?.write(contentsOf: payload)
            if command != "login" {
                try input?.close()
                input = nil
            }
        } catch {
            abort(AppFailure.message(L10n.text("Die Anfrage konnte nicht an Fetchary übergeben werden.")))
            return
        }
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.completed else { return }
            let error: Error = command == "fetch_latest_post" ? LatestPostFailure.timeout :
                AppFailure.message(L10n.text("Zeitüberschreitung. Der letzte bekannte Stand bleibt erhalten."))
            self.abort(error)
        }
    }

    private func drain(_ handle: FileHandle, isStandardOutput: Bool) {
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                var buffer = [UInt8](repeating: 0, count: 8192)
                while true {
                    // Foundation's read(upToCount:) can wait for its entire
                    // requested length. A login-ready line must be delivered
                    // while the worker remains alive and waits for confirmation.
                    let count = Darwin.read(handle.fileDescriptor, &buffer, 8192)
                    if count == 0 { break }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw AppFailure.message(L10n.text("Die Verbindung zur Fetchary-Engine wurde unterbrochen."))
                    }
                    let data = Data(buffer.prefix(count))
                    if isStandardOutput {
                        // Apply backpressure here. Enqueuing every chunk with
                        // async could retain an unbounded number of Data objects
                        // before the serial queue observes the output limit.
                        queue.sync { self.receive(data) }
                    }
                    else {
                        queue.sync {
                            self.errorBytes += data.count
                            if self.errorBytes > 1_048_576 && self.forcedError == nil && !self.completed {
                                self.abort(AppFailure.message(L10n.text("Die Diagnoseausgabe von Fetchary ist zu groß.")))
                            }
                        }
                    }
                    // Never surface browser diagnostics or session contents.
                }
            } catch {
                queue.async {
                    if !self.completed {
                        self.abort(AppFailure.message(L10n.text("Die Verbindung zur Fetchary-Engine wurde unterbrochen.")))
                    }
                }
            }
            try? handle.close()
            queue.async {
                if isStandardOutput { self.stdoutFinished = true }
                else { self.stderrFinished = true }
                self.finishIfDrained()
            }
        }
    }

    private func receive(_ chunk: Data) {
        guard !completed else { return }
        outputBytes += chunk.count
        guard outputBytes <= 1_048_576, outputBuffer.count + chunk.count <= maximumLineBytes, messages.count <= 128 else {
            abort(AppFailure.message(L10n.text("Die Fetchary-Antwort ist zu groß oder ungültig.")))
            return
        }
        outputBuffer.append(chunk)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = Data(outputBuffer[..<newline])
            outputBuffer.removeSubrange(...newline)
            if line.isEmpty { continue }
            guard messages.count < 128 else {
                abort(AppFailure.message(L10n.text("Die Fetchary-Engine hat zu viele Antworten geliefert.")))
                return
            }
            do {
                let message = try JSONDecoder().decode(WorkerMessage.self, from: line)
                if message.type == "browser_pid", let pid = message.pid, pid > 1 {
                    browserPIDs.insert(pid)
                    if exitCode != nil { cleanUpBrowserGroups() }
                }
                messages.append(message)
                if forcedError == nil, let onMessage {
                    // Enter the callback only after switching executors. A hop
                    // inside a caller's closure cannot protect its own entry.
                    Task { @MainActor in onMessage(message) }
                }
            } catch {
                abort(AppFailure.message(L10n.text("Die Fetchary-Antwort konnte nicht gelesen werden.")))
                return
            }
        }
    }

    private func finishIfDrained() {
        guard !completed, let code = exitCode else { return }
        cleanUpBrowserGroups()
        guard stdoutFinished, stderrFinished, browserPIDs.isEmpty else { return }
        if let forcedError {
            finish(.failure(forcedError))
        } else if let error = messages.last(where: { $0.type == "error" }) {
            finish(.failure(error.operationFailure))
        } else if code != 0 {
            finish(.failure(AppFailure.message(L10n.text("Fetchary hat den Vorgang beendet (Code %1$lld). Der letzte Stand bleibt erhalten.", Int64(code)))))
        } else if !outputBuffer.isEmpty {
            finish(.failure(AppFailure.message(L10n.text("Die Fetchary-Antwort ist unvollständig."))))
        } else {
            finish(.success(messages))
        }
    }

    func send(action: String) {
        guard action == "confirm" || action == "cancel" else { return }
        queue.async {
            guard !self.completed, let input = self.input else { return }
            do {
                var data = try JSONEncoder().encode(["action": action])
                data.append(0x0A)
                try input.write(contentsOf: data)
            } catch {
                self.abort(AppFailure.message(L10n.text("Die Anmeldebestätigung konnte nicht übergeben werden.")))
            }
        }
    }

    func cancel() {
        queue.async {
            self.cancellationRequested = true
            guard !self.completed else { return }
            // Cancellation may precede installation of the continuation.
            if self.process == nil {
                if self.completion != nil { self.finish(.failure(AppFailure.cancelled)) }
            } else {
                self.abort(AppFailure.cancelled)
            }
        }
    }

    private func abort(_ error: Error) {
        guard !completed else { return }
        if forcedError == nil { forcedError = error }
        stopChild()
        finishIfDrained()
    }

    private func stopChild() {
        try? input?.close()
        input = nil
        guard !stopRequested else { return }
        stopRequested = true
        if let child = process, child.isRunning {
            child.terminate() // Give the worker time for its four-second cleanup.
        }
        queue.asyncAfter(deadline: .now() + 5) {
            guard !self.completed else { return }
            self.cleanUpBrowserGroups()
            self.finishIfDrained()
        }
        queue.asyncAfter(deadline: .now() + 6) {
            guard !self.completed else { return }
            self.cleanUpBrowserGroups(force: true)
            if let child = self.process, child.isRunning {
                Darwin.kill(child.processIdentifier, SIGKILL)
            }
        }
        queue.asyncAfter(deadline: .now() + 7) {
            guard !self.completed else { return }
            self.cleanUpBrowserGroups(force: true)
            // A pipe unexpectedly inherited by another process must not leave
            // the engine slot occupied indefinitely. All known browser groups
            // must nevertheless be gone before releasing the continuation.
            if self.process?.isRunning != true, self.browserPIDs.isEmpty {
                self.finish(.failure(self.forcedError ?? AppFailure.cancelled))
            }
        }
    }

    private func cleanUpBrowserGroups(force: Bool = false) {
        guard !completed else { return }
        // Probe the GROUP rather than its leader. Renderer descendants can
        // outlive the original browser PID and still keep output pipes open.
        browserPIDs = Set(browserPIDs.filter { pid in
            let result = Darwin.kill(-pid, 0)
            return result == 0 || errno == EPERM
        })
        guard !browserPIDs.isEmpty else { return }
        if browserCleanupStartedAt == nil { browserCleanupStartedAt = Date() }
        let shouldKill = force || Date().timeIntervalSince(browserCleanupStartedAt!) >= 1
        for pid in browserPIDs {
            Darwin.kill(-pid, shouldKill ? SIGKILL : SIGTERM)
        }
        guard !browserCleanupPollScheduled else { return }
        browserCleanupPollScheduled = true
        queue.asyncAfter(deadline: .now() + 0.05) {
            guard !self.completed else { return }
            self.browserCleanupPollScheduled = false
            self.cleanUpBrowserGroups()
            self.finishIfDrained()
        }
    }

    private func finish(_ result: Result<[WorkerMessage], Error>) {
        guard !completed, let completion else { return }
        completed = true
        self.completion = nil
        self.onMessage = nil
        try? input?.close()
        input = nil
        completion.resume(with: result)
    }
}
