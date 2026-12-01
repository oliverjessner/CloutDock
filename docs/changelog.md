# 0.1.0

- Replace the 15-minute refresh option with 30 minutes and migrate existing selections.
- Store accounts, settings, measurements and each completed fetch atomically in local SQLite; preserve the legacy JSON during migration and retain equal/error observations for later trend comparisons.
- Add editable static entries with a name and fixed count, included in totals without automatic fetching.

- Open LinkedIn's sign-in page directly so blocked anonymous profile navigation no longer closes the login browser; report login blocks clearly in all three languages.
- Deliver worker notifications on the main actor to prevent unsafe login UI callbacks.

- Fix Threads follower extraction with Fetchary's native request profile and omit its verified optional analytics upload during headless browser fallback.

- Use dot-separated thousands for all German follower totals, account counts and changes, including the menu bar.

- Show settings directly in the existing popover to remove the extra surrounding sheet frame.

- Add German, English and Spanish localization with an instant, persisted language selector, system fallback, localized numbers/dates and native menus.

- Replace social-platform initials with locally bundled, authentic logos and brand colors from official assets; preserve monochrome contrast in light and dark mode.

- Fix Instagram extraction by using Fetchary's native request profile, matching the working CLI behavior.
- Remove the approximation sign from the menu bar total and the measurement coverage sentence from the overview.

- Move CloutDock to the macOS menu bar with an always-visible total and an anchored overview popover.
- Remove Dock behavior and its setting; preserve existing account data and legacy preferences.

- Add accounts by platform and username; generate profile URLs internally and preserve existing profile types when editing.
- Simplify the overview by removing the requested explanatory text and per-account metric/date lines.

- Prevent optional Instagram analytics uploads from aborting follower extraction; distinguish unavailable public counts and browser capture failures.
- Explicitly load the bundled Dock icon at application startup.

- Migrated the supplied Follower Glass prototype into CloutDock and retained its approved glass design and exact Fetchary dependency lock.
- Added the native macOS app bundle, bundled Node 26 and matching Chrome, Dock controls and account settings.
- Hardened process cleanup, bounded protocol readers, URL normalization and atomic state persistence.
- Added Swift, shared URL and browser lifecycle regression checks, plus evidence of actual local validation.
