# Tatsächlich ausgeführte Prüfung

Stand: **1. Dezember 2026**, Apple Silicon, macOS **27.2.1 (26B131)**, Swift **6.4.2**, mitgelieferter Node **26.13.1**.

## Aktueller Stand: Menüleisten-App

CloutDock wurde auf ausdrücklichen Nutzerwunsch vom Dock-Fenster auf eine **Menüleisten-App** umgestellt. Der App-Name bleibt unverändert. Frühere Dock-Badge-/Fenster-Abnahmen beschreiben den vorherigen Prototyp und sind kein Zielverhalten mehr.

- `LSUIElement = true` und Aktivierungsrichtlinie `.accessory`; die tatsächlich gestartete reguläre App ist bei LaunchServices als **`UIElement`** registriert.
- Ein dauerhaft gehaltener `NSStatusItem` zeigt die vollständige, gruppierte Gesamtzahl mit tabellarischen Ziffern. Keine aktiven Accounts ergeben `0`; unbekannte aktive Werte bleiben `—`; echte Null bleibt `0`. Das Ungefähr-Zeichen ist auf Nutzerwunsch aus der Menüleistenzahl entfernt; Genauigkeitsdetails bleiben im Tooltip und Accessibility-Text erhalten. Unvollständige oder veraltete Summen behalten den Punkt als Kennzeichnung.
- Die Übersicht enthält keine Zeile „… von … Accounts mit Messwert“ mehr. Auch der Menüleisten-Tooltip enthält diesen Satz nicht.
- Die alte gespeicherte `showDockBadge`-Präferenz wird ausschließlich zur Schema-Kompatibilität erhalten. Sie blendet die neue Menüleistenzahl niemals aus.
- Ein Klick auf das Status-Item ist mit einem darunter verankerten `NSPopover` verbunden. Die bestehende Glasoberfläche, Namenseingabe und Einstellungen sind darin eingebunden. Es wird kein reguläres Übersichtsfenster mehr erstellt.
- Einstellungen, Aktualisieren und Beenden stehen im Popover bereit. `⌘,`, `⌘R`, `⌘W` und `⌘Q` werden bei geöffnetem Popover verarbeitet; ein Kontextmenü ist am Status-Item implementiert.
- Das Schließen der Übersicht beendet die App nicht. Timer, Worker und Menüleistenanzeige sind unabhängig von der Sichtbarkeit des Popovers.

## Build und Paket — bestanden

`bash scripts/build-macos.sh` wurde nach der Umstellung vollständig ausgeführt. Ergebnis: **`dist/CloutDock.app`**, lokal ad hoc signiert.

- SHA-256 der offiziellen portablen Node-Runtime überprüft.
- Originaler Fetchary-Commit `98b7fbe04730d9f6c61d671cdcca8533d79d3ed8` und dessen Dependency-Lock erhalten.
- Tatsächliche Fetchary-API und paketlokaler Chrome beim Build überprüft.
- `codesign --verify --deep --strict dist/CloutDock.app` erfolgreich.
- Vorherige Bundle-Verifikation: App/Node/Chrome ohne Homebrew-/`/usr/local`-Bibliotheksabhängigkeiten; alle sieben Bundle-Symlinks bleiben in der App.
- Gebündelter Node/Worker aus `/tmp` mit reduziertem PATH erfolgreich für eine echte GitHub-Abfrage verwendet. Diese HTTP-Abfrage allein belegt keinen Browserstart.
- Shell-/JavaScript-Syntax und `git diff --check` erfolgreich.

Die Command Line Tools bauen die App, enthalten hier aber kein XCTest. Die Tests wurden mit dem installierten vollständigen Xcode über einen befehlsspezifischen `DEVELOPER_DIR` ausgeführt; `xcode-select` blieb unverändert. Zwei CLT-Linkerwarnungen über fehlende Developer-Suchpfade verhindern den Build nicht.

