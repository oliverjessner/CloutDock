# Languages

CloutDock supports **Deutsch**, **English** and **Español**. Open Settings →
Language to choose one, or choose System language. Changes apply immediately;
restarting the app is unnecessary.

System language uses the first supported entry in the Mac's preferred languages,
including regional variants such as `de-AT`, `en-GB` and `es-MX`. If none matches,
English is used. German follower counts use a dot for each thousands group
(`1.056`, `15.655`, `23.277`), while German dates keep the Austrian locale.
English/US and Spanish/Spain conventions apply to their respective languages.

The setting is stored in the existing private `state.json`. Earlier schema-1
files without a language remain readable and initially follow the system.
Selecting a language preserves account identities, labels, sessions, refresh
settings and measurements. A failed write rolls back the selection without
overwriting the original state.

## Included text

The three local catalogs contain 225 entries each: overview, settings, account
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

## Verification on 30 November 2026

43 Swift tests and 34 engine tests passed. Localization tests cover supported
language preference order, fallback, all 630 bundled translations and format
arguments, legacy storage, persistence and failed-write rollback, translated
statuses/times and error-code handling. Release catalogs were compared against
the source catalogs; the app passed deep/strict signature verification.

On 1 December, the translated login-block explanation brought the catalogs to
633 total entries. All 45 Swift tests passed, including the complete bundled
catalog check and allowlisted `login_blocked` error-code translation.

Static entries and the 30-minute option subsequently brought the catalogs to
675 entries. All 69 Swift tests passed, including all three complete catalogs,
static editor/error text and SQLite migration of the persisted language.

The German count formatter is also checked at the 1,000 boundary, with multiple
thousands groups and negative changes. Its dot grouping is independent of German
date formatting. The updated regular app showed `1.056`, `15.655`, `1.930` and a
total of `23.278`; all eight accounts present at that update and their existing
measurements were preserved. [Screenshot](evidence/native-german-thousands.png),
[verification metadata](evidence/native-german-thousands.json).

An isolated native app was switched between all three languages without a
restart. Settings and menus changed immediately. Spanish account-editor
validation was exercised without creating an account. Spanish selection survived
a full quit/relaunch; its overview showed the actual public TikTok count as
`15.655`. The test app was quit and removed afterward.

The regular app was then restarted, its system selection was observed in English
with the total `23,277`, and German was selected to retain the previous interface
language. All seven existing accounts and their previous measurements survived.
No authenticated login or macOS system-language change was performed.

Evidence: [German](evidence/localization-de.png), [English](evidence/localization-en.png),
[Spanish](evidence/localization-es.png), [Spanish validation](evidence/localization-es-validation.png),
[restored Spanish overview](evidence/localization-es-restored.png),
[regular app in German](evidence/localization-regular-de.png),
[verification metadata](evidence/localization-native-qa.json).
