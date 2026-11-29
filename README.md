# CloutDock ⚓

CloutDock puts your social audience in the macOS Dock.
See follower and subscriber counts across your accounts without opening every platform.
Keep your accounts, measurements and optional sign-in sessions on your Mac.

![CloutDock showing a real public GitHub follower measurement](docs/evidence/native-dark.png)

Add a profile or channel URL in Settings, then refresh the overview. CloutDock remembers the last successful measurement when a platform is unavailable, and keeps refreshing while its window is closed.

## What it does

- Follow accounts on Instagram, TikTok, LinkedIn, YouTube, X, Threads, Twitch, GitHub and Telegram.
- Keep multiple accounts for the same platform, with your own labels.
- Show a compact total in the Dock, with indicators for incomplete, stale or approximate data.
- Refresh every 15 minutes, hourly, every six hours or daily.
- Pause individual accounts and keep their recorded measurements.
- Sign in through a separate browser when a platform requires it.
- Adapt the native glass interface to light mode, dark mode and accessibility preferences.

Availability depends on what each platform exposes. See the [platform notes](docs/COMPATIBILITY.md).

## Install

Requires macOS 14 or newer. Open the locally built `dist/CloutDock.app`, or copy it into Applications. The app includes its own runtime and browser; using it does not require a separate Node installation.

There is no published download release yet. Source builds and local signing are documented in the [build guide](docs/BUILD.md).

## Understand your total

YouTube and Telegram report subscribers; the other supported platforms report followers. The total counts subscriptions across accounts, rather than distinct people or reach. Unknown values stay unknown, and a reported zero stays zero.

A failed refresh retains the last successful count and its original timestamp. Rounded values and unknown precision are marked; changes appear only when two exact, comparable measurements exist.

## Keep control of your accounts

Close the window to leave CloutDock running. Click its Dock icon to return, use `⌘R` to refresh, `⌘,` for Settings and `⌘Q` to quit completely.

Passwords are entered in the separate browser. Saved sessions stay on your Mac with private file permissions; their contents are not encrypted. Remove a local session in Settings whenever you want.

## Who it is for

- Creators tracking several social profiles.
- Maintainers following public community accounts.
- People who prefer a compact, local overview.

## Changelog

See the [changelog](docs/changelog.md) for release notes and changes.

## License

MIT
