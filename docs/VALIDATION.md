# Tatsächlich ausgeführte Prüfung

Stand: **29. November 2026**, Mac mit Apple Silicon, macOS **27.2.1 (26B131)**, Swift **6.4.2**, mitgelieferter Node **26.13.1**. Dieser Bericht ersetzt den ungeprüften Linux-Prototyp-Stand. Prüfungen auf Intel oder macOS 14 wurden nicht durchgeführt.

## Build und Paket — bestanden

`bash scripts/build-macos.sh` wurde auf diesem Mac vollständig ausgeführt. Ergebnis: **`dist/CloutDock.app`**, lokal ad hoc signiert, etwa 568 MiB. Die endgültige App wurde nach den nativen Fehlerkorrekturen erneut gebaut und geöffnet.

- SHA-256-Prüfung der offiziellen portablen Node-Runtime erfolgreich.
- Originaler Fetchary-Commit `98b7fbe04730d9f6c61d671cdcca8533d79d3ed8` und sämtliche aufgelösten Abhängigkeiten/Integritätswerte aus dem gelieferten Lockfile erhalten; nur der Paketname wurde geändert.
- Build-Verifikation der tatsächlichen Fetchary-API und des paketlokalen Chrome erfolgreich.
- `codesign --verify --deep --strict dist/CloutDock.app` und Property-List-Prüfung erfolgreich.
- App, Node, Chrome und Chrome-Framework haben keine Homebrew-/`/usr/local`-Bibliotheksabhängigkeiten. Alle sieben Bundle-Symlinks bleiben innerhalb der App.
- Die per LaunchServices/Finder gestartete App hatte das Arbeitsverzeichnis `/`, nicht das Repository.
- Separate echte Abfrage mit dem **gebündelten** Node/Worker aus `/tmp`, `PATH=/usr/bin:/bin` und absichtlich falschen Puppeteer-Pfaden erfolgreich. Diese Abfrage benutzte HTTP und beweist für sich allein keinen Browserstart.
- `bash -n` für beide Shellskripte, JavaScript-Syntaxprüfungen und `git diff --check` erfolgreich.

Die Command Line Tools bauen die App, enthalten hier aber kein XCTest. Für die Tests wurde nur für diesen Befehl das installierte vollständige Xcode gewählt; `xcode-select` blieb unverändert. Beim CLT-Linken erscheinen zwei Warnungen über nicht vorhandene Developer-Suchpfade; der Build und die gestartete App funktionieren.

## Offline- und Subprozess-Tests — bestanden

| Prüfung | Ergebnis | Aussage |
| --- | --- | --- |
| `node --test engine/test/*.test.cjs` | **28 erfolgreich, 0 fehlgeschlagen** | Fetchary-Vertrag, Null/fehlend, Kennzahlen, Status, Genauigkeit, Login-Bestätigung, Grenzen, Browser-Lebensdauer |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --scratch-path /tmp/cloutdock-xcode-tests` | **21 erfolgreich, 0 fehlgeschlagen** | 15 Modell-/Speichertests und 6 echte Subprozess-Prüfungen |
| Gemeinsame URL-Datei | **45 Fälle in Swift und Node** | Gleiche Normalisierung und Ablehnung inklusive Domains, Repositorys, Videos, Kodierung und Aliasen |

Die Swift-Prüfungen decken Erststart, Wiederherstellung, private Dateirechte, beschädigte/inkompatible Dateien, atomare Schreibfehler und sichtbaren Rollback ab. Fehlgeschlagene Abrufe erhalten Messwerte und Originalzeit; echte Null, unbekannte Genauigkeit, veraltete Daten und belegte Vergleiche sind geprüft.

Sechs tatsächliche Subprozess-Prüfungen kontrollieren kleine NDJSON-Meldungen während laufender Worker, Abbruch mit Bereinigungswartezeit, beide Ausgabekanäle, zu große Ausgaben, Deadlines sowie einen abgestürzten Worker mit abgetrennter Browsergruppe. Eine zusätzliche Konstellation hat einen bereits beendeten Browser-Hauptprozess und eine weiterlebende Renderergruppe. Auch diese Gruppe wird vor Freigabe der Engine beendet.

Fixture-Tests kontaktieren keine Social-Accounts und sind keine Live-Abnahme sämtlicher Plattformen.

## Native Bedienung — tatsächlich beobachtet

Die gebaute App wurde mit Computer Use bedient; Screenshots und lokale Messdaten wurden geprüft.

- Erststart mit leerer Account-Liste, große unbekannte Summe und funktionierender Zugang zu Einstellungen.
- GitHub-Profil `https://github.com/oliverjessner` hinzugefügt: **76 tatsächliche Follower**. Fetchary meldet unbekannte Genauigkeit; Account und Summe zeigen deshalb **≈ 76**. Keine erfundene Tagesänderung.
- Bezeichnung bearbeitet: UUID und vorhandene Messreihe bleiben erhalten.
- Account pausiert: Zahl bleibt am Account, fällt aus der Summe. Account wieder aktiviert und erfolgreich aktualisiert.
- Stundenintervall und Badge-Einstellung geändert, App beendet und neu gestartet: Account, Messwerte, Pause, Intervall und Badge-Präferenz wiederhergestellt.
- Repository-Adresse im nativen Editor zurückgewiesen; Profil bleibt unverändert.
- Mehrfaches `⌘R` bedient: Oberfläche bleibt benutzbar und Ergebnis konsistent. Der Ausschluss überlappender Operationen ist zusätzlich durch die Guards und die Subprozess-Bereinigung geprüft.
- Fehler mit vorherigem Messwert erzeugt, indem der gebündelte Worker kurzzeitig unerreichbar gemacht und sofort wiederhergestellt wurde: **76 und der ursprüngliche Messzeitpunkt bleiben unverändert**, Oberfläche zeigt veraltet/Abruf fehlgeschlagen. Anschließender echter Abruf erfolgreich. Dies ist eine kontrollierte Integrationsstörung, kein realer Offline-Netzwerktest.
- Fenster geschlossen: Prozess läuft weiter. Doppelklick auf dieselbe App im Finder öffnet die Übersicht über den Reopen-Pfad wieder.
- Nativer Login startet das **im Bundle liegende Chrome**. Bestätigung wird während laufenden Workers verfügbar. Abbruch kehrt zu Einstellungen zurück und speichert keine Sitzung.
- `⌘Q` während laufender Anmeldung beendet App, Worker und eigene Browser. Anschließende Prozesszählung für das Bundle: **0**. Ein im Test gefundener Fehler bei der Quit-Aktionszuordnung im SwiftUI-Sheet wurde korrigiert und erneut nativ geprüft.
- Hell-/Dunkelmodus, reduzierte Transparenz und erhöhter Kontrast über echte macOS-Einstellungen geprüft. Auch pausierte Zeilen bleiben bei erhöhtem Kontrast lesbar. Ursprüngliche Systemeinstellungen anschließend wiederhergestellt.
- Test-Account in der nativen UI entfernt, Standardintervall wiederhergestellt, Testzustand entfernt und App erneut **leer geöffnet**. Es bleiben keine Demo-Accounts oder Anmeldungen zurück.

