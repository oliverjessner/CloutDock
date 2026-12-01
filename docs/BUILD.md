# Build CloutDock on macOS

Requirements: macOS 14+, Xcode Command Line Tools with Swift 5.9+, Internet access for the initial runtime and browser downloads. The build targets the architecture of the build Mac (Apple Silicon or Intel); it does not produce a universal binary.

Platform logos are checked-in PDF/SVG assets. SwiftPM packages them into `CloutDock_CloutDock.bundle`; the build script verifies every platform PDF and copies that resource bundle into the app. No logo download or image conversion tool is required to build or run CloutDock. Sources and third-party rights are recorded in [BrandAssets](../Sources/CloutDock/BrandAssets/README.md).

The same resource bundle contains the German, English and Spanish `.lproj` catalogs. The build rejects a bundle missing any `Localizable.strings`; the wrapper declares all three supported languages. See [localization](LOCALIZATION.md).

```bash
bash scripts/build-macos.sh
```

Output: `dist/CloutDock.app`. Open it in Finder; CloutDock starts in the menu bar. Click its total to open the overview popover. Existing app bundles are retained as `CloutDock.previous.app`, with a timestamp when necessary.

The script downloads the official portable Node.js 26.13.1 archive, validates its pinned SHA-256, installs the exact Fetchary archive through `engine/package-lock.json`, verifies its API and matching package-local Chrome, runs the Node tests, compiles Swift, generates the existing icon artwork, packages all runtime files and signs the app ad hoc. Node is bundled from the official distribution because Homebrew Node depends on machine-specific libraries. No account credentials or signing identity are required.

## Dependency contract

Fetchary is pinned to `98b7fbe04730d9f6c61d671cdcca8533d79d3ed8`, package version 3.0.0, Node >=26. The dependency pin, resolved versions and integrity hashes from the supplied prototype are retained. npm did not provide 3.0.0 when this app was built.

Public APIs used: `extractSocialInsights`, `login`, `logout`, and their `launchBrowser` option. One internal path, `src/capture/browser-runtime.js`, resolves the matching browser. It is bound to this commit and checked by `scripts/verify-engine.cjs`; review it before a Fetchary upgrade. See [engine protocol](../engine/README.md) and [sources](SOURCES.md).

The bundle contains `Contents/MacOS/runtime/node` and the complete `Contents/Resources/engine` tree, including Fetchary's `.fetchary-browsers` directory. Runtime paths derive from the bundle, independently of the working directory. Node startup hooks, external TLS overrides and all inherited Puppeteer overrides are removed before worker launch.

## Menu bar behavior

CloutDock runs as a menu bar app. Its total stays visible while the overview popover is closed, and automatic refreshes continue. Launching the app does not create a normal desktop window. Use the menu bar total to open the UI, and the Quit action to stop the app and its worker.

## Local state

Normal data directory: `~/Library/Application Support/CloutDock/`.

- `cloutdock.sqlite`: settings, configured social/static accounts, measurements and individual fetch attempts; directory permissions `700`, database permissions `600`. Uses the macOS SQLite library, with no additional runtime dependency.
- `state.json`: retained legacy input. When no database exists, its valid contents are imported transactionally without modifying the JSON file. Account IDs, histories, preferences and session identities are preserved. A previous 15-minute interval becomes 30 minutes; other intervals retain their values. Once a database exists it is authoritative, so the legacy file is not imported again.
- `sessions/`: Fetchary's separate, unencrypted cookie files, private permissions. Names are scoped to the account UUID. An account's local session is removed before deleting or changing its identity, including interrupted-login leftovers.

Accounts, settings, bounded display histories and fetch attempts are stored in separate tables. Each completed fetch commits its account update and one attempt in a single transaction before the next account starts. Equal counts are retained as separate observations; missing/error counts stay NULL and never copy the last good count. Attempts keep timestamps, status, precision, source and the configured interval for future comparisons. Legacy successful samples have an unknown interval; migration does not invent past failed attempts. Static values are manual samples, not fabricated fetch attempts.

SQLite `*_at` timestamps use seconds since 2001-01-01 UTC (Foundation's reference date), preserving the original fractional `Date` exactly. For inspection in SQLite, use `datetime(attempted_at + 978307200, 'unixepoch')`. Counts remain integers and precision may remain unknown.

Writes validate the state, use parameter binding and SQLite transactions, and retain prior committed data on failure. Initial creation/import is completed in a private staging database before publication. Corrupt or incompatible existing databases fail closed and remain in place; the app does not silently revert to the old JSON. Keep a copy before investigating damaged files. Fetchary session cookies remain in their separate private directory.

For isolated developer checks, `CLOUTDOCK_DATA_DIR` may specify an absolute data directory. `CLOUTDOCK_NODE_PATH` and `CLOUTDOCK_ENGINE_PATH` are explicit developer overrides for the worker; ordinary launches need none of them. These overrides are distinct from the stripped Node/Puppeteer environment variables.

## Verification

```bash
npm test
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

On this Mac the selected Command Line Tools lack XCTest; the command-scoped `DEVELOPER_DIR` above uses the installed full Xcode without changing `xcode-select`. Swift tests include actual subprocess/pipe/cancellation checks and use the downloaded Node when available. `CLOUTDOCK_TEST_NODE` can explicitly select a Node binary for those tests. The shared URL fixtures are tested by both Swift and Node.

Optional live browser lifecycle checks (opens temporary Chrome windows, performs no authenticated login):

```bash
node engine/test/worker-lifecycle-live.cjs
```

See [actual validation](VALIDATION.md) and the [Mac acceptance checklist](MAC_ACCEPTANCE.md). Offline fixtures establish integration behavior; they do not prove live support for every platform.

## Public distribution

The local app is ad hoc signed. Developer-ID signing, hardened-runtime entitlements for Node, signing of nested browser components and Apple notarization still require a separate release process. Upstream Chrome signatures and component licenses are preserved by this development build. No notarized release or Intel acceptance is claimed.
