# Native screenshots

Generate the documentation images on macOS 14 or newer with Xcode and Node 26 or newer:

```sh
npm run screenshots
```

The script builds the release Swift executable and renders the actual SwiftUI views in an isolated temporary app bundle. It does not open the normal app, change the installed app, read saved accounts or sessions, or fetch platform data. No screen recording permission is needed.

The native capture CLI requires an absolute output directory without `..` path segments; invalid arguments are rejected before creating any files.

| Capture ID | Output | View |
| --- | --- | --- |
| `overview` | `docs/screenshots/native-german-thousands.png` | Account overview used in the README |
| `settings` | `docs/screenshots/settings.png` | Settings, including the version from `package.json` |

List available captures or select one:

```sh
npm run screenshots -- --list
npm run screenshots -- --only overview
npm run screenshots -- --only overview,settings
```

Both views use German, dark appearance, the Vienna time zone and a fixed rendering time of 7 December 2026 at 11:30. Fictional Instagram, TikTok and YouTube accounts named Demo Creator have exact counts of 1,250, 15,400 and 8,140. Two saved measurements produce a total of 24,790 and an increase of 175. These are demonstration values. The native fixture has its own temporary SQLite database, which is removed after capture; the engine and refresh timer are never started.

Images are 1280 × 1380 PNGs, rendered at twice the native 640 × 690 view size. Layout is allowed to settle before capture, and empty renders are rejected. The script validates every selected image before replacing any existing image. A failed replacement restores the previous files. Temporary capture and build output is excluded from Git; the finished images remain trackable. Inspect the generated PNGs when changing the interface, and commit them with the relevant source changes.

## Publishing

Use the app release command:

```sh
npm run publish
```

After the existing release preflight checks pass, the publisher runs `npm run screenshots` under the same release lock, before staging files or creating the release commit. Capture failure stops publication. The release commit therefore includes the updated images together with the source that rendered them. Tests, packaging and publication follow the existing release workflow.

`npm run publish -- --dry-run` prints the plan without capturing images. `--resume` and `--resume --resume-artifacts` preserve the original release source and skip screenshot generation. The literal `npm publish` command is rejected, including its dry run: CloutDock is a private macOS app with a GitHub/Homebrew release workflow.

To validate changes to this workflow:

```sh
node --test scripts/test/screenshots.test.cjs scripts/test/publish.test.cjs
npm run test:swift
npm run screenshots
```
