# CloutDock ⚓

CloutDock keeps your social audience in the macOS menu bar.
See follower and subscriber counts across your accounts without opening every platform.
Click the total to open your overview while your accounts and measurements stay on your Mac.

![CloutDock follower overview with platform logos and German thousands separators](docs/screenshots/native-german-thousands.png)

Click the number in the menu bar, choose Settings and enter your username or channel name. CloutDock creates the profile link for you and remembers the last successful measurement when a platform is unavailable. Close the popover to keep the total visible while automatic refreshes continue.

## What it does

- Follow accounts on Instagram, TikTok, LinkedIn, YouTube, X, Threads, Twitch, GitHub and Telegram.
- Keep multiple accounts for the same platform, with your own labels.
- Open Instagram, TikTok, Threads, X and LinkedIn accounts to preview the latest available post, with a local 15-minute cache.
- Preview YouTube video titles and supplied thumbnails in the same detail view, with available video details, content-only refresh and local caching.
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

Requires macOS 14 or newer on Apple Silicon (M1 or later).

**Download:** Get the ARM64 `.dmg` from the [latest GitHub release](https://github.com/oliverjessner/CloutDock/releases/latest), open it and drag `CloutDock.app` into Applications.

**Homebrew:**

```sh
brew update
brew install --cask oliverjessner/tap/cloutdock
```

Launch CloutDock from Applications to add its total to the menu bar. The app includes its own runtime and browser; using it does not require a separate Node installation.

Build and open the local app with `npm run build:macos`, or create its release DMG with `npm run dist:mac`.

To release a new version, change only `version` in `package.json` and run `npm run publish`. The publisher synchronizes the lockfile and macOS version metadata before refreshing screenshots, committing, testing and building. The app, DMG, GitHub release and Homebrew cask use that same version.

Existing release notes are kept. A new changelog section uses `Unreleased` notes when available, otherwise commit subjects since the previous release tag; older release sections remain intact. `npm run publish -- --dry-run` previews the changes without writing files. `--resume` keeps the original release commit, and `--resume --resume-artifacts` recovers preserved artifacts without synchronizing source files.

The publisher refreshes the native overview and Settings screenshots before creating the release commit. You can also run `npm run screenshots` separately; see the [screenshot workflow](docs/SCREENSHOTS.md) for capture IDs and demo data.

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

## License

MIT