## Automatisierte Prüfungen — bestanden

| Prüfung | Ergebnis | Aussage |
| --- | --- | --- |
| `node --test engine/test/*.test.cjs` | **40 erfolgreich, 0 fehlgeschlagen** | Fetchary-Vertrag, Null/fehlend, Kennzahlen, Fehler, Grenzen, Loginziel/-Sitzungsidentität, Browser-Lebensdauer, Meta-Adapter und gezielte Profilwahl |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --scratch-path /tmp/cloutdock-xcode-tests` | **69 erfolgreich, 0 fehlgeschlagen** | 58 Modell-/SQLite-/Namens-/Menüleisten-/Lokalisierungsprüfungen und 11 echte Subprozess-/Engine-/Store-Integrationsprüfungen |
| Gemeinsame URL-Fixtures | **45 Fälle in Swift und Node** | Gleiche Validierung, Domains, Kodierung, Aliase und Ablehnung von Beiträgen/Repositorys |

Die acht neuen Menüleistenprüfungen decken vollständige Zahlen, aktivierte/pausierte Accounts, echte Null versus unbekannt, Genauigkeit, unvollständige Summen, zeitabhängige Veraltung, fehlgeschlagene Abrufe, die alte deaktivierte Badge-Präferenz und beschädigte Daten ab.

Die Instagram-Regression prüft öffentliche und gespeicherte Sitzungen mit `profileRotation: 'off'`, unverändertem TLS, Zeitlimit und kanonischer URL. Andere Plattformen erhalten keine neue Profilvorgabe. Die Menüleistenprüfung bestätigt zusätzlich das entfernte Ungefähr-Zeichen bei weiterhin erhaltenen Genauigkeitsinformationen.

Die Namensprüfungen decken alle neun Plattformen ab, einschließlich optionalem `@`, Duplikaten, ungültigen Namen/Pfaden, LinkedIn-Untertypen, älteren YouTube-Adressen, Unicode-Handles und unveränderten Messreihen bei reiner Umbenennung.

Die Speichertests prüfen private Dateirechte, atomare Schreibvorgänge, Rollback und Erhalt beschädigter/inkompatibler Dateien. Sechs tatsächliche Subprozess-Prüfungen sichern sofortige kurze NDJSON-Meldungen, beide Ausgabekanäle, Abbruchbereinigung, Ausgabegrenzen, Deadlines und Browser-/Renderergruppen nach einem Worker-Absturz.

## Native Menüleisten-Prüfung

Eine getrennte QA-App wurde mit eigenem Datenverzeichnis und ausdrücklich deaktivierter alter Badge-Präferenz gestartet. Die regulären Nutzerdaten wurden dafür nicht verändert.

- Echtes, nach oben verankertes **Popover** beobachtet; keine normale Fenster-Titelleiste.
- Einstellungen und verschachtelter Account-Editor im Popover bedient; kein Dock-Toggle vorhanden.
- GitHub per Benutzername hinzugefügt, kanonische Profil-URL automatisch gebildet und **76 tatsächliche Follower** abgerufen.
- Popover über seinen Schließen-Knopf geschlossen; Prozess blieb aktiv. Dieselbe Übersicht anschließend ohne App-Neustart wieder geöffnet.
- Test-App über den Beenden-Knopf im Popover beendet; kein QA-Prozess blieb zurück.
- Danach die bisher laufende reguläre Fenster-Version beendet und die neue Version gestartet. LaunchServices meldet `UIElement`; die echte reguläre Oberfläche ist jetzt ein Popover.
- **Alle drei Nutzer-Account-IDs, Profiladressen und bisherigen Messwerte nach dem Neustart erhalten.** Die normalen Live-Abrufe haben weitere echte Messungen ergänzt.

Der verfügbare Computer-Use-Zugriff kann eine App mit ausschließlich einem Menüleisten-Element ohne geöffnetes Popover nicht direkt erfassen (Timeout). Während der nativen Prüfung wurde das Popover daher über den implementierten LaunchServices-Reopen-Pfad geöffnet. Dieser verwendet dieselbe Präsentationsmethode wie der Status-Item-Klick. Die physische Betätigung des Menüleistenelements, dessen Kontextmenü und die Zahl selbst wurden damit **nicht unabhängig visuell abgenommen**; Anzeigeformat und Aktualisierungsverdrahtung sind zusätzlich durch Tests und Quellcode geprüft.

Belege: [Popover-Screenshot](evidence/native-menubar-popover.png), [native Prüfmetadaten und Datenerhalt](evidence/native-menubar-qa.json). Der [aktuelle README-Screenshot](evidence/native-dark.png) zeigt das tatsächlich geprüfte Popover.

## Weiterhin gültige vorherige Integrationsprüfungen

- Erststart leer; Account hinzufügen, bearbeiten, pausieren, aktivieren, entfernen sowie Einstellungen/Messwerte nach Neustart wiederherstellen nativ bedient.
- Namenseingabe `@OliverJessner` erzeugte `https://github.com/oliverjessner`; vorhandener Name beim Bearbeiten und YouTube-Kanal-ID-Auswahl geprüft. [Namenseingabe](evidence/native-name-entry.png), [Metadaten](evidence/native-profile-name-qa.json).
- Kontrollierte Abrufstörung erhält alten Messwert und ursprünglichen Zeitpunkt; anschließende tatsächliche Erholung erfolgreich. [Beleg](evidence/native-failed-refresh.json). Dies war kein echter Offline-/Online-Wechsel.
- Native Hell-/Dunkelansicht, reduzierte Transparenz und erhöhter Kontrast am vorherigen Fenster-Aufbau geprüft, ursprüngliche Systemeinstellungen wiederhergestellt. Die adaptive Gestaltung bleibt im Popover erhalten; eine vollständige Wiederholung aller Darstellungsmodi im Popover wird nicht behauptet.
- Chrome-Lebensdauer ohne Zugangsdaten geprüft: Abbruch, Browser-Schließen, SIGTERM, verkürzte Test-Deadline, explizite anonyme Bestätigung, private Sitzungsrechte `600`, Erhalt vorhandener Sitzung bei Abbruch und Logout. Keine Browser-PIDs/-Gruppen blieben zurück. [Beleg](evidence/worker-lifecycle.json).

