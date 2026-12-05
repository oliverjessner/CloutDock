# 0.3.0

- Open the freshly built local app automatically after a successful `npm run build:macos`.
- Discover public GitHub repositories and explicitly select projects to track under an existing GitHub account.
- Show repository stars, exact changes, saved sorting and comparable totals in the existing popover, separately from follower totals.
- Retain repository history when tracking is paused, recognize renames by GitHub ID and integrate repository updates into the existing refresh cycle.
- Show the running CloutDock version in Settings.
- Update Fetchary to 3.0.3 to extract exact repository stars from GitHub's React sidebar data.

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
