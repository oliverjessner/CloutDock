# Latest available social post

Click an Instagram, TikTok, Threads, X or LinkedIn account to open its detail view in the existing popover. Existing follower values appear immediately, followed by one available post. YouTube uses the same detail/cache route for a discovered channel video, including supplied titles and previews. GitHub continues to open repository tracking. Twitch, Telegram and static entries retain their existing account tracking without content extraction.

All six content platforms share one native SwiftUI view and card, with a fixed header and scrollable content at the existing popover size. No webview, additional window, complete feed or separate refresh scheduler is introduced.

## Fetchary contract and selection

The exact root dependency and install-script approval are Fetchary 3.2.0. Its public `extractPosts(profileUrl, options?)` returns an array through `data` and the `posts` alias. The published `ExtractedPost` type contains `id`, `url`, `rawUrl`, `platform`, nullable `author`, nullable `text`, nullable `publishedAt`, media entries with `type` and `url`, and `source`. Missing metadata remains unknown; CloutDock does not invent display names, previews or timestamps.

The adapter verifies platform, post ID, canonical post URL and account ownership. Unverifiable or foreign posts are excluded, and results are deduplicated by platform and post ID. For Instagram, TikTok, Threads, X and LinkedIn, valid dated candidates are ordered newest first, independently of extraction order or pinned placement. If no eligible candidate has a valid publication date, the first eligible result is labeled **Discovered post**. Extraction may cover only part of the account's history; the card does not claim an exhaustive feed.

For YouTube, Fetchary routes a bare channel to its Videos tab and reads verified channel-owned videos/Shorts from structured data. CloutDock preserves the upload-card text as a separate optional title, validates video IDs and normalizes watch URLs. One optional `extractPosts(selectedWatchUrl)` call may enrich only that selected video with supplied description text, preview media and an absolute publication timestamp. A failed optional detail fetch retains the verified channel card; cancellation and the overall deadline still stop the operation. Relative labels and date-only values never become invented timestamps. Canonical requested-channel identity and case-sensitive channel IDs remain bound across the native bridge.

YouTube remains labeled **Discovered video**, even when a publication date is available: enriching one selected candidate does not prove that it is the newest among all channel uploads.

The Node worker's `fetch_latest_post` operation reuses profile validation, extraction options, the explicit account-session setting, cancellation, timeout and browser ownership. Platform capabilities are centrally listed at each runtime's validation boundary; unsupported platforms are rejected before invoking Fetchary. Only validated HTTPS post URLs are opened. Titles and descriptions render as plain text, never external HTML or JavaScript. No engagement figures are inferred or added to follower totals.

## Cache and operation isolation

The first supported-detail opening loads content lazily. Subsequent openings show its cached entry immediately. Cache entries remain fresh for 900 seconds; expired entries refresh asynchronously on row navigation, return from settings and reopening the popover while the detail remains selected. The detail refresh button and Command-R share the same route-aware action and force a content-only refresh. GitHub details refresh only that account and its tracked repositories; the overview retains global refresh.

Successful empty extraction is cached where emptiness is supported. TikTok can return no readable posts even after a successful page capture; the SDK does not distinguish an empty account from failed post delivery. An empty/no-eligible TikTok result therefore becomes `latest_post_unavailable` and retains any previous post or empty cache and its timestamp. This does not claim that the account has no published posts. Without a cached post, its unavailable view offers the public profile action. Other successful empty results replace the previous cached post; failed requests retain the last successful post and timestamp.

Content is never requested by the global follower timer or a normal account/repository refresh. The existing serial worker remains the sole worker slot. Content requests wait behind active follower/login/discovery operations, deduplicate per account, and drain through completion callbacks. Leaving or switching detail pages cancels obsolete queued/running content work without cancelling an unrelated follower operation. Responses are keyed and revalidated against account identity before storage, so a late response cannot appear on another account's page.

SQLite schema 4 stores one `latest_post_cache` row per account with a checked-at timestamp and optional normalized JSON payload. Existing accounts, audience history, repository history and settings migrate transactionally from schemas 1–3. Parent removal cascades to its cache. Account identity changes invalidate the cache; a display-label change does not. Optional title metadata remains compatible with older cache JSON. Malformed derived payloads are ignored without deleting source rows or blocking authoritative follower/repository state. Structural database corruption retains the existing fail-closed behavior.

## Media and bounds

The first available image is shown, with a count of remaining media. A video uses a real image/preview only when supplied; its video URL is never loaded as an image. Videos have a play indicator and open the original, with no autoplay or persistent video download. A text-only post has no media region. Captions collapse to five lines and offer expansion when their actual rendered layout exceeds that limit, including Unicode line breaks and width changes. Missing text and unknown dates have explicit unavailable states.

Media URLs are limited to HTTPS on known platform CDN families, with no credentials, ports, IP literals or local hostnames. Unsupported media is dropped while preserving the valid post. The native image loader uses an ephemeral, cookie-free, uncached session, revalidates redirects, bounds response data to 8 MiB and source dimensions to 16 megapixels, and produces one downsampled static frame off the UI actor. Image failures do not affect follower values or post text.

One cached payload is bounded to 256 KiB, 20 media entries, 32,000 UTF-16 caption units and an optional 1,000-unit title. Larger captions carry an explicit truncation flag and direct readers to the original for the full text. No complete post history or video files are stored. Blocked requests, including authenticated LinkedIn HTTP 999, produce a distinct localized error and retain the prior cache rather than recording an empty success. Login walls, platform restrictions and partial extraction can still prevent readable content; capability support does not guarantee availability for every account.

## Validation and manual verification

Automated coverage includes ownership and URL validation, unsorted/pinned/undated/duplicate results, the installed Fetchary API on controlled fixtures, real metadata normalization, empty/unavailable results, error and timeout retention, cache persistence and expiry, queueing/cancellation, unsupported platforms, and separation from follower measurements. AppKit tests cover route-aware keyboard refresh and popover lifecycle; hosted SwiftUI checks cover caption layout and Unicode separators. Image-loader tests cover bounded decoding and rejected media/redirects. Tests use isolated data directories and local fixtures.

Run `npm test` and `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer npm run test:swift`. Compilation alone does not update the installed app. `npm run build:macos` packages and opens the new app; release publication is separate.

For native verification:

- Open supported details and confirm local metrics appear immediately, existing content remains visible during refresh, and Back returns to the overview.
- Check supplied YouTube titles, descriptions, images and dates independently; unavailable metadata must stay explicit, and the heading must remain **Discovered video**.
- Reopen a fresh cached detail without a new request, then reopen after 15 minutes and confirm asynchronous refresh. Use the header button and Command-R to verify the same content-only action; GitHub and overview refreshes retain their respective scopes.
- When TikTok is unavailable, confirm its prior cache and checked-at timestamp remain unchanged and the public profile action is available when no cached post can be displayed.
- Expand and collapse a long or multiline caption, open the validated original, and confirm image failures leave the text and follower metrics usable.
- Verify one account-row action in the accessibility tree, Tab focus and Return/Space activation, with any sign-in button remaining separately accessible. Check language, appearance and VoiceOver behavior in the native app; compilation and isolated layout tests do not establish those experiences.