## Instagram

Der gemeldete Instagram-Fehler wurde tatsächlich reproduziert: Fetchary scheiterte an einem optionalen Multipart-Analytics-POST an `/ajax/bz`. Ein eng begrenzter Adapter lässt nur diese nicht navigierende Instagram-HTTPS-POST-Unteranfrage aus. Dokumente, Profil-/GraphQL-Daten, andere Hosts, sichtbare Anmeldung sowie Fetcharys TLS-/DNS-/Netzwerkgrenzen bleiben erhalten.

Die erste Prüfung vom 29. November lieferte mit dem Standard-Geräteprofil keine Zahl. Diese frühere [Diagnose](evidence/instagram-public-diagnostic.json) und [native Anzeige](evidence/instagram-native-unavailable.png) bleiben historische Belege, beschreiben jedoch nicht den aktuellen Stand.

Am 30. November wurde der vom Nutzer genannte funktionierende CLI-Aufruf tatsächlich verglichen: Die installierte Fetchary-CLI **2.2.2** lieferte **1.056 Follower**. Die gepinnte Library **3.0.0** wählte dagegen standardmäßig das neue Profil `notebook-1` und erhielt keine Zahl. Bei unverändertem Host, Parser und strikter TLS-Prüfung lieferte `profileRotation: 'off'` dieselben **1.056 öffentlichen Follower**. CloutDock setzt diese öffentliche Option gezielt für Instagram; Versions-Pin und Verhalten der anderen Plattformen bleiben erhalten. Der vollständige App-Abruf mit Browser lieferte `source: user.follower_count`, `approximate: false`; Browser und Prozessgruppe wurden danach beendet. [CLI-/Library-Vergleich](evidence/instagram-cli-parity.json).

