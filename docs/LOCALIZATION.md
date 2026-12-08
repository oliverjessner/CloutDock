# Languages

CloutDock supports **Deutsch**, **English** and **Español**. Open Settings →
Language to choose one, or choose System language. Changes apply immediately;
restarting the app is unnecessary.

System language uses the first supported entry in the Mac's preferred languages,
including regional variants such as `de-AT`, `en-GB` and `es-MX`. If none matches,
English is used. German follower counts use a dot for each thousands group
(`1.056`, `15.655`, `23.277`), while German dates keep the Austrian locale.
English/US and Spanish/Spain conventions apply to their respective languages.

The setting is stored in the private `cloutdock.sqlite` database. Selecting a
language preserves account identities, labels, sessions, refresh settings and
measurements. A failed transaction rolls back the selection without replacing
the previously committed state.

## Included text

The three matching local catalogs cover the overview, settings, account
editor, login flow, confirmations, accessibility labels, tooltips, validation,
native menus, status descriptions and native engine errors. Brand and profile
names stay unchanged. Numbers, absolute dates and relative times follow the
selection. The menu bar keeps its existing plain-number/partial-state behavior.

Worker messages are diagnostic data, not display text. Stable allowlisted error
codes select translated native explanations; unknown codes use a translated
generic error. Existing free-form historical errors remain on disk and are
presented through localized descriptions.

## Resources and maintenance

- `Sources/CloutDock/Localization.swift` resolves languages and localized formats.
- `Sources/CloutDock/Localization/{de,en,es}.lproj/Localizable.strings` contains the
  matching catalogs. German source phrases are lookup keys.
- Use `L10n.text` for native strings, with positional `%1$@`/`%1$lld` placeholders
  for variable values. Pass counts as `Int64`; keep whole phrases translatable.
- SwiftPM processes the catalogs into `CloutDock_CloutDock.bundle`; the macOS
  build verifies and copies all three locales. No runtime translation service is
  involved.
- `preview.html` has matching language choices and translates its own demo text.
  Its existing localStorage format remains compatible.

## Verification

Localization tests cover supported language preference order, fallback, matching
catalog keys, nonempty translations, positional format arguments, persistence
and failed-write rollback, translated statuses/times and allowlisted error-code
handling. The German count formatter is checked at the 1,000 boundary, with
multiple thousands groups and negative changes independently of date formatting.

For native acceptance, switch between all three languages without restarting.
Check the overview, Settings, menus and account-editor validation. Confirm the
selection survives a quit/relaunch and that existing accounts, measurements and
sessions remain intact. Check System language against the Mac's preferences.

The [German overview screenshot](screenshots/native-german-thousands.png) shows
the count-formatting convention used in the README.
