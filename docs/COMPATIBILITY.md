# Supported profile sources

CloutDock follows the adapters in the pinned [Fetchary support matrix](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/docs/SOCIAL_SUPPORT.md).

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

Choose a platform and enter its username or channel name, with or without a leading `@`. CloutDock builds and validates the profile link automatically. LinkedIn lets you choose person, company, school or showcase; YouTube supports a handle, channel ID, custom channel or legacy username.

The menu bar total uses enabled accounts and remains visible when the overview popover is closed. Accounts without a measurement stay unknown rather than becoming zero.

Existing accounts saved with profile URLs remain compatible. Editing keeps their profile type, including older YouTube links and LinkedIn company pages. Platform aliases and case-insensitive names are normalized; duplicate canonical profiles are rejected. Individual posts, videos, repositories, service routes and private Telegram links are not account names. Several accounts on one platform are allowed.

Support means the relevant Fetchary adapter exists. Access can still be blocked, require sign-in or omit a count. GitHub, Instagram and Threads returned real follower counts during live acceptance. Instagram and Threads use Fetchary's native request profile to match the working CLI behavior; see [validation](VALIDATION.md). No missing count is replaced by likes, contacts, stars or zero.

For connected LinkedIn profiles, refreshes apply response cookie updates for the
duration of the request. If LinkedIn clears the active authentication cookie,
CloutDock reports that sign-in is required. Use the account's sign-in action;
the last known follower count remains available.
