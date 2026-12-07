# Supported profile sources

CloutDock uses the adapters in the exact npm release [Fetchary 3.2.0](https://www.npmjs.com/package/fetchary/v/3.2.0), pinned in the repository root's [package.json](../package.json).

| Platform | Measurement | Generated profile path |
| --- | --- | --- |
| Instagram | Followers | `/username` |
| TikTok | Followers | `/@username` |
| LinkedIn | Followers | `/in/name`, `/company/name`, `/school/name`, `/showcase/name` |
| YouTube | Subscribers | `/@handle`, `/channel/id`, `/c/name`, `/user/name` |
| X | Followers | `/username` (twitter.com aliases accepted) |
| Threads | Followers | `/@username` (threads.net alias accepted) |
| Twitch | Followers | `/username` |
| GitHub | Followers | `/username` |
| Telegram | Subscribers | `t.me/channel`, including public `/s/channel` aliases |

Public GitHub repositories can be selected under an existing GitHub account.
Their `github.com/owner/repository` URLs use a separate star metric in the account
detail view. Stars never enter account follower counts or the menu-bar total.
See [GitHub repository tracking](GITHUB_REPOSITORIES.md) for discovery, selection
and verification details.

Instagram, TikTok, Threads, X and LinkedIn also support an on-demand
[latest available post preview](LATEST_POST.md) through Fetchary 3.2.0's
`extractPosts` API. YouTube now uses the same `extractPosts` API for verified channel uploads and supplied titles/previews, with optional selected-video metadata enrichment. Unknown metadata stays unavailable. Other platforms keep their existing account tracking.
Posts are locally cached for 15 minutes and are not part of follower refreshes.
Live anonymous verification found a dated Threads post and an undated X link;
the UI distinguishes an available dated post from a discovered undated post.
This verifies the tested public profiles, not unrestricted access to every account.

Choose a platform and enter its username or channel name, with or without a leading `@`. CloutDock builds and validates the profile link automatically. LinkedIn lets you choose person, company, school or showcase; YouTube supports a handle, channel ID, custom channel or legacy username.

The menu bar total uses enabled accounts and remains visible when the overview popover is closed. Accounts without a measurement stay unknown rather than becoming zero.

Existing accounts saved with profile URLs remain compatible. Editing keeps their profile type, including older YouTube links and LinkedIn company pages. Platform aliases and case-insensitive names are normalized; duplicate canonical profiles are rejected. Individual posts, videos, repositories, service routes and private Telegram links are not account names. Several accounts on one platform are allowed.

Support means the relevant Fetchary adapter exists. Access can still be blocked, require sign-in or omit a count. GitHub, Instagram and Threads returned real follower counts during earlier live acceptance with Fetchary 3.0.0; live follower availability with 3.2.0 remains to be verified. Instagram and Threads use Fetchary's native request profile to match the working CLI behavior; see [verification](../engine/README.md#verification). No missing follower count is replaced by likes, contacts, stars or zero.

Connected LinkedIn profiles use Fetchary 3.2.0's response-cookie handling,
including support for cookie deletion placeholders, during each refresh. If
the result requires sign-in, use the account's sign-in action; the last known
follower count remains available. A live check with the existing LinkedIn
session on 2026-12-03 used Fetchary 3.0.1 and still reached the redirect limit.
A [3.1.1 live post check](evidence/latest-post-fetchary-3.1.1.json) with that existing session preserved HTTP 999 and reported a blocked request, without modifying the session. This corrects the diagnosis; LinkedIn access remains restricted.

Verified on 2026-12-07 with Fetchary 3.2.0: the [YouTube channel and selected-watch extraction](evidence/fetchary-3.2.0-social-2026-12-07.json) supplied real title, preview, text and an absolute date. TikTok still delivered an empty post list; CloutDock reports unavailable extraction and retains its prior cache rather than asserting an empty history. Both states were checked in [the rebuilt native app](evidence/fetchary-3.2.0-native-2026-12-07.json).
