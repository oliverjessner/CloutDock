# Supported profile sources

CloutDock follows the adapters in the pinned [Fetchary support matrix](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/docs/SOCIAL_SUPPORT.md).

| Platform | Measurement | Accepted profile path |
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

Use full HTTPS URLs. Tracking parameters and fragments are removed; platform aliases and case-insensitive names are normalized. Individual posts, videos, repositories, service routes and private Telegram links are rejected. Several accounts on one platform are allowed, while duplicate canonical URLs are rejected.

Support means the relevant Fetchary adapter exists. Access can still be blocked, require sign-in or omit a count. Only GitHub has been queried live during the current native acceptance; see [validation](VALIDATION.md). No missing count is replaced by likes, contacts, stars or zero.
