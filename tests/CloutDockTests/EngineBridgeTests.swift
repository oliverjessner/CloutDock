import Darwin
import Foundation
import XCTest
@testable import CloutDock

/// Exercise the native login boundary with a real local worker, without opening
/// a browser, contacting a platform or reading the user's account/session data.
final class EngineBridgeTests: XCTestCase {
    @MainActor
    func testLoginReadyArrivesOnMainActorBeforeConfirmationAndReleasesWorkerAfterCompletion() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [ProcessInfo.processInfo.environment["CLOUTDOCK_TEST_NODE"],
                          root.appendingPathComponent(".cache/node-v26.13.1-darwin-arm64/bin/node").path,
                          root.appendingPathComponent(".cache/node-v26.13.1-darwin-x64/bin/node").path,
                          "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
        guard let node = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is needed for the native engine login integration test.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloutDockLogin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("fixture.cjs")
        try #"""
        const fs = require('node:fs');
        const readline = require('node:readline');
        const lines = readline.createInterface({input: process.stdin});
        let account;
        const emit = value => process.stdout.write(JSON.stringify(value) + '\n');
        lines.on('line', line => {
          const value = JSON.parse(line);
          if (!account) {
            account = value.account;
            if (process.argv[2] === 'logout') {
              fs.writeFileSync(__dirname + '/logged-out', account.id);
              process.stdout.write(JSON.stringify({type:'logout_complete',accountId:account.id}) + '\n', () => process.exit(0));
              return;
            }
            fs.writeFileSync(__dirname + '/worker-pid', String(process.pid));
            // This notification precedes login_ready in the real protocol.
            // Zero deliberately owns no browser process group in this fixture.
            emit({type:'browser_pid',pid:0});
            emit({type:'login_ready'});
          } else if (value.action === 'confirm') {
            fs.writeFileSync(__dirname + '/confirmed', account.id);
            process.stdout.write(JSON.stringify({type:'login_complete',accountId:account.id}) + '\n', () => process.exit(0));
          }
        });
        """#.write(to: script, atomically: true, encoding: .utf8)

        let overrides = ["CLOUTDOCK_NODE_PATH": node, "CLOUTDOCK_ENGINE_PATH": script.path]
        let original = overrides.keys.reduce(into: [String: String]()) { values, key in
            if let value = getenv(key) { values[key] = String(cString: value) }
        }
        for (key, value) in overrides { setenv(key, value, 1) }
        defer {
            for key in overrides.keys {
                if let value = original[key] { setenv(key, value, 1) }
                else { unsetenv(key) }
            }
        }

        let bridge = EngineBridge()
        let account = SocialAccount(platform: .linkedin, url: "https://www.linkedin.com/in/example")
        let ready = expectation(description: "EngineBridge reports login readiness while its worker waits for confirmation")
        let login = Task { @MainActor in
            try await bridge.login(account, sessionDirectory: directory) {
                MainActor.preconditionIsolated()
                ready.fulfill()
            }
        }
        defer { login.cancel(); bridge.cancel() }

        await fulfillment(of: [ready], timeout: 5)
        let pid = try XCTUnwrap(Int32(String(contentsOf: directory.appendingPathComponent("worker-pid"), encoding: .utf8)))
        XCTAssertEqual(Darwin.kill(pid, 0), 0, "Readiness must arrive while the login worker is still running")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("confirmed").path),
                       "No confirmation may be sent before the caller explicitly confirms")

        bridge.confirmLogin()
        try await login.value
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("confirmed"), encoding: .utf8), account.id)
        XCTAssertEqual(Darwin.kill(pid, 0), -1, "Login must await worker exit and cleanup before releasing its engine slot")

        // A succeeding second operation verifies EngineBridge cleared its
        // active worker, rather than merely delivering the readiness callback.
        try await bridge.logout(account, sessionDirectory: directory)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("logged-out"), encoding: .utf8), account.id)
    }
}