Die neu gebaute reguläre App wurde anschließend geöffnet: Im nativen Popover stehen **Instagram 1.056** und insgesamt **18.717** über vier aktive Accounts. Die entfernte Abdeckungszeile ist nicht mehr vorhanden. Alle vier vorgefundenen Account-IDs, Profiladressen und bisherigen Messreihen sind nach dem Neustart erhalten; weitere Werte stammen aus den regulären Live-Abrufen. Keine Anmeldung wurde durchgeführt. [Aktuelle native Prüfmetadaten](evidence/instagram-native-fixed.json). Das Menüleistenformat ohne Ungefähr-Zeichen ist automatisiert geprüft; die Einschränkung der direkten visuellen Status-Item-Prüfung besteht weiter.

## Plattformlogos und Farben — 30. November

- Abkürzungen/Unicode-Ersatzzeichen durch echte Logos für alle neun Plattformen ersetzt; offizielle Brand-Ressourcen und Prüfsummen dokumentiert.
- Lokale PDF-Ressourcen in einem SwiftPM-Bundle, identische SVG-Artworks in der Vorschau. Das Buildskript prüft alle neun Dateien und nimmt das Ressourcen-Bundle in die App auf. Generierter `Bundle.module`-Resolver wurde geprüft; keine Abhängigkeit vom Projektverzeichnis.
- Alle neun tatsächlich gebündelten PDFs mit AppKit dekodiert, in heller und dunkler Darstellung gerendert und visuell betrachtet. Originalfarben/Verläufe bleiben erhalten; monochrome Marken werden rein schwarz/weiß dargestellt. Die [Assetübersicht](evidence/platform-brand-assets.png) enthält keine Messdaten.
- Neu gebaut, tief/streng signaturgeprüft und reguläre App neu gestartet. Logos in der tatsächlichen Übersicht und in den kleineren Einstellungen beobachtet; [nativer Screenshot](evidence/native-brand-settings.png).
- Alle sieben zu diesem Zeitpunkt vorgefundenen Accounts, Profiladressen und bisherigen Messreihen unverändert erhalten. 35 Swift- und 34 Engine-Tests erfolgreich; JavaScript der Vorschau und `git diff --check` erfolgreich.
- Gebündelte Dateien bytegenau gegen das Quellmanifest geprüft; SVGs enthalten keine Skripte oder externen Bildreferenzen. [Prüfmetadaten](evidence/platform-brand-qa.json).

## Lokalisierung — 30. November

- Deutsch, Englisch und Spanisch mit je **210 lokal gebündelten Einträgen**; Sprachauswahl sofort wirksam und persistent, zusätzlich erste unterstützte Systemsprache mit Englisch-Fallback.
- Native Übersicht, Einstellungen, Editor, Dialoge, Tooltips, Accessibility, Fehler und Menüs übersetzt. Zahlen sowie absolute/relative Zeiten folgen der Sprache; Marken- und Profilnamen bleiben erhalten.
- Isolierte native App ohne Neustart von Deutsch über Englisch auf Spanisch gewechselt. Einstellungen und native Menüs änderten sich tatsächlich. Spanische Eingabevalidierung und anschließender vollständiger Neustart mit erhaltener Auswahl geprüft; reale TikTok-Zahl `15.655` sichtbar.
- Reguläre App neu gestartet, automatische englische Systemsprache mit Summe `23,277` beobachtet und anschließend Deutsch gewählt. Alle sieben vorgefundenen Accounts, Profiladressen und bisherigen Messreihen erhalten. QA-App beendet und entfernt.
- **42 Swift- und 34 Engine-Tests bestanden**. Alle 630 Bundle-Übersetzungen, Formatargumente, Sprachauflösung, alte Daten ohne Sprache, Persistenz und Rollback geprüft; Release-Kataloge stimmen mit Quellen überein. Tief/streng geprüfte Signatur.
- Keine echten Zugangsdaten eingegeben und keine macOS-Systemsprache geändert. Details und Screenshots in [LOCALIZATION.md](LOCALIZATION.md), [native Prüfmetadaten](evidence/localization-native-qa.json).

