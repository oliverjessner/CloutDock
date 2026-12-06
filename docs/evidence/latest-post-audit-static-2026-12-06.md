# Latest post: native implementation audit

Date: 2026-12-06. Reviewed the working tree based on `0d4d3e5e6b5a31c39ffd041b5d9b970eac2b3038`.
This is an independent source review, with one isolated CoreText diagnostic. No production source, running app, account database, session or platform state was changed by this review.

## Findings attributed to CloutDock

### P1: Command-R in a post detail refreshes follower accounts instead of the post

Native reproduction was reported by the coordinating audit at approximately 14:00 local time on 2026-12-06: with the X post detail visible, Command-R left the post header in its normal state and the post cache's successful check time unchanged at 13:52. Returning to the overview showed “Accounts werden aktualisiert …”; Instagram, TikTok and GitHub received new follower-attempt timestamps, and the next global refresh advanced to approximately 20:00 after the batch.

Independent source inspection establishes the complete cause:

1. `Sources/CloutDock/LatestPostViews.swift:44–53` defines the detail refresh button as `refreshLatestPost(account)` and advertises Command-R for that post-only action.
2. `Sources/CloutDock/Application.swift:164–175` installs an AppKit local key-down monitor for the visible popover. It unconditionally routes Command-R to `self.refresh()` and returns `nil`, consuming the event before the detail's SwiftUI keyboard shortcut can handle it.
3. `Application.swift:185` implements `refresh()` as `store.requestRefresh()` without consulting the visible route.
4. `Sources/CloutDock/AppStore.swift:467–479` interprets that call as `.global`, selecting all enabled follower accounts and their active GitHub repositories. The global cycle does not fetch posts; completion updates `lastRefreshFinishedAt` and `nextRefreshAt` at `AppStore.swift:535–540`.

This is a CloutDock shortcut-dispatch defect, independently supported by native state changes. Fetchary is not responsible for choosing the wrong operation. The post refresh button's mouse action still uses the correct post-only path. No fix was applied during this audit.

### P2: Unavailable extracted text is described as proof that the original post has no text

`Sources/CloutDock/LatestPostViews.swift:157–159` displays “Dieser Post enthält keinen Text.” whenever the extracted `post.text` is `nil` or empty. The bundled Fetchary contract explicitly describes `ExtractedPost` as a discovered post whose “unavailable metadata stays null” (`node_modules/fetchary/src/index.d.ts:187–195`). Its link-only discovery path initializes `text: null`, `publishedAt: null` and `media: []` without proving the original post lacks those fields (`src/extract/posts/common.js:130–134`). CloutDock preserves the missing text through `engine/latest-post.cjs:94–100`.

The engine audit's captured X result selected `https://x.com/oliverjessner/status/2120123423468708221` with `source: "link"`, no extracted text and no extracted media; see `latest-post-audit-extraction-2026-12-06.json`. The coordinating native audit then used the app's original-post action and confirmed that this exact URL contains a caption beginning “I’m rebuilding Emperor as OpenEmperor…” and an image in a logged-in Chrome session.

The Chrome session is not equivalent to Fetchary's anonymous capture, so the missing extraction is not attributed to a CloutDock parser on that basis. The native wording defect is independently established: `null` means metadata is unavailable, whereas the UI makes a categorical claim about the original content. A neutral unavailable-text state should preserve that uncertainty. No wording or extraction fix was applied during this audit.

### P2: Some short multiline captions cannot be expanded

`Sources/CloutDock/LatestPostViews.swift:145–151` always limits a collapsed caption to five lines, but only offers the expansion button when the caption has more than 180 characters or contains LF (`\n`).

The caption `One\u{2028}Two\u{2028}Three\u{2028}Four\u{2028}Five\u{2028}Six` is 27 characters and contains no LF. U+2028 is a legitimate line separator, retained by `engine/latest-post.cjs:94–100`. Consequently, the view hides the sixth line without providing “Mehr anzeigen”. CR-only line breaks have the same mismatch with the LF-specific condition.

An isolated CoreText frame using the view's 12-point system font and a 552-point text width produced:

```text
characters=27 containsLF=false renderedLines=6 showsMore=false
```

The diagnostic created an `NSAttributedString` and `CTFramesetter` in a command-line process; it did not open an app or alter its data. A native SwiftUI caption fixture was not injected during this static review. The control-availability condition itself is deterministic and should account for all line separators or actual truncation.

