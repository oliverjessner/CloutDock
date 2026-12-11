# 0.3.1

- Upgrade Fetchary to 3.2.1 and retain cookie-deletion coverage with its earlier LinkedIn login-wall detection.
- Synchronize release versions and prepare missing changelog notes from package.json before publishing.

# 0.3.0

- Preview the latest available post for Instagram, TikTok, Threads, X and LinkedIn inside the existing account popover.
- Cache one post per account for 15 minutes, preserve it through fetch failures and refresh posts only on demand.
- Route Command-R to the visible detail, revalidate expired post caches on popover reopening and expose each account as one accessible action.
- Expand captions based on their rendered layout and distinguish unavailable text and blocked post requests.
- Show repository stars, exact changes, saved sorting and comparable totals in the existing popover, separately from follower totals.
- Retain repository history when tracking is paused, recognize renames by GitHub ID and integrate repository updates into the existing refresh cycle.
- Show the running CloutDock version in Settings.

# 0.2.0

- Keep npm dependencies and the lockfile in the repository root for installation, tests and app packaging.
- Update the bundled Fetchary engine to 3.0.2, including response-cookie deletion when the server sends a placeholder value.
- Remove the temporary LinkedIn cookie adapter and use Fetchary's session handling directly.

# 0.1.0

- Show the total follower count in the macOS menu bar.
- Open the account overview directly below the menu bar.
- Track Instagram, TikTok, LinkedIn, YouTube, X, Threads, Twitch, GitHub and Telegram.
- Add multiple accounts by platform and username.
- Add static entries with a name and a fixed count.
- Show ↑, ↓ or – when the total changes between refreshes.
- Refresh every 30 minutes, hourly, every six hours or daily.
- Pause, edit and remove individual accounts.
- Keep the last known count when a platform cannot be reached.
- Sign in through a separate browser and reuse the local session.
- Store accounts, settings and fetch history locally in SQLite.
- Switch between German, English and Spanish.
- Display authentic platform logos and brand colors.
- Bundle the runtime and browser for standalone use.