## Einstellungen ohne Zusatzrahmen — 30. November

Die Einstellungen werden direkt im vorhandenen Popover angezeigt, statt als zusätzliches festes 610×650-Sheet darin. Die Section-Karten bleiben erhalten; die doppelte äußere Umrandung entfällt. Die Ansicht nutzt jetzt die verfügbare Popovergröße.

Release-Build und tiefe/strenge Signaturprüfung erfolgreich. In der neu gestarteten regulären App wurde die Einstellungen-Ansicht als `popover` statt `sheet` beobachtet und visuell geprüft. „Fertig“ führt im selben Popover zurück zur Übersicht; `⌘,` öffnet die Einstellungen erneut. Der Account-Editor bleibt ein echtes Sheet und ließ sich ohne Änderungen abbrechen. Alle sieben Accounts, bisherigen Messwerte, Sprache und übrigen Einstellungen sind erhalten. Die 34 Engine-Tests liefen beim Build erfolgreich; die Modelltests wurden für diese reine Präsentationsänderung nicht erneut ausgeführt.

Belege: [aktuelle Ansicht](evidence/native-settings-single-popover.png), [native Prüfmetadaten](evidence/native-settings-single-popover.json).

## Deutsche Tausenderpunkte — 30. November

Alle deutschen Follower-/Abonnentenzahlen verwenden jetzt Punktgruppierung über den zentralen `DisplayFormat.count`, einschließlich Gesamtsumme, Accountzeilen, Menüleiste und Messdifferenzen. Das deutsche Datumsformat bleibt unverändert; Englisch und Spanisch behalten ihre Zahlenkonventionen. JSON speichert weiterhin unveränderte Integer.

43 Swift- und 34 Engine-Tests erfolgreich; die neue Regression umfasst 0/999/1.000, größere Gruppen und negative Veränderungen. Release neu gebaut, tief/streng signaturgeprüft und reguläre App neu gestartet. Native Anzeige: `1.056`, `15.655`, `1.930` sowie Summe `23.278`. Alle acht vorgefundenen Accounts und bisherigen Messwerte erhalten. Die Menüleiste nutzt denselben geprüften Formatter; sie wurde nicht zusätzlich direkt visuell erfasst.

Belege: [aktuelle Übersicht](evidence/native-german-thousands.png), [Prüfmetadaten](evidence/native-german-thousands.json).

## Threads-CLI-Parität — 30. November

Der tatsächliche CLI-Aufruf `fetchary extract social-insights https://threads.net/oliverjessner` lieferte in der installierten Version 2.2.2 **1.500 gerundete Follower**. Sein Redirectziel ist bereits die kanonische App-Adresse `https://www.threads.com/@oliverjessner`; URL und `@` waren nicht die Ursache.

Die gepinnte Library 3.0.0 lieferte mit ihrem Standardprofil `notebook-1` keine HTTP-Zahl und scheiterte beim Browser-Fallback an einem optionalen Multipart-POST an `www.threads.com/ajax/bz`. Mit `profileRotation: 'off'` lieferte sie über dieselbe öffentliche HTTPS-Adresse sofort `count: 1500`, `approximate: true`, `status: available`, Quelle `followerCount`, ohne Browserstart. Threads nutzt nun gezielt dasselbe native Profil wie Instagram. Der bestehende eng begrenzte Analytics-Adapter heißt `meta-browser.cjs` und umfasst zusätzlich nur den tatsächlich beobachteten Threads-Host; Navigation, Profil-/GraphQL-Anfragen und sichtbare Anmeldung behalten ihre Behandlung.

