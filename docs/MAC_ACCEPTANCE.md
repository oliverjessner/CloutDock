# Mac-Abnahme

Stand: 1. Dezember 2026. Aktuelles Ziel ist die **Menüleisten-App mit Popover**, nicht der frühere Dock-Prototyp. Umfang und Belege stehen in [VALIDATION.md](VALIDATION.md).

## Build und Menüleisten-Modus

- [x] Vollständiger Build auf Apple Silicon; ad hoc signierte `dist/CloutDock.app` erzeugt und Signatur geprüft.
- [x] Reguläre App nach Neustart mit `LSUIElement = true` und LaunchServices-Typ `UIElement` beobachtet.
- [x] Status-Item mit dauerhaftem, vollständigem Gesamtwert implementiert; alte Badge-Präferenz blendet ihn nicht aus.
- [x] Null, unbekannte Werte, aktive/pausierte Accounts, Genauigkeit, unvollständige und veraltete Werte automatisiert geprüft.
- [x] Menüleisten-Zahl ohne Ungefähr-Zeichen; Genauigkeitsdetails weiterhin im Tooltip/Accessibility-Text.
- [x] Native verankerte Popover-Oberfläche geöffnet und bedient.
- [x] Schließen des Popovers lässt den Prozess aktiv; Wiederöffnen ohne App-Neustart geprüft.
- [x] Beenden-Knopf im Popover beendet die Test-App.
- [ ] Menüleisten-Zahl und direkter Klick sowie Kontextmenü physisch prüfen (Computer-Use-Zugriff ohne Popover derzeit nicht verfügbar).
- [ ] Alle Tastaturwege und VoiceOver prüfen.
- [ ] Start und Darstellung auf Intel/macOS 14.

## Accounts, Daten und Abrufe

- [x] Namenseingabe bildet automatisch die passende URL; vorhandene Untertypen/Identitäten bleiben erhalten.
- [x] 45 gemeinsame URL-Fixtures und sechs zusätzliche Namensprüfungen erfolgreich.
- [x] GitHub im Popover hinzugefügt, echte 76 Follower abgerufen.
- [x] Einstellungen und Account-Editor funktionieren im Popover; alte Dock-Einstellung entfernt.
- [x] Reduzierte Übersicht ohne die entfernten Summen-/Kennzahl-/Stand- und Account-Abdeckungszeilen geprüft.
- [x] Echte Plattformlogos mit Originalfarben lokal gebündelt; alle neun Assets in Hell/Dunkel betrachtet und die vorhandenen Accounts im nativen Popover/Einstellungen geprüft.
- [x] Alle sieben beim jüngsten Logo-Update vorgefundenen Accounts und Messreihen erhalten.
- [x] Alle vier regulären Nutzer-Accounts und bisherigen Messwerte nach dem jüngsten Neustart erhalten.
- [x] Beschädigte Daten, private Dateirechte, fehlgeschlagene Schreibvorgänge und Rollback automatisiert geprüft.
- [x] Native SQLite-Migration aller acht Nutzer-Accounts und 219 bisheriger Messwerte bei bytegenau erhaltener JSON-Datei geprüft; acht neue Live-Abfragen einzeln gespeichert.
- [x] 30-Minuten-Option und Migration der alten 15-Minuten-Auswahl geprüft; übrige Intervalle bleiben erhalten.
- [x] Statischen Eintrag nativ hinzugefügt, ungültige Zahl abgefangen, auf Null geändert und nach vollem Neustart erhalten; kein automatischer Abruf.
- [x] Fehlgeschlagener Abruf erhält den vorherigen Messwert und Originalzeitpunkt; echte Erholung geprüft.
- [x] Instagram-Capture-Fehler und abweichendes Geräteprofil behoben; 1.056 öffentliche Follower wie in der funktionierenden CLI im nativen Popover abgerufen.
- [ ] Erfolgreiche authentifizierte Abfragen der tatsächlich benötigten Plattformen prüfen.
- [ ] Profilidentitätswechsel mit zuvor authentifizierter Sitzung nativ prüfen.
- [ ] Echten Offline-/Online-Wechsel prüfen.

## Prozesse, Automatik und Darstellung

- [x] 69 Swift-Tests und 40 Node-Tests erfolgreich.
- [x] Threads-CLI-Parität: 1.500 gerundete öffentliche Follower im gepinnten und gebündelten Worker sowie in der regulären gespeicherten App-Messung; acht Accounts und alte Messwerte erhalten.
- [x] Deutsche Tausenderpunkte ab 1.000, mehrere Gruppen und negative Differenzen geprüft; reale Übersicht zeigt 1.056 / 15.655 / 23.278.
- [x] Deutsch/Englisch/Spanisch in der nativen App sofort gewechselt; Menüs, Zahlen und Editorvalidierung folgen der Auswahl.
- [x] Auswahl nach Neustart wiederhergestellt; alte Dateien ohne Sprache, Persistenz-Rollback und alle 630 Übersetzungseinträge automatisiert geprüft.
- [x] Begrenzte Ausgaben, unmittelbare Login-Meldungen, Bereinigungswartezeit, Deadlines und Worker-Absturz mit Browser-/Renderergruppen getestet.
- [x] Chrome-Lebensdauer ohne Zugangsdaten geprüft; echte Anmeldung auf Nutzerwunsch ausgelassen.
- [ ] Login-/Bestätigungs-/Abbruch-Dialog vollständig im neuen Popover wiederholen.
- [ ] Echte Intervall-Aktualisierung bei geschlossenem Popover und Sleep/Wake prüfen.
- [ ] Hell/Dunkel, reduzierte Transparenz und erhöhter Kontrast im neuen Popover vollständig wiederholen; vorheriger Fenster-Aufbau wurde geprüft.

## Öffentliche Veröffentlichung

- [ ] Developer-ID-Signierung und passende Runtime-Entitlements.
- [ ] Node-/Browserkomponenten für Release signieren und notarisiert prüfen.
- [ ] Apple-Silicon-/Intel- und macOS-14-Matrix abnehmen.
- [ ] Release-Lizenzen und Update-Prozess abschließend prüfen.