## Echte Browserintegration ohne Zugangsdaten — bestanden

`node engine/test/worker-lifecycle-live.cjs` öffnete Chrome für kontrollierte Abläufe: Abbruch, Browser-Schließen, SIGTERM, Deadline, explizite Bestätigung einer **anonymen** Sitzung, erneuter Abbruch mit bytegleichem Erhalt der vorhandenen Sitzung und anschließendes Entfernen. Keine Browser-PIDs oder Browsergruppen blieben übrig. Sitzungsdatei nach expliziter Bestätigung: Modus `600`.

Der Deadline-Test setzt ausschließlich im importierten Testaufruf drei Sekunden; die reguläre Login-Deadline bleibt fünf Minuten. Anonyme Bestätigung beweist den Speicherablauf, **keine erfolgreiche Plattform-Anmeldung**.

## Belege

- [Echte Worker-Abfrage](evidence/github-worker-live.json), [gebündelte Abfrage](evidence/bundled-github-live.json), [Bundle-Verifikation](evidence/bundled-runtime.json).
- [Chrome-Lebensdauer](evidence/worker-lifecycle.json), [native Laufzeit](evidence/native-runtime.json), [Fehlererhalt](evidence/native-failed-refresh.json), [Testbereinigung](evidence/native-cleanup.json).
- [Dunkle Ansicht](evidence/native-dark.png), [helle Ansicht](evidence/native-light.png), [erhöhter Kontrast](evidence/native-contrast.png), [Login](evidence/native-login.png), [fehlgeschlagener Abruf](evidence/native-failed-refresh.png).

## Noch nicht nativ abgenommen

- Sichtbarer Dock-Badge, tatsächlicher Dock-Klick und Dock-Kontextmenü: implementiert und im Quellcode geprüft; die Dock-Oberfläche war mit dem verfügbaren Computer-Use-Zugriff nicht erreichbar (Timeouts). Der gemeinsame Reopen-Pfad wurde über Finder erfolgreich bedient.
- Vollständiges 15-Minuten-/6-Stunden-Intervall bei verborgenem Fenster und echtes Sleep/Wake. Timer, Fälligkeitsprüfung und Überlappungsschutz wurden im Quellcode geprüft; kein entsprechender Dauertest wird behauptet.
- Echter Offline-Netzwerktest mit anschließendem Online-Wechsel.
- Authentifizierte Anmeldung mit vom Nutzer selbst eingegebenen Zugangsdaten; Live-Abfragen der anderen acht Plattformen.
- VoiceOver-Vollabnahme, Intel und echtes macOS 14.
- Developer-ID-Signierung, Hardened Runtime und Notarisierung für öffentliche Distribution.

Die App ist ein gebauter und nativ geprüfter lokaler Entwicklungsstand. Sie ist kein notarisierter öffentlicher Release. Offene manuelle Prüfungen stehen im [Abnahmeplan](MAC_ACCEPTANCE.md).