36 Engine-Tests erfolgreich, darunter öffentliche/gespeicherte Sitzungsoptionen, unveränderte TLS-/URL-Parameter und Threads-Analytics versus Profil-/GraphQL-Requests. Der vollständige Build, Source-Worker und tatsächliche gebündelte Worker aus `/tmp` waren erfolgreich. Der gebündelte Worker lieferte die 1.500 mit null Browserstarts und ohne stderr. Fehlerprobe-Browser und Prozessgruppe wurden beendet. [CLI-/Library-/Worker-Beleg](evidence/threads-cli-parity.json).

Die neu gestartete reguläre App hat anschließend über ihren normalen Abruf die erste erfolgreiche Threads-Messung gespeichert: **1.500**, gerundet, `available`, ohne Fehlergrund. Alle acht vorgefundenen Accounts, bisherigen Messwerte, Sprache und übrigen Einstellungen blieben erhalten. Tief/streng geprüfte Signatur; Dependency-Pin unverändert. Für diesen letzten Abgleich wurde die tatsächliche gespeicherte App-Messung geprüft; eine erneute direkte Popover-Aufnahme wurde nicht erstellt. [App-Beleg](evidence/threads-app-fixed.json).

## Anmeldefenster — 1. Dezember

Die bisherige Release-App wurde mit einem isolierten Datenverzeichnis über ihre tatsächliche Schaltfläche „Anmelden …“ geprüft. Ein nativer Prozessabsturz wurde dabei nicht reproduziert und es fand sich kein CloutDock-Absturzbericht. Reproduzierbar war stattdessen: Fetchary öffnete zuerst das LinkedIn-Profil, erhielt `FetcharyBrowserError`, Phase `login`, HTTP **999**, schloss den Browser und gab einen generischen nativen Fehler zurück. Der App-Prozess blieb aktiv. Eine nur für diese Diagnose verwendete QA-Worker-Hülle protokollierte Fehler-Metadaten ohne Cookies oder Zugangsdaten.

Die Anmeldung öffnet jetzt auf demselben kanonischen LinkedIn-Host direkt `/login`. Die gespeicherte Profiladresse, spätere Profilabfrage und nach Account-ID benannte Sitzung bleiben erhalten. Tatsächliche Login-Navigationsblockaden mit 403/429/999 erhalten den bereinigten Code `login_blocked` und eine Erklärung in Deutsch, Englisch und Spanisch; rohe Workertexte werden weiterhin nicht angezeigt. Abbruch, Deadline und andere Plattformziele behalten ihre Behandlung.

Zusätzlich ist die native Worker-Callback-Grenze jetzt ausdrücklich `@MainActor @Sendable`: Der Wechsel erfolgt vor Eintritt in den Callback. Die neue reale Subprozess-Regression löste mit dem alten Callback-Vertrag bei `MainActor.preconditionIsolated()` einen SIGTRAP aus und besteht nach der Korrektur. Ein zweiter Engine-Integrationstest prüft Bereitschaft bei noch laufendem Worker, explizite Bestätigung, Abschluss, Prozessende und die nächste erfolgreiche Operation. Dies belegt die behobene Executor-Grenze, aber nicht einen zuvor beobachteten Absturz der regulären App.

**45 Swift- und 40 Engine-Tests bestanden.** Release neu gebaut und tief/streng signaturgeprüft. Danach wurde eine unveränderte Release-Kopie mit eigenem Datenverzeichnis und ohne Engine-Override nativ bedient:

