# Platform brand artwork

These third-party logos identify the corresponding social accounts. Their
trademark and artwork rights remain with Meta, TikTok, LinkedIn, Google/YouTube,
X, Twitch, GitHub and Telegram. They are not covered by CloutDock's MIT license
and do not imply affiliation or endorsement. Follow the linked brand guidelines
when redistributing or reusing the artwork.

The checked-in PDFs are the native app's local images. The SVGs supply the same
artwork to `preview.html`; neither interface downloads logos at runtime. The
source manifest records provenance, transformations and file hashes.

| Platform | Official source | Artwork/color |
| --- | --- | --- |
| Instagram | [Meta brand resources](https://www.meta.com/brand/resources/instagram/instagram-brand/) | Official gradient glyph; no invented flat primary color |
| TikTok | [Developer design guidelines](https://developers.tiktok.com/docs/en/getting-started-design-guidelines) | Official full-color icon on black, cyan `#25F4EE`, red `#FE2C55`, white |
| LinkedIn | [Brand resources](https://brand.linkedin.com/in-logo) | Current blue InBug, `#0A66C2` |
| YouTube | [Brand resources](https://brand.youtube/youtube-icon/) | Current digital red icon, `#FF0033` |
| X | [Brand resources](https://about.x.com/en/who-we-are/brand-toolkit) | Official X mark, black/white |
| Threads | [Meta brand resources](https://www.meta.com/brand/resources/instagram/threads/) | Official standalone glyph, black/white |
| Twitch | [Brand assets](https://brand.twitch.com/) | Official Glitch, purple `#9146FF` |
| GitHub | [Brand resources](https://brand.github.com/foundations/logo) | Current Invertocat, black/white |
| Telegram | [Press resources](https://telegram.org/tour/screenshots) | Official plane/circle, gradient `#2AABEE` to `#229ED9` and white |

SVG geometry and aspect ratios are preserved. Native PDFs are vector format
conversions. LinkedIn retains a white backing beneath its transparent letter
cutouts so its approved blue/white mark stays legible in both appearances. Instagram's official SVG itself embeds a raster gradient; its
embedded gradient image is downsampled to 512 pixels while the official vector
clipping paths remain unchanged. YouTube's excess export canvas is cropped;
the surrounding UI supplies clear space. TikTok's supplied square retains its
own black clear space. Monochrome logos use the official black/white variants
according to the interface appearance; colored artwork is never pastel-tinted.
