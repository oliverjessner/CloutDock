import Foundation
import Darwin
import XCTest
@testable import CloutDock

/// Actual subprocesses exercise pipe draining and cancellation independently of
/// Fetchary or the network. These tests never read the user's account state.
final class WorkerProcessTests: XCTestCase {
    private var originalLanguage = AppLanguage.system
    override func setUp() { originalLanguage = L10n.language; L10n.language = .german }
    override func tearDown() { L10n.language = originalLanguage }
    private func fixture(_ source: String) throws -> (URL, URL, URL) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
                          root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
                          root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
                          "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for actual worker-process tests.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.cjs")
        try source.write(to: script, atomically: true, encoding: .utf8)
        return (URL(fileURLWithPath: node), script, directory)
    }

    func testResultWaitsForProcessExitAndDrainsBothPipes() async throws {
        let (node, script, directory) = try fixture("""
        process.stdin.resume();
        process.stdout.write('{"type":"result"}\\n');
        process.stderr.write('diagnostic'.repeat(16000));
        setTimeout(() => process.exit(0), 250);
        """)
        let operation = WorkerProcess(node: node, script: script)
        let start = Date()
        let messages = try await operation.run(command: "fetch", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 5, onMessage: { _ in })
        XCTAssertEqual(messages.map(\.type), ["result"])
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.2)
    }

    func testCancellationAwaitsChildCleanup() async throws {
        let (node, script, directory) = try fixture("""
        const fs = require('node:fs');
        process.stdin.resume();
        process.on('SIGTERM', () => setTimeout(() => {
          fs.writeFileSync(__dirname + '/cleaned', 'yes'); process.exit(0);
        }, 220));
        process.stdout.write('{"type":"ready"}\\n');
        setInterval(() => {}, 1000);
        """)
        let operation = WorkerProcess(node: node, script: script)
        let ready = expectation(description: "worker installed cancellation handler")
        let task = Task {
            try await operation.run(command: "login", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 5) { message in
                if message.type == "ready" { ready.fulfill() }
            }
        }
        await fulfillment(of: [ready], timeout: 5)
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancellation must fail the operation") }
        catch { XCTAssertEqual(error.localizedDescription, "Vorgang abgebrochen.") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("cleaned").path), "A new operation must not start before cleanup has finished")
    }

    @MainActor
    func testLoginNotificationsReachMainActorWhileWorkerWaitsForConfirmation() async throws {
        let (node, script, directory) = try fixture("""
        const readline = require('node:readline');
        let started = false;
        const lines = readline.createInterface({input: process.stdin});
        lines.on('line', line => {
          if (!started) {
            started = true;
            // PID zero is intentionally unowned; this case verifies callback
            // isolation rather than browser-group cleanup, which has its own tests.
            process.stdout.write('{"type":"browser_pid","pid":0}\\n');
            process.stdout.write('{"type":"login_ready"}\\n');
          } else if (JSON.parse(line).action === 'confirm') {
            process.stdout.write('{"type":"login_complete"}\\n', () => process.exit(0));
          }
        });
        """)
        let operation = WorkerProcess(node: node, script: script)
        let ready = expectation(description: "main-actor login callback delivered before worker completion")
        let completed = expectation(description: "main-actor terminal notification delivered")
        let messages = try await operation.run(command: "login",
            account: SocialAccount(platform: .github, url: "https://github.com/example"),
            sessionDirectory: directory, timeout: 5) { message in
                MainActor.preconditionIsolated()
                if message.type == "login_ready" {
                    ready.fulfill()
                    operation.send(action: "confirm")
                }
                if message.type == "login_complete" { completed.fulfill() }
            }
        await fulfillment(of: [ready, completed], timeout: 2)
        XCTAssertEqual(messages.map(\.type), ["browser_pid", "login_ready", "login_complete"])
    }

    func testOversizedOutputIsRejectedAndChildStops() async throws {
        let (node, script, directory) = try fixture("""
        process.stdin.resume();
        process.stdout.write('x'.repeat(70000));
        setInterval(() => {}, 1000);
        """)
        let operation = WorkerProcess(node: node, script: script)
        do {
            _ = try await operation.run(command: "fetch", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 5, onMessage: { _ in })
            XCTFail("Unbounded protocol output must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("zu groß")) }
    }

    func testDeadlineTerminatesSilentWorker() async throws {
        let (node, script, directory) = try fixture("process.stdin.resume(); setInterval(() => {}, 1000);")
        let operation = WorkerProcess(node: node, script: script)
        let start = Date()
        do {
            _ = try await operation.run(command: "fetch", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 0.2, onMessage: { _ in })
            XCTFail("Silent workers must have a deadline")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Zeitüberschreitung")) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testWorkerCrashCleansDetachedBrowserGroupBeforeReturning() async throws {
        let (node, script, directory) = try fixture(#"""
        const fs = require('node:fs');
        const {spawn} = require('node:child_process');
        const browser = spawn(process.execPath, ['-e', `
          process.on('SIGTERM', () => {});
          setInterval(() => {}, 1000);
          process.send('ready');
        `], {detached: true, stdio: ['ignore', 1, 2, 'ipc']});
        browser.on('message', () => {
          fs.writeFileSync(__dirname + '/browser-pid', String(browser.pid));
          process.stdout.write(JSON.stringify({type: 'browser_pid', pid: browser.pid}) + '\n', () => process.exit(1));
        });
        """#)
        let operation = WorkerProcess(node: node, script: script)
        let start = Date()
        do {
            _ = try await operation.run(command: "fetch", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 5, onMessage: { _ in })
            XCTFail("A crashed worker must fail the operation")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Code 1"), error.localizedDescription) }
        let pid = try XCTUnwrap(Int32(String(contentsOf: directory.appendingPathComponent("browser-pid"), encoding: .utf8)))
        addTeardownBlock { Darwin.kill(-pid, SIGKILL) }
        XCTAssertEqual(Darwin.kill(-pid, 0), -1, "The continuation must retain its engine slot until the detached browser group has exited")
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "Inherited browser pipes must not defer crash cleanup until the request deadline")
    }


    func testCrashCleansRendererGroupAfterBrowserLeaderHasExited() async throws {
        let (node, script, directory) = try fixture(#"""
        const fs = require('node:fs');
        const {spawn} = require('node:child_process');
        const rendererSource = "process.on('SIGTERM',()=>{});setInterval(()=>{},1000);process.send('ready');";
        const browserSource = `
          const {spawn}=require('node:child_process');
          const renderer=spawn(process.execPath,['-e',${JSON.stringify(rendererSource)}],{stdio:['ignore',1,2,'ipc']});
          renderer.on('message',()=>process.exit(0));
        `;
        const browser=spawn(process.execPath,['-e',browserSource],{detached:true,stdio:['ignore',1,2]});
        browser.on('exit',()=>{
          fs.writeFileSync(__dirname+'/browser-pid',String(browser.pid));
          process.stdout.write(JSON.stringify({type:'browser_pid',pid:browser.pid})+'\n',()=>process.exit(1));
        });
        """#)
        let operation = WorkerProcess(node: node, script: script)
        do {
            _ = try await operation.run(command: "fetch", account: SocialAccount(platform: .github, url: "https://github.com/example"), sessionDirectory: directory, timeout: 5, onMessage: { _ in })
            XCTFail("A crashed worker must fail the operation")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Code 1"), error.localizedDescription) }
        let pid = try XCTUnwrap(Int32(String(contentsOf: directory.appendingPathComponent("browser-pid"), encoding: .utf8)))
        addTeardownBlock { Darwin.kill(-pid, SIGKILL) }
        XCTAssertEqual(Darwin.kill(pid, 0), -1, "The browser leader has already exited")
        XCTAssertEqual(Darwin.kill(-pid, 0), -1, "Renderer descendants must be cleaned even after their group leader has exited")
    }

}
