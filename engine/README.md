# Fetchary bridge

The native app starts a fresh `node worker.cjs` process for each `fetch`,
`fetch_repository`, `discover_repositories`, `login` or `logout` operation.
Account operations take this JSON request on the first stdin line:

```json
{"account":{"id":"UUID","platform":"github","url":"https://github.com/example","useSession":false},"sessionDir":"/absolute/private/sessions"}
```

Only `login` expects another line. When the worker emits `{"type":"login_ready"}`,
the app offers the user a confirmation action. Send `{"action":"confirm"}` only
after the user finishes signing in. `{"action":"cancel"}`, EOF, a deadline, or
SIGTERM cancels without deliberately saving a new session. Credentials are entered
in the platform's visible browser and never forwarded through this protocol.

LinkedIn sign-in starts at `https://www.linkedin.com/login`, because anonymous
profile navigation can return HTTP 999 and close the login browser before the
confirmation step. The stored profile URL and fetch target remain unchanged;
the same account-scoped session still belongs to the original LinkedIn host.
Verified login-navigation blocks (403, 429 or 999) use the safe `login_blocked`
protocol code. Native callbacks enter the main actor before updating login UI.

Fetchary 3.2.0 applies response cookie updates and deletions in memory before
following HTTP redirects, respecting domain, path, expiry and secure-cookie
rules. It also honors deletions of expired cookies when the server supplies a
placeholder value that would be invalid for a new cookie. CloutDock uses that
upstream handling directly, without a separate
LinkedIn transport adapter. Chromium retains ownership of browser-managed
cookies. Refreshes do not write those updates back to the saved session file.

The result for `fetch` has these keys:

```json
{"type":"result","accountId":"UUID","count":127,"metric":"followers","approximate":false,"status":"available","reason":null,"fetchedAt":"2026-11-29T12:00:00.000Z","source":"profile.followers"}
```

- `count: null` is unavailable and must not replace a previous observation.
- `count: 0` is a genuine observed zero.
- `metric` is `subscribers` for YouTube and Telegram, otherwise `followers`.
- `approximate: null` means unknown precision. It must not be presented as exact.
- A guarded matching public value can accompany `status: login_required`. Retain
  that status in the interface even when the value is usable.
- An observation timestamp is not evidence of account uniqueness. Summed counts
  are subscriptions across accounts, not distinct people or reach.
- `source` identifies the Fetchary parser field; it is not HTML or executable UI.
- Errors are bounded, sanitized reason codes. No raw HTML, cookies, or upstream
  exception details are returned.

Supported platform IDs: `instagram`, `tiktok`, `linkedin`, `youtube`, `x`,
`threads`, `twitch`, `github`, `telegram`. Account requests accept full HTTPS
profile/channel URLs; posts and repository URLs cannot become social accounts.

GitHub child repositories use `fetch_repository` with a separate request:

```json
{"repository":{"id":"REPOSITORY_UUID","accountId":"ACCOUNT_UUID","url":"https://github.com/owner/project"},"sessionDir":"/absolute/private/sessions"}
```

Its `repository_result` response includes `repositoryId`, the parent `accountId`
and `metric: "stars"`. Star measurements use Fetchary's `extractSocialInsights`
and remain separate from account followers and the menu-bar total.
`discover_repositories` uses the account request to return public GitHub REST
selection metadata; discovery counts never enter measurement history. See
[GitHub repository tracking](../docs/GITHUB_REPOSITORIES.md).

`fetch_latest_post` accepts the same account/session request for Instagram,
TikTok, Threads, X, LinkedIn and YouTube. Its `latest_post` response contains a validated,
normalized `post` or an explicit null after a successful empty extraction.
All six content platforms use `extractPosts`. Fetchary 3.2.0 supplies verified
YouTube uploads with titles and declared previews. One optional selected-watch
`extractPosts` call can enrich real text/date/media; failures preserve the channel
card while cancellation/deadlines propagate. Canonical watch URLs, provenance
and requested channel identity remain validated. The adapter verifies ownership, deduplicates results and
selects the newest valid date, or the first eligible undated post. Post errors
use stable `latest_post_network`, `latest_post_timeout`, `latest_post_blocked`,
`latest_post_unavailable`, `latest_post_failed` and `unsupported_posts` codes.
An unavailable TikTok extraction retains its prior cache and checked-at value. Authenticated LinkedIn
HTTP 999 is retained by Fetchary and reported as a block, without exposing
session details. Native caching and lazy navigation never add
post requests to a follower-refresh batch. See [latest post](../docs/LATEST_POST.md).