### P2: Reopening the popover does not recheck an already selected detail's cache TTL

The 15-minute freshness check is only performed in `AppStore.openAccountDetail` (`Sources/CloutDock/AppStore.swift:152–158`). Closing the popover via an outside click or status-item toggle does not call `closeAccountDetail`; the selected route and hosting controller remain alive.

`Sources/CloutDock/Application.swift:104–119` shows that reopening the popover changes its dimensions, updates the status item and shows/activates it, but never rechecks the selected account's post cache. `LatestPostDetailView` also has no appearance/visibility refresh hook.

Reproduction: open a supported account detail successfully, hide the popover, leave it hidden for more than 15 minutes, then reopen it. The selected detail shows the old cache without the asynchronous refresh that occurs after navigating back and clicking the account row. Manual post refresh still works.

The coordinating audit subsequently confirmed this natively during the 14:07–14:08 local-time window. The X post's last successful cache check was 13:52:23.844. The account detail had been selected before expiry at approximately 14:04, then closed with Escape. Reopening the already selected detail after the actual clock reached 14:07:37 showed the normal idle refresh header and the old 13:52 timestamp, with no automatic post fetch. A subsequent mouse click on the post refresh button showed loading and succeeded at 14:08:18.913; the cache update was independently checked through read-only SQLite inspection. No database timestamps, system clock or cached content were edited to force expiry. This upgrades the source finding to a natively confirmed popover-lifecycle defect.

### P2: Social account rows have fragmented accessibility button semantics

`Sources/CloutDock/Views.swift:361–369` adds a button trait, action and keyboard handlers to an uncombined hierarchy of text/icon elements. It does not expose a single native `Button` like the GitHub row immediately above it, or combine/replace the accessibility children.

The coordinating native audit reported multiple button elements per Instagram row label, consistent with these modifiers. It separately verified that Tab focuses the Instagram row as a whole and Return opens its detail: this finding concerns fragmented accessibility semantics, not broken keyboard activation. This reviewer independently confirmed the source structure, but did not operate VoiceOver or native keyboard traversal. Preserve the separate conditional “Anmelden …” action when correcting the row's accessibility structure.

## Checks with no additional native defect established

- Unknown publication dates remain `nil`, display “Gefundener Post” and “Veröffentlichungsdatum unbekannt”, and are not invented (`LatestPostViews.swift:128–137`). The card states that extraction may be incomplete.
- Captions and author fields use plain text. Post links are validated by the model on worker receipt and persisted-cache load before `NSWorkspace` opens them.
- Fetch errors retain the previous post and its last successful timestamp. Explicit successful `post: null` clears a previous post and caches the successful empty result; this is intentional availability semantics, not error handling.
- The post worker/button path never records follower samples or changes the global follower refresh timestamp. It shares the existing serial worker, deduplicates requests, and checks cancellation plus account identity before persisting a response. The Command-R dispatch defect above bypasses this path and incorrectly starts a global cycle.
- Switching/closing a detail cancels obsolete post work; errors remain keyed by account. The image task now avoids cancelled-task writes to replacement loading/error state.
- Image requests use an ephemeral URLSession without cookies or a URL cache. Initial/final URLs and redirects are restricted to the platform's media domains. Responses are bounded to 8 MiB and 16 million pixels, reduced to a static PNG no larger than 1200 pixels per side, and never autoplay videos or GIFs.
- Derived invalid cached post rows are skipped during database reads, preserving authoritative follower/repository availability (`StatePersistence.swift:241–258`).

## Attribution boundary

The coordinating audit reported 35 targeted Swift checks and 22 targeted Node checks passing. Those isolated checks did not exercise AppKit's local keyboard monitor or reopening an already selected detail through the real popover lifecycle. Passing worker/cache tests therefore do not disprove the natively confirmed Command-R dispatch and popover-TTL findings above.

The engine review confirmed that Fetchary 3.1 `extractPosts` has no `result.errors` member; that member belongs to its separate multi-extraction aggregator. Capture/parser exceptions throw and are mapped to native error states. Ignored partial-error metadata is therefore not an established CloutDock defect for this API.

A successful empty extraction from a profile wall, an upstream parser that finds no eligible post, and an account with no accessible public posts can still look identical to native code. Attribution of those cases requires the actual Fetchary capture and response metadata. This review does not classify an empty live result as a native cache/UI bug merely because the platform visibly has posts in another browser/session.
