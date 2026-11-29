# Mac-Abnahme

Stand: 29. November 2026. Häkchen beziehen sich nur auf tatsächlich ausgeführte Prüfungen; Umfang und Belege stehen in [VALIDATION.md](VALIDATION.md).

## Build und Start

- [x] `bash scripts/build-macos.sh` auf Apple Silicon ausgeführt, ad hoc signierte App erzeugt.
- [x] `dist/CloutDock.app` geöffnet, Erststart leer.
- [x] LaunchServices/Finder-Start mit Arbeitsverzeichnis `/` und gebündelte Worker-Abfrage aus `/tmp`.
- [x] Bundle-Verifikation, private Runtime und Browser, vollständige Signaturprüfung.
- [x] Native Hell-/Dunkelansicht, Transparenz reduzieren und erhöhter Kontrast; Systemzustand danach wiederhergestellt.
- [ ] Tatsächlicher Start auf macOS 14 und Intel.

## Accounts und Messwerte

- [x] GitHub hinzugefügt, echte 76 Follower, unbekannte Genauigkeit korrekt markiert.
- [x] Bezeichnung bearbeitet, Identität/Messreihe erhalten; pausiert und reaktiviert.
- [x] Ungültige Repository-Adresse im nativen Editor zurückgewiesen.
- [x] Gemeinsame 45 URL-Fälle in Swift und Node, einschließlich Duplikatgrundlage, Tracking und Aliasen.
- [x] Null, unbekannt, fachlich getrennte Abonnenten und exakte Vergleichsbasis offline getestet.
- [x] Messwerte, Einstellungen und Pause nach App-Neustart wiederhergestellt.
- [x] Account nativ entfernt; keine Test-Accounts/Sitzungen bleiben zurück.
- [ ] Geänderte Profilidentität mit zuvor authentifizierter Sitzung nativ prüfen.
- [ ] Weitere Plattformen mit eigenen Accounts live prüfen.

## Fehler, Anmeldung und Prozesse

- [x] Native kontrollierte Abrufstörung erhält alte Zahl und Originalzeit; tatsächliche Erholung nach Wiederherstellung erfolgreich.
- [x] Nativer Login öffnet gebündelten Browser, Bereitschaft erreicht App während laufenden Workers.
- [x] Nativer Abbruch speichert keine Sitzung.
- [x] Chrome-Integration: Browser-Schließen, SIGTERM, Test-Deadline, anonyme explizite Bestätigung, private Dateirechte, bestehende Sitzung bei Abbruch erhalten und Logout.
- [x] Mehrfaches Aktualisieren nativ bedient; Subprozess-Tests sichern Abschluss und Bereinigung vor nächster Operation.
- [x] `⌘Q` während Login beendet App und eigene Node-/Chrome-Prozesse; Null-Prozesszählung geprüft.
- [x] Absturz mit weiterlaufender Browser-/Renderergruppe durch tatsächliche Subprozess-Tests geprüft.
- [x] Beschädigte/inkompatible Daten und fehlgeschlagene Schreibvorgänge offline geprüft; Dateien bleiben erhalten.
- [ ] Anmeldung mit Nutzer-Zugangsdaten, anschließendem authentifiziertem Abruf und erneuter Sitzung prüfen.
- [ ] Echten Offline-/Online-Wechsel prüfen.

## Dock und Lebenszyklus

- [x] Fenster-Schließen lässt App aktiv; Reopen über Finder öffnet dieselbe Übersicht.
- [x] `⌘,`, `⌘R` und `⌘Q` bedient.
- [x] Badge-Präferenz geändert und nach Neustart wiederhergestellt; Berechnung im Quellcode geprüft.
- [ ] Badge selbst im Dock visuell prüfen: ungefähre, unvollständige und veraltete Summen sowie Ein-/Ausblenden.
- [ ] Tatsächlichen Dock-Klick und Dock-Menü Übersicht/Aktualisieren/Einstellungen prüfen.
- [ ] Automatische Aktualisierung nach echtem Intervall bei geschlossenem Fenster prüfen.
- [ ] Sleep/Wake ohne überlappende Abrufe prüfen.
- [ ] VoiceOver und vollständige Tastaturnavigation prüfen.

## Öffentliche Veröffentlichung

- [ ] Developer-ID-Signierung und passende Runtime-Entitlements.
- [ ] Eingebettete Node-/Browserkomponenten für Release signieren und notarisiert prüfen.
- [ ] Apple-Silicon-/Intel- und macOS-14-Matrix abnehmen.
- [ ] Release-Lizenzen und Update-Prozess abschließend prüfen.
