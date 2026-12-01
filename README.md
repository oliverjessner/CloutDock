# CloutDock ⚓

CloutDock keeps your social audience in the macOS menu bar.
See follower and subscriber counts across your accounts without opening every platform.
Click the total to open your overview while your accounts and measurements stay on your Mac.

![CloutDock follower overview with platform logos and German thousands separators](docs/evidence/native-german-thousands.png)

Click the number in the menu bar, choose Settings and enter your username or channel name. CloutDock creates the profile link for you and remembers the last successful measurement when a platform is unavailable. Close the popover to keep the total visible while automatic refreshes continue.

## What it does

- Follow accounts on Instagram, TikTok, LinkedIn, YouTube, X, Threads, Twitch, GitHub and Telegram.
- Keep multiple accounts for the same platform, with your own labels.
- Keep the total visible in the menu bar, with a compact indicator for incomplete or stale data and precision details in its tooltip.
- See ↑, ↓ or – beside the total and in the menu bar, compared with the immediately previous completed refresh.
- Refresh every 30 minutes, hourly, every six hours or daily.
- Add static entries with a name and a fixed count, included in the total without a network request.
- Store accounts, settings, measurements and every completed fetch locally in SQLite.
- Pause individual accounts and keep their recorded measurements.
- Sign in through a separate browser when a platform requires it.
- Adapt the native glass interface to light mode, dark mode and accessibility preferences.
- Use German, English or Spanish, switch instantly in Settings → Language, or follow the system language.
- Recognize platforms by their genuine logos and brand colors, bundled locally for offline display.

Availability depends on what each platform exposes. See the [platform notes](docs/COMPATIBILITY.md).

Language selection is saved on your Mac and also controls numbers, dates, status messages and native menus. See the [localization notes](docs/LOCALIZATION.md).

## Install

Requires macOS 14 or newer. Open the locally built `dist/CloutDock.app`, or copy it into Applications. Launching the app adds its total to the menu bar. The app includes its own runtime and browser; using it does not require a separate Node installation.

Build the local app with `npm run build:macos`, or create its release DMG with `npm run dist:mac`.

## Understand your total

YouTube and Telegram report subscribers; the other supported platforms report followers. The total counts subscriptions across accounts, rather than distinct people or reach. Unknown values stay unknown, and a reported zero stays zero.

A failed refresh retains the last successful count and its original timestamp. Rounded values and unknown precision are marked; changes appear only when two exact, comparable measurements exist.

The total's arrow compares reported totals across the same active accounts and fixed values. It appears after two comparable refreshes, stays hidden during a refresh and disappears when data is missing or stale. Changing the active accounts or a fixed value starts a new comparison baseline. Rounded counts keep their precision markings; the arrow describes a change in reported numbers.

In Settings → Add, choose Static to enter a name and a whole-number count. You can edit or pause it like an account. Its value stays fixed until you change it.

## Keep control of your accounts

Click the menu bar total to open or close the overview below it. Closing the popover leaves CloutDock running and the total visible. With the overview open, use `⌘R` to refresh, `⌘,` for Settings and `⌘Q` or the Quit action to stop the app completely.

Passwords are entered in the separate browser. Saved sessions stay on your Mac with private file permissions; their contents are not encrypted. Remove a local session in Settings whenever you want.

## Who it is for

- Creators tracking several social profiles.
- Maintainers following public community accounts.
- People who prefer a compact, local overview.

## Changelog

See the [changelog](docs/changelog.md) for release notes and changes.

## Publishing

Run on Apple Silicon with macOS 14+, Node.js 26+, Xcode with XCTest, Homebrew and an authenticated GitHub CLI. Both this checkout and `../homebrew-tap` must be on `main`; the tap must have no unrelated changes. Set the version in `package.json` and the first heading of `docs/changelog.md` to the same `X.Y.Z` value. The app bundle receives that version during the build.

```sh
npm run publish -- --dry-run
npm run publish
```

The publisher commits pending changes, runs the Node and Swift tests, creates the ARM64 DMG, pushes the tested commit and version tag, and uploads the DMG, `SHA256SUMS` and release manifest to a GitHub draft. After verifying the uploaded bytes it publishes the release, updates and pushes `Casks/cloutdock.rb` and the README in the tap, then cleans disposable build output. `HOMEBREW_TAP_DIR` can override the neighboring tap path. Builds and downloads never include account databases or browser sessions.

Assets are kept in `dist/releases/vX.Y.Z/`. A failed publish keeps its artifacts. To finish the same clean, tagged commit, use `npm run publish -- --resume`; if only the Homebrew step failed, use `npm run publish:brew`. Existing published assets are never replaced.

If the draft and tagged DMG already exist but you have since edited the checkout, finish uploading the original artifacts with:

```sh
npm run publish -- --resume --resume-artifacts
```

This verifies the preserved DMG, checksums and manifest against the existing tag before uploading. It does not rebuild, commit changes, push source or move the tag. Local artifacts remain available and cleanup is skipped.

```sh
npm run cleanup                # Preview
npm run cleanup -- --apply     # Remove recognized disposable output
```

Cleanup preserves the current app, current release, user data and unverified files. It retains active previous app bundles and only removes older DMGs whose SHA-256 matches their published GitHub asset. Publish and cleanup share a lock. The current build is locally ad hoc signed; the workflow does not provide Developer ID signing or Apple notarization.

## License

Application code: [MIT License](LICENSE), copyright © 2026 Oliver Jessner.
Third-party platform artwork retains its original rights;
see the [brand sources and attribution](Sources/CloutDock/BrandAssets/README.md).
