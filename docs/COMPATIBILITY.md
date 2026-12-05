# Supported profile sources

CloutDock uses the adapters in the exact npm release [Fetchary 3.0.3](https://www.npmjs.com/package/fetchary/v/3.0.3), pinned in the repository root's [package.json](../package.json).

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

Choose a platform and enter its username or channel name, with or without a leading `@`. CloutDock builds and validates the profile link automatically. LinkedIn lets you choose person, company, school or showcase; YouTube supports a handle, channel ID, custom channel or legacy username.

The menu bar total uses enabled accounts and remains visible when the overview popover is closed. Accounts without a measurement stay unknown rather than becoming zero.

Existing accounts saved with profile URLs remain compatible. Editing keeps their profile type, including older YouTube links and LinkedIn company pages. Platform aliases and case-insensitive names are normalized; duplicate canonical profiles are rejected. Individual posts, videos, repositories, service routes and private Telegram links are not account names. Several accounts on one platform are allowed.

Support means the relevant Fetchary adapter exists. Access can still be blocked, require sign-in or omit a count. GitHub, Instagram and Threads returned real follower counts during earlier live acceptance with Fetchary 3.0.0; live follower availability with 3.0.3 remains to be verified. Instagram and Threads use Fetchary's native request profile to match the working CLI behavior; see [verification](../engine/README.md#verification). No missing follower count is replaced by likes, contacts, stars or zero.

Connected LinkedIn profiles use Fetchary 3.0.3's response-cookie handling,
including support for cookie deletion placeholders, during each refresh. If
the result requires sign-in, use the account's sign-in action; the last known
follower count remains available. A live check with the existing LinkedIn
session on 2026-12-03 used Fetchary 3.0.1 and still reached the redirect limit.
Live authenticated extraction with 3.0.3 remains to be verified.
