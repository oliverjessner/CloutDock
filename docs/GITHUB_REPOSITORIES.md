# GitHub repository tracking

Select a GitHub account in the main popover to open its repositories. The account's main number and the menu-bar total continue to count followers. Repository stars have a separate summary and never enter either follower total.

Use the management button or **Discover repositories** to load public projects. Forks and archived projects are hidden initially; optional filters reveal them. Search filters the list, and Select/Deselect all applies to visible results. Hidden selections are retained. Nothing changes until **Save selection**; Cancel discards the draft selection. An existing tracked repository missing from discovery remains available for an explicit decision rather than being silently disabled.

The detail view reads local data immediately. It does not refresh on opening. Stars, change and repository-name sorting are saved locally. Both accounts and repositories have native context menus, and the same actions are available through normal controls. The app keeps its existing popover dimensions and SwiftUI glass appearance.

## Data sources

Discovery uses the unauthenticated public [`GET /users/{username}/repos`](https://docs.github.com/en/rest/repos/repos#list-repositories-for-a-user) API, follows validated GitHub pagination links, and handles primary/secondary rate limits. It sends no saved platform cookies or mandatory login. Discovery star counts are selection metadata only: they are never inserted as measurements.

Measurements use the installed Fetchary public API, `extractSocialInsights(repoUrl)`, with the existing extraction options and worker lifecycle. Its actual repository response is `data.platform == "github"`, `data.kind == "repository"`, `data.metrics.stars` and `data.sources.stars.approximate`. CloutDock validates this identity and metric independently. An absent, invalid or failed value never becomes zero. Unknown or approximate precision displays `≈`, and exact deltas require consecutive exact measurements.

**Verified with Fetchary 3.0.3:** live worker measurements succeeded for CloutDock (2 stars), fetchary (7) and oj-designsystem (1), with exact precision and source `payload.sidebarAbout.stargazerCount`. The direct one-argument `extractSocialInsights(repoUrl)` call agreed with the worker, and public discovery returned 37 repositories. See [the 3.0.3 live evidence](evidence/github-repositories-live-3.0.3.json). These are observations at verification time, not example values or promises about future counts. The earlier [3.0.2 failure evidence](evidence/github-repositories-live.json) is retained as history; its React sidebar parser limitation was resolved in 3.0.3. The current 3.2.0 pin retains that fix; a live GitHub regression check is included with the [latest-post verification](evidence/latest-post-live.json).

Discovery is bounded to 1,000 public repositories and tracking to 1,000 retained repositories across accounts. Exceeding the discovery limit reports an error instead of presenting a truncated selection. Rate-limited requests stop without repeated automatic discovery attempts; retry after GitHub's limit resets. Each extraction has the existing worker timeout and cancellation support.

## Refresh and comparisons

The existing scheduler and serial worker are reused, with at most one worker operation at a time:

- Global refresh updates active accounts and the active repositories of enabled GitHub accounts.
- GitHub account refresh updates that account and its active repositories.
- Repository refresh updates only that repository.
- Saving newly selected repositories starts their first measurement. Stopping tracking retains history and prevents future refreshes; selecting the same repository again reuses that history.

Repository failures are isolated from the remaining repositories and account refreshes. Successful measurements and failure metadata are persisted separately, so a failed fetch retains the latest valid count. Summary deltas compare completed, exact refresh totals with an identical active repository cohort. A selection change clears the comparison baseline; adding or removing projects does not appear as organic star growth or loss.

## Persistence and native components

SQLite schema 3 adds `tracked_repositories`, `repository_samples`, `repository_refresh_totals` and `repository_settings`. Existing schema 1 and 2 databases migrate transactionally and retain their account rows, audience samples, fetch attempts and follower totals. Repository measurements reuse `AudienceSample` with the distinct `stars` metric; existing account tables and validation still accept only the account's follower/subscriber metric.

Repositories have internal UUIDs, a parent account, a stable GitHub ID when available, canonical owner/name URL, enabled state and creation time. Canonical URLs and parent-scoped GitHub IDs prevent duplicates. Stable-ID renames retain the internal ID and history. Disabling tracking retains samples; deleting a parent account follows the existing cascade deletion strategy. Samples retain the existing one-year/40,000-value bounds. Each account stores its last two repository refresh totals for comparisons.

Presentation, discovery/worker I/O, domain selection/aggregation and persistence have separate responsibilities. `DashboardView` dispatches platform-specific detail views while retaining the existing overview for other platforms. The UI reuses `GlassBackground`, `glassCard`, `PlatformMark`, `StorageNotice`, native buttons, pickers, toggles, menus and the existing accent/status colors. The available oj-designsystem contains CSS/HTML/JavaScript components rather than native SwiftUI components, so importing it into this native view would require a parallel web UI. No dependency or webview was added.

## Validation and manual acceptance

Automated coverage includes discovery pagination/rate limits, the real Fetchary API with controlled HTTP fixtures, URL normalization, missing/invalid/approximate metrics, selection and stable-ID renames, schema migration/rollback, persistence, scoped refreshes, failure isolation, aggregate cohort comparisons and unchanged follower totals.

Run the complete checks with `npm test` and `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer npm run test:swift`. The latter also compiles the native views. Live evidence is recorded separately from deterministic tests; passing fixtures do not establish that the current upstream parser can read GitHub's live markup.

Initial feature validation on 2026-12-05 passed the complete Node suite (235/235) and Swift suite (107/107), including native-view compilation, repository persistence/aggregation and local-worker refresh integration. `npm run check:engine`, all three localization property-list checks and `git diff --check` passed. The two lockfile root-version fields were synchronized with the existing 0.3.0 package version.

After upgrading the exact Fetchary pin, install-script approval and lockfile to 3.0.3, the complete engine suite passed 82/82 tests and the engine-layout suite passed 16/16, with no skips. The current-React-markup integration test now requires an exact star measurement instead of accepting an unavailable result. The source engine's pinned Fetchary API and bundled browser checks passed, and the live checks above confirmed real star measurements. No packaged app build, installed-app update or publication was performed.

Manual acceptance still needs a freshly built app: navigate from GitHub to detail and back; use context menus with mouse and keyboard; select/filter/cancel/save; restart and verify restored selection and sort; stop/reactivate tracking; check narrow fixed-size content in light/dark mode and increased contrast. Repeat a live refresh through the packaged app and verify exact growth/loss and the unchanged follower total. No release or installed app is updated by source changes alone.