- LinkedIn-Loginformular tatsächlich sichtbar; CloutDock erreichte die freigegebene Bestätigungsschaltfläche und blieb bedienbar.
- „Abbrechen“ führte zurück in die Einstellungen und beendete Browser/Worker.
- Ein erneuter Versuch öffnete wieder das Loginformular. Das Schließen des Browserfensters führte zu einem Fehlerdialog; CloutDock blieb anschließend bedienbar.
- Keine Zugangsdaten eingegeben, keine echte Anmeldung bestätigt und keine Sitzungsdatei erzeugt. QA-App beendet; keine zugehörigen Prozesse blieben zurück.
- Reguläre App mit dem neuen Build gestartet; alle **acht** Account-IDs, Profiladressen, Einstellungen, bisherigen Messungen und die deutsche Sprache erhalten. Reguläre automatische Abrufe dürfen neue Messungen ergänzen.
- Gebündelter Enginecode, Release-Executable-UUID und alle drei Sprachkataloge mit dem Build/Quellenstand abgeglichen; jetzt 211 Einträge je Sprache.

Belege: [echtes Loginformular](evidence/linkedin-login-page-2026-12-01.png), [bedienbare App nach Browserabbruch](evidence/linkedin-login-cancelled-2026-12-01.png), [Prüfmetadaten und Datenerhalt](evidence/login-native-fixed.json). Eine authentifizierte Sitzung oder ein erfolgreicher LinkedIn-Abruf nach Anmeldung wird dadurch nicht behauptet.

## SQLite, 30 Minuten und statische Einträge — 1. Dezember

Der bisherige JSON-Speicher wurde durch die native macOS-SQLite-Bibliothek ersetzt. `cloutdock.sqlite` enthält normalisierte `settings`, `accounts`, `samples` und `fetch_attempts`. Jede abgeschlossene Abfrage schreibt den Accountzustand und ihren eigenen Abrufdatensatz in einer Transaktion, bevor die nächste Abfrage startet. Gleich gebliebene Werte bleiben einzelne Beobachtungen; Fehler/fehlende Zahlen haben `NULL` statt einer kopierten letzten Zahl. Zeitpunkt, konfiguriertes Intervall zu Abrufbeginn, Status, Genauigkeit und Quelle sind gespeichert. Die späteren Trendpfeile werden in dieser Änderung noch nicht hinzugefügt.

Ohne vorhandene Datenbank wird eine gültige `state.json` einmalig in einer privaten Staging-Datenbank importiert und erst nach vollständiger Transaktion veröffentlicht. Die JSON-Datei bleibt bytegenau erhalten; bei bestehender Datenbank wird sie nicht erneut importiert. Frühere erfolgreiche Messungen werden übernommen, ihr damaliges Intervall bleibt unbekannt. Historische fehlgeschlagene Abrufe lassen sich aus den alten Daten nicht vollständig rekonstruieren und werden nicht erfunden. Beschädigte/inkompatible Datenbanken bleiben erhalten und lösen eine Speichermeldung aus. Ein alter 15-Minuten-Wert wird auf 30 Minuten migriert, andere Intervalle bleiben erhalten. Die Standardauswahl bleibt sechs Stunden.

Statische Einträge haben einen Pflichtnamen und eine feste ganze Zahl einschließlich echter Null. Sie zählen bei Aktivierung zur Summe, altern nicht und starten weder Netzwerkabruf noch Anmeldung/Sitzungsbereinigung. Manuelle Wertänderungen bleiben als manuelle Messungen erhalten; sie werden nicht als Fetchary-Abfragen ausgegeben. Deutsch, Englisch und Spanisch sind vollständig ergänzt.

**69 Swift- und 40 Engine-Tests bestanden.** Die 19 SQLite-Prüfungen decken Migration/Idempotenz, Korruptionsschutz, Transaktionsrollback, Fremdschlüssel, Löschkaskaden, Dateirechte, exakte Zeitstempel und den Erhalt unveränderter Messzeilen ab. Drei Store-Integrationstests verwenden echte lokale Worker: Der erste Fetch ist bereits dauerhaft gespeichert, während der zweite wartet; ein Intervallwechsel verfälscht laufende Abrufe nicht; eine echte SQLite-Abbruchbedingung erhält Account/Messwerte/Zeitplanung und zeigt den Schreibfehler an. Statische CRUD-Operationen funktionieren auch bei absichtlich ungültigem Enginepfad. Die Vorschau wurde mit einem isolierten Logik-Harness auf neue/ältere Zustände, alle Sprachen, feste Werte, Null und Eingabegrenzen geprüft.