## Lifecycle and dependency

The repository root's [package.json](../package.json) pins the published npm
release [Fetchary 3.2.0](https://www.npmjs.com/package/fetchary/v/3.2.0) to the exact
version `3.2.0`. The root [package-lock.json](../package-lock.json) records
dependency versions and integrity hashes. Install from the repository root:

```bash
npm ci
```

There is one maintained npm manifest, lockfile and dependency installation.
Older checkouts must retire `engine/node_modules` before installing at the root;
otherwise Node can resolve that older dependency tree before `node_modules` at
the root. Do not install a second dependency tree inside `engine/`.

Fetchary's `postinstall` downloads the matching Chrome for Testing into
`node_modules/fetchary/.fetchary-browsers`. The root `allowScripts` approves
Fetchary 3.2.0's browser installation step for npm versions that require explicit
lifecycle-script approval. The macOS build uses `npm ci --omit=dev` at the root
and copies the root manifest, lockfile and `node_modules` alongside the workers
in `CloutDock.app/Contents/Resources/engine`. The app also bundles Node 26+ and
the package-local browser for standalone use.

Fetchary's public `launchBrowser` option is wrapped to close browsers before
worker exit. Resolving the package's matching Chrome executable currently uses
the **pinned internal** `src/capture/browser-runtime.js` launcher because Fetchary
does not expose public browser-disposal or executable-resolution APIs. Recheck
this adapter before changing the Fetchary pin. The worker forwards the original
launch settings unchanged (including network guards and verified TLS).

Each fetch gets a 65-second overall deadline, with Fetchary request phases limited
to 30 seconds. Login gets five minutes. Cleanup waits up to four seconds for each
owned Chromium browser before terminating that browser’s process group. The worker also emits `{ "type": "browser_pid", "pid": 12345 }` for each owned browser. The native host retains these PIDs and allows a cleanup margin before force-stopping a worker and its known browser groups.

The native host removes inherited Node/Puppeteer overrides before launch; the worker clears them again before resolving Fetchary and launching Chrome. The pinned package-local browser remains independent of the current directory and a home Puppeteer cache.

Session names are `cloutdock-<account.id>`. The explicit app-private session directory
is passed to Fetchary. Fetchary persists session cookies with private POSIX
permissions but **does not encrypt them**. No Chrome cookie import is performed.
Public extractions do not access saved sessions. The native app must opt in with
`useSession: true` for an explicitly connected account.

## Verification

For a failing LinkedIn refresh, run this once from the repository with Node 26+:

```bash
npm run diagnose:linkedin
```

It selects the active LinkedIn account from the existing app database, opened
read-only, and makes one fetch with the same options and saved-session setting
as the app. It does not save observations or change the saved session. The JSON
reports the result, duration and a bounded error chain containing only known
error names, phases, HTTP statuses and network codes; URLs, cookie values,
messages, bodies and stacks are omitted. `-- --account-id ID` selects one of
multiple LinkedIn accounts; `-- --data-dir /absolute/path` selects another app
data directory. `CLOUTDOCK_DATA_DIR` is also honored, as in the native app.
Diagnostic version 2 additionally reports exact known failure categories (such
as a redirect limit or response size limit), plus up to 24 LinkedIn HTTP
responses as route categories and status codes. Redirects appear as `profile`,
`login`, `checkpoint`, `authwall`, `feed`, `home`, `other` or `external`, with no
profile names, query strings or URLs. A boolean shows whether the login cookie
was sent, and only known cookie names are reported for response updates. Cookie
values are never included. The trace observes Node's documented
[`http.client.response.finish` channel](https://nodejs.org/api/diagnostics_channel.html#event-httpclientresponsefinish)
without changing the original transport or making extra requests.
The diagnostic uses the checkout's bridge and installed Fetchary dependency.
HTTP 999 is classified as blocked; the pinned library's known timeout errors
are classified as timeouts instead of generic network/parser failures.

`npm test` covers missing/zero values, subscriber selection, unknown precision,
URL validation, authentication confirmation/cancellation, deadlines and bounded
NDJSON. Core tests use injected Fetchary responses. The upstream integration
tests use the installed Fetchary 3.2.0 with simulated HTTP and DNS responses to
verify response-cookie handling through the real extraction API. They skip
explicitly when Fetchary is not installed. These tests do not contact any user's
social accounts or establish live platform availability. The actual worker
requires Node 26+ and its pinned dependency.

The native validator and bridge use the same URL fixtures in
`tests/fixtures/profile-urls.json`. Host aliases, case-insensitive handles,
tracking parameters and Telegram `/s/` preview links canonicalize to one profile.
YouTube `/channel/` IDs retain their case. Account validation rejects encoded
dot/slash/backslash paths, control characters, posts, videos, repository paths and
explicit ports. Child repositories have separate owner/repository URL validation.

A separate opt-in browser integration check is available:

```bash
node engine/test/worker-lifecycle-live.cjs
```

It opens the packaged Chrome without supplying credentials, checks cancellation,
browser closing, SIGTERM, a shortened three-second deadline, explicit confirmation,
private session permissions, preservation of a previous session on cancellation,
and account-specific removal. It runs workers from the system temporary directory
with deliberately invalid inherited Puppeteer paths. An anonymous saved session
is immediately removed. This check does not establish an authenticated login or
live extraction support for each social platform. The production deadline remains
five minutes; only the imported `main` test entry receives a shorter deadline.

Captured local results are in `docs/evidence/github-worker-live.json` and
`docs/evidence/worker-lifecycle.json`. The GitHub response reported unknown
precision, which is preserved as `approximate: null`.
These and the platform comparisons below were captured with Fetchary 3.0.0.
A later live LinkedIn diagnostic using Fetchary 3.0.1 with the existing saved
session on 2026-12-03 still reached the redirect limit. Both observations
precede the current 3.2.0 dependency pin. The [3.1.1 post retest](../docs/evidence/latest-post-fetchary-3.1.1.json)
with the existing LinkedIn session preserved HTTP 999 and returned
`latest_post_blocked`, without modifying the saved session. It did not establish
successful LinkedIn extraction.

## Native request profiles

Instagram and Threads fetches explicitly use the public `profileRotation: 'off'` option.
Fetchary 3.0 otherwise selects its new notebook request profile in every fresh
worker. That profile returned no count for the reported accounts, while the native
profile used by the installed Fetchary 2.2.2 CLI returned its public follower
count. The app keeps verified TLS; other platforms keep their existing profile
defaults. These request-profile settings also apply to opted-in sessions.

The exact Threads CLI URL without `@` redirects to the same canonical app URL.
With the native profile, Fetchary 3.0.0 and the actual worker returned 1,500
rounded public followers (`approximate: true`, source `followerCount`) over HTTP,
with no browser launch. See `docs/evidence/threads-cli-parity.json`.

## Meta analytics compatibility

`meta-browser.cjs` adapts the public Puppeteer browser surface supplied through
Fetchary's `launchBrowser` option. In headless captures only, it omits nonnavigation
HTTPS POSTs to exactly `/ajax/bz` (optional trailing slash) on `instagram.com`,
`www.instagram.com` or the observed `www.threads.com` host, using the default HTTPS
port and no URL credentials. That
optional multipart logging request can lack exact body bytes in CDP and abort the
pinned Fetchary capture. Main documents, profile/API/GraphQL requests, other hosts
and the visible login browser keep their original handlers. The adapter preserves
listener identity/removal and browser ownership. No dependency files are patched.

The earlier notebook-profile capture reported an unavailable page. With the
native profile, the same canonical URL and exact app options returned 1,056 public
followers without a login. See `docs/evidence/instagram-cli-parity.json` for the
comparison. Wrapped HTTP status errors and browser capture failures are classified
through a bounded cause chain without copying upstream messages, URLs, request
bodies or cookies into the native protocol.