Der vollständige Build lief erfolgreich; nach einer zusätzlichen Korrektur des Fehlerpfads für die Zeitplanung wurde Release erneut kompiliert und in beiden Bundles ersetzt/signiert. Die finale Executable-UUID stimmt mit dem Release-Build überein. Tiefe/strenge Signaturprüfung erfolgreich; SQLite wird aus `/usr/lib/libsqlite3.dylib` geladen. Alle drei gebündelten Sprachkataloge entsprechen den Quellen mit je 225 Einträgen.

Native Prüfung in einer getrennten Release-Kopie mit eigenem Datenverzeichnis:

- Alle acht kopierten Accounts und 219 Messwerte importiert; die JSON-Datei blieb unverändert und die frühere 15-Minuten-Auswahl erschien als „Alle 30 Minuten“.
- „Statisch“ im Account-Editor gewählt: nur Name und fester Wert; negative Eingabe mit deutschem Hinweis abgefangen.
- „Newsletter“ mit 1.234 gespeichert, anschließend zu 0 geändert. Kein Profil-/Anmeldeknopf für diesen Eintrag, keine zusätzlichen Abrufversuche, Gesamtsumme 0 bei allein aktiver statischer Null.
- Vollständig beendet und neu gestartet: Eintrag/Null/Sprachauswahl erhalten. Test-App anschließend beendet und entfernt.

Danach wurde die reguläre App geordnet beendet und mit dem neuen Build gestartet. **Alle acht Nutzer-Accounts, IDs, Profiladressen, 219 bisherigen Messwerte, Sprache, Sitzungspräferenzen und das bestehende Sechs-Stunden-Intervall erhalten.** Ihre JSON-Datei blieb bytegenau unverändert. Der erste normale Aktualisierungszyklus speicherte bereits acht neue Abrufversuche in SQLite, darunter sieben Zahlen und den fehlgeschlagenen LinkedIn-Abruf mit `NULL`; dessen letzter Messwert blieb erhalten. Integrität/Fremdschlüssel erfolgreich, Datenbankrechte `600`, Verzeichnis `700`, kein Worker nach dem abgeschlossenen Zyklus übrig. Keine echten Zugangsdaten eingegeben.

Belege: [statischer Editor](evidence/sqlite-static-editor.png), [gespeicherter Wert und Intervall](evidence/sqlite-static-settings.png), [native Migration, Tests und Live-Abrufe](evidence/sqlite-static-native-qa.json). Datenmodell und Zeitstempelformat sind in [BUILD.md](BUILD.md) dokumentiert.

## Offen

- Direkter physischer Menüleisten-Klick, sichtbare Zahl und Kontextmenü; vollständige Tastatur-/VoiceOver-Abnahme.
- Vollständiger Intervall-Dauertest bei geschlossenem Popover und echtes Sleep/Wake; Scheduler und Überlappungsschutz sind im Quellcode/Subprozess geprüft.
- Echter Offline-/Online-Wechsel.
- Authentifizierte Anmeldung und erfolgreiche Live-Abnahmen aller Plattformen; Zugangsdaten wurden auf Nutzerwunsch nicht eingegeben.
- Intel und tatsächliches macOS 14.
- Developer-ID-Signierung, Hardened Runtime und Notarisierung für öffentliche Distribution.

Die App ist ein gebauter, nativ geprüfter lokaler Entwicklungsstand und kein notarisierter öffentlicher Release. Siehe [Mac-Abnahmeplan](MAC_ACCEPTANCE.md).
