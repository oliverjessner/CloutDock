> Der ursprüngliche Audit unten beschreibt Fetchary 3.1.0. Die anschließende [Behebung und Nachprüfung mit 3.1.1](#behebung-und-nachprüfung-mit-fetchary-311) ist am Ende dokumentiert.

## Ergebnis

Die gemeinsame Detailansicht, normale Maus-Refreshes, Cache-Anzeige, Rücknavigation und die Trennung von GitHub-Repositories funktionieren grundsätzlich. Die Datenlücken sind überwiegend schon im Fetchary-Ergebnis vorhanden. Zusätzlich bestehen echte Fehler in CloutDocks Tastatursteuerung, Cache-Aktivierung und Darstellung. Die derzeitigen grünen Tests decken insbesondere die AppKit-/Popover-Integration nicht vollständig ab.

Der wichtigste reproduzierte Fehler: **Command-R in einer Post-Ansicht aktualisiert alle Follower-Accounts statt des Posts.** Das ist eindeutig CloutDock-Logik.

Ein zweiter klarer Upstream-Befund betrifft LinkedIn: Fetchary entfernt bei authentifizierten Fehlern den nicht standardmäßigen HTTP-Status 999. Dadurch sieht CloutDock einen generischen Netzwerkfehler statt des beobachteten Zugriffsblocks.

## Methode und Nachweise

- Native Bedienung der tatsächlich laufenden App über Computer Use: alle fünf konfigurierten Post-Plattformen, GitHub und YouTube als Abgrenzung.
- Direkte Extraktion mit dem **mitgelieferten** Fetchary und denselben CloutDock-Optionen. Die CloutDock-Normalisierung wurde auf exakt dasselbe Ergebnis angewendet; dadurch entstehen keine Unterschiede durch zwei zeitlich getrennte Captures.
- Abgleich mit den Source-/Bundle-Hashes, tatsächlicher Prozessversion und schreibgeschützten SQLite-Snapshots.
- 22 aktuelle Node-Post-Tests und 35 aktuelle Swift-Post-/Cache-/Bildlader-Tests erneut ausgeführt: alle bestanden. Die isolierten Tests verwenden temporäre Datenverzeichnisse und lokale Worker, nicht die laufende Benutzer-Datenbank.
- Zusätzliche Source-Prüfung und ein isolierter CoreText-Nachweis für kurze mehrzeilige Captions. Native Beobachtung, isolierter Test und reine Source-Ableitung werden unten getrennt ausgewiesen.

Nachweisdateien:

- [Runtime, Bundle-Abgleich und Datenbank-Snapshots](../evidence/latest-post-audit-runtime-2026-12-06.json)
- [Fetchary gegen CloutDock, inklusive LinkedIn-Sitzungsvergleich](../evidence/latest-post-audit-extraction-2026-12-06.json)
- [Source-Befunde mit Zeilennummern und Nachweisgrenzen](../evidence/latest-post-audit-static-2026-12-06.md)

## CloutDock-Befunde

### P1 – Command-R startet den falschen Refresh

**Nativ reproduziert:** In der X-Post-Ansicht wurde Command-R gedrückt. Der Post-Refresh-Button wechselte nicht in den Ladezustand, und der Post blieb beim erfolgreichen Abruf von **13:52:23**. Zurück in der Übersicht erschien dagegen „Accounts werden aktualisiert …“. Nach Abschluss wurde der nächste globale Abruf auf ungefähr **20:00** verschoben.

Der schreibgeschützte Datenbankvergleich bestätigt acht neue Account-Abrufversuche und sieben neue Follower-Messungen. LinkedIn behielt seinen alten Messwert. Das war kein normaler Post-Refresh und kein Fetchary-Problem.

**Ursache:** `Application.swift:164–175` fängt Command-R im AppKit-Key-Monitor ab, ruft `refresh()` auf und konsumiert das Ereignis. `refresh()` an Zeile 185 ruft immer `store.requestRefresh()` auf. Der Post-Shortcut in `LatestPostViews.swift:44–53` erreicht SwiftUI deshalb nicht. Die GitHub-Detailansicht ist von derselben globalen Weiterleitung betroffen.

**Empfehlung:** Tastatur- und Maus-Aktion müssen denselben, von der sichtbaren Route abhängigen Refresh benutzen: Post-Detail → Post; GitHub-Detail → GitHub-Account/Repositories; Übersicht → global. Einen Integrationstest für die AppKit-Weiterleitung ergänzen; reine AppStore-Tests erkennen diesen Fehler nicht.

### P2 – Wiederöffnen eines ausgewählten Details prüft den Cache-TTL nicht

**Nativ reproduziert und Source-bestätigt:** Der X-Cache stammte von **13:52:23.844**. Das Detail wurde vor Ablauf um ungefähr **14:04** geöffnet und mit Escape geschlossen, ohne die ausgewählte Route zu verlassen. Nach **14:07:37**, also mehr als 15 Minuten nach dem Cache-Zeitpunkt, wurde das Popover wieder geöffnet: kein Ladeindikator, weiterhin Abrufzeit 13:52. Der anschließende Mausklick auf Post-Refresh startete sofort einen Abruf und aktualisierte den erfolgreichen Cache auf **14:08:18.913**. Danach zeigte auch die native Karte 14:08. Uhrzeit und Datenbank-Zeitstempel wurden für den Versuch nicht manipuliert.

Die TTL-Prüfung liegt ausschließlich in `AppStore.openAccountDetail`. Beim Schließen des Popovers bleibt die ausgewählte Detailroute erhalten. `Application.showPopover()` zeigt diesen vorhandenen View wieder an, ohne seine Cache-Frische zu prüfen. Deshalb ist Zurück → Account anklicken ein anderer Pfad als Popover schließen → Popover öffnen. Der erfolgreiche anschließende manuelle Abruf grenzt den Fehler von einem Fetchary-Ausfall ab.

**Empfehlung:** Beim tatsächlichen Anzeigen eines ausgewählten Post-Details die Cache-Frische prüfen und einen abgelaufenen Eintrag asynchron aktualisieren. Die bestehenden Deduplizierungsregeln verwenden, ohne einen neuen Timer einzuführen. GitHub muss weiterhin ohne zusätzlichen Abruf geöffnet werden.

### P2 – Kurze Captions mit Unicode-Zeilenumbrüchen können abgeschnitten bleiben

**Isoliert reproduziert, kein Testtext in die Benutzer-Datenbank geschrieben:** Die Caption `One\u{2028}Two\u{2028}Three\u{2028}Four\u{2028}Five\u{2028}Six` hat 27 Zeichen und sechs echte Textzeilen. Die UI beschränkt sie auf fünf Zeilen. „Mehr anzeigen“ wird aber nur bei mehr als 180 Zeichen oder einem LF (`\n`) angeboten. Ergebnis des CoreText-Nachweises: `characters=27 containsLF=false renderedLines=6 showsMore=false`.

**Ursache:** `LatestPostViews.swift:145–151`; CloutDock verwendet eine Zeichen-/LF-Heuristik statt der tatsächlichen Kürzung. Auch CR-only-Zeilenumbrüche passen nicht zur Bedingung.

**Empfehlung:** Tatsächliche Textkürzung erkennen oder mindestens alle unterstützten Zeilentrenner berücksichtigen. Keine Kürzung ohne erreichbaren vollständigen Text.

### P2 – „Dieser Post enthält keinen Text“ verwechselt unbekannt mit leer

**Nativ und im API-Vertrag bestätigt:** Die X-Karte zeigt „Dieser Post enthält keinen Text“. Der verwendete Originalpost `https://x.com/oliverjessner/status/2120123423468708221` öffnet korrekt im Standardbrowser und enthält dort Text und ein Bild. Fetchary liefert für diesen Post lediglich einen Link mit `text: null` und `media: []`.

Die Fetchary-Typdefinition erklärt `null` ausdrücklich als nicht verfügbare Metadaten. CloutDocks Text in `LatestPostViews.swift:157–159` behauptet dagegen, der Post selbst habe keinen Text. Der Browser war angemeldet; das beweist keine identische Zugriffsmöglichkeit für die anonyme Extraktion, wohl aber die zu weitgehende Aussage der UI.

**Empfehlung:** Bei unbekannter Caption „Text nicht verfügbar“ verwenden. Fehlende Extraktionsdaten nicht als bestätigte Eigenschaft des Originalposts formulieren.

### P2 – Fragmentierte Accessibility-Semantik der Account-Zeilen

**Nativ beobachtet und Source-bestätigt:** Instagram wird im Accessibility-Baum als mehrere Buttons für Plattformname, Followerzahl, Accountname, Delta und Zeit angezeigt. GitHub ist dagegen ein zusammenhängender nativer Button.

Tab fokussiert die Instagram-Zeile sichtbar, und Return öffnet das richtige Detail. Die Tastaturnavigation ist deshalb **nicht generell defekt**. Die mehrfachen Button-Aliase bleiben jedoch ein Problem für eine verständliche Screenreader-Struktur. Ursache ist die Button-Trait/-Action auf einer unkombinierten Hierarchie in `Views.swift:361–369`.

**Empfehlung:** Die Zeile als eine verständlich benannte Aktion exponieren; einen gegebenenfalls separaten Anmelde-Button weiterhin separat bedienbar lassen. Ein tatsächlicher VoiceOver-Hörtest wurde nicht durchgeführt.

## Fetchary-/Zugriffsbefunde

Alle folgenden Vergleiche verwenden Fetchary 3.1.0 aus dem laufenden App-Bundle. „Alle akzeptiert“ bedeutet: In diesem Capture hat CloutDock keinen eigenen gültigen Post verworfen. Es beweist keine vollständige Plattform-Historie.

| Plattform                                | Tatsächlicher Fetchary-Ausgang                                       | CloutDock/UI                                                                                  | Einordnung                                                                                                      |
| ---------------------------------------- | -------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| Instagram `@oliverjessner`               | 12 eigene Posts, alle ohne Datum und ohne Medien; Captions vorhanden | Alle 12 akzeptiert; erster Post `DIlxZqqtvpT`, dieselbe USB-C/GPMI-Caption; „Gefundener Post“ | Metadaten-/Reihenfolgelücke schon vor CloutDock. Kein Nachweis, dass dieser Post chronologisch der neueste ist. |
| TikTok `@oliverjessner`                  | Erfolgreicher Capture, HTTP 200, aber `data: []`                     | Erfolgreicher leerer Cache und Empty State; keine Posts herausgefiltert                       | Upstream-Capture-/Parser-/Zugriffslücke. HTTP 200 beweist keine öffentlich lesbare vollständige Post-Liste.     |
| Threads `@oliverjessner`                 | 5 eigene Posts, 4 mit Datum                                          | Neuester datierter Post `Dgm2yShCIEG`, 6. Dez. 13:29, Caption mit 252 UTF-16-Einheiten        | Auswahl korrekt. Dieser neueste Post hat auch im API-Ergebnis keine Medien.                                     |
| X `@oliverjessner`                       | 5 Links, alle ohne Datum, Caption oder Medien                        | Alle akzeptiert; erster Link als „Gefundener Post“                                            | Fehlende Metadaten stammen aus Fetchary; die kategorische Kein-Text-Meldung ist zusätzlich CloutDock.           |
| LinkedIn ohne Sitzung                    | HTTP 999                                                             | Fehlerzustand                                                                                 | Zugriffsblock; nicht als leerer erfolgreicher Post-Befund behandelt.                                            |
| LinkedIn mit der vorhandenen App-Sitzung | HTTP 302, danach HTTP 999; der SDK-Fehler verliert den Status        | Derselbe Netzwerkfehler wie in der laufenden App                                              | Server-Zugriffsblock plus diagnostischer Informationsverlust in Fetchary.                                       |

Ein zusätzlicher exakt einargumentiger Instagram-Aufruf mit Fetcharys Default-Optionen scheiterte mit `FetcharyBrowserError`, Phase `resource`. Er lieferte keine besseren Daten. Daraus lässt sich nicht ableiten, dass CloutDocks bestehende Profilkonfiguration die fehlenden Metadaten verursacht.

### LinkedIn: Status 999 wird im authentifizierten Fehlerpfad entfernt

Der Vergleich mit der vorhandenen Sitzung wurde einmal lesend ausgeführt, ohne Login oder Aufruf einer Sitzungs-Speicherfunktion. Der beobachtete Verlauf war: Profilanfrage mit Sitzungscookie → 302 → Profilanfrage ohne Sitzungscookie → 999. Daraus wird **nicht** behauptet, die gespeicherte Sitzung sei sicher abgelaufen; der Verlauf allein beweist das nicht.

`fetchary/src/capture/cookie-errors.js:64` bewahrt nur Statuswerte von 100 bis 599. Der nicht standardmäßige LinkedIn-Status 999 verschwindet daher bei der Fehler-Sanitization. CloutDock erhält einen generischen `FetcharyFetchError` ohne Status und ordnet ihn dem Netzwerkfehler zu. Die anonyme Vergleichsanfrage bewahrt 999 und wird als Zugriffssperre erkannt.

Der Fix gehört zunächst in Fetcharys sichere Fehlerweitergabe: 999 als explizit erlaubtes LinkedIn-Zugriffssignal erhalten, ohne URL-/Cookie-Inhalte preiszugeben. Das löst die falsche Diagnose; es garantiert nicht, dass LinkedIn danach die Daten freigibt. Inhalt, Größe, Änderungszeit und Berechtigungen der Sitzungsdatei blieben unverändert; der Nachweis speichert nur Gleichheitswerte und keine Cookies oder Credential-Hashes.

## Funktionstest-Matrix

| Funktion                                                           | Nachweis                                                                                                                                  | Ergebnis                                                                                                                                                  |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Navigation in alle fünf konfigurierten Post-Plattformen und zurück | Laufende native App                                                                                                                       | Funktioniert, fixe Popover-Geometrie blieb erhalten.                                                                                                      |
| Lokale Follower-Metriken sofort sichtbar                           | Alle fünf Details                                                                                                                         | Funktioniert, auch während Laden/Fehler.                                                                                                                  |
| Manueller Maus-Refresh                                             | Instagram und TikTok                                                                                                                      | Ladeindikator; TikTok-Cachezeit wechselte von 13:50 auf 13:57. Kein Post wurde erfunden.                                                                  |
| Vorhandener Post während Refresh                                   | Instagram                                                                                                                                 | Die bisherige Caption blieb während des Abrufs sichtbar.                                                                                                  |
| Skeleton und wartender Worker                                      | TikTok sowie LinkedIn während des fehlerhaft gestarteten globalen Batches                                                                 | Sichtbar und bedienbar; Zurück blieb möglich.                                                                                                             |
| Frischer Cache beim erneuten Öffnen                                | Instagram, X und Threads                                                                                                                  | Sofortige Anzeige ohne neuen Ladezustand; jeweiliger Abrufzeitpunkt blieb erhalten.                                                                       |
| Abgelaufener Cache beim Wiederöffnen des ausgewählten Popovers     | X, ohne Uhr-/Cache-Manipulation                                                                                                           | Fehler bestätigt: nach mehr als 15 Minuten keine automatische Aktualisierung; Maus-Refresh funktioniert anschließend.                                     |
| Datum bekannt/unbekannt                                            | Threads versus Instagram/X                                                                                                                | Korrekte unterschiedliche Kennzeichnung; keine erfundenen Zeitpunkte.                                                                                     |
| Caption auf-/einklappen                                            | Threads                                                                                                                                   | „Mehr anzeigen“/„Weniger anzeigen“ funktioniert; Unicode-Sonderfall siehe Befund.                                                                         |
| Originalpost öffnen                                                | X                                                                                                                                         | Exakter gespeicherter Post im Standardbrowser geöffnet; neu erzeugter Test-Tab danach geschlossen.                                                        |
| Schneller Wechsel / kein fremder Post in anderer Karte             | Native Wechsel zwischen mehreren Accounts; zusätzliche isolierte Integrationstests                                                        | Kein falscher Account-Inhalt beobachtet.                                                                                                                  |
| Netzwerkfehler, Timeout und Erhalt des letzten Erfolgs             | LinkedIn nativ; gezielte Swift-/Node-Tests mit isolierten Daten                                                                           | Fehler sichtbar; Retention-/Timeout-Regeln isoliert bestanden. Ein künstlicher Netzausfall wurde am Nutzerrechner nicht erzeugt.                          |
| GitHub bleibt Repository-Ansicht                                   | Laufende App                                                                                                                              | 8 Repositories, 167 Stars, keine Post-Karte.                                                                                                              |
| Nicht unterstützte Plattform                                       | YouTube nativ; weitere Capability-/Worker-Tests                                                                                           | Klick öffnete keine Post-Ansicht; keine fehlerhaften Post-Abfragen.                                                                                       |
| Bilder, statische Video-Vorschau, Medienzähler                     | Aktuelle Eigenaccount-Captures enthalten beim jeweils ausgewählten Post keine Medien; 10 isolierte Bildlader-Tests plus Post-Medien-Tests | Kein vollständiger Live-UI-Nachweis für diese drei Darstellungen. Fehlende Vorschaubilder hier nicht als bewiesener CloutDock-Bildladerfehler eingestuft. |
| Datenbank-Cache über Neustart, TTL-Invalidierung, Deduplizierung   | Isolierte native Worker-/SQLite-Tests                                                                                                     | Bestanden; die laufende Hauptinstanz wurde dafür nicht neu gestartet. Popover-TTL-Pfad bleibt eigener Befund.                                             |
| Light Mode, andere Sprachen, VoiceOver-Audio                       | Nicht in der laufenden Sitzung verändert                                                                                                  | Nicht nativ abgenommen. Aktuell geprüft: deutscher Dark Mode; Lokalisierung/Struktur zusätzlich in Source/Tests.                                          |

## Zustand des Rechners und Datenänderungen

Die erste App-Verbindung über den Namen öffnete versehentlich zusätzlich `/Applications/CloutDock.app` (0.2.0 mit Fetchary 3.0.2). Diese alte Version konnte die Schema-4-Datenbank nicht öffnen und wurde über ihren eigenen Beenden-Button wieder geschlossen. Danach wurde ausschließlich der schon laufende neue Prozess aus `dist/CloutDock.app` geprüft. Der Zwischenfall wird nicht als vom Nutzer verursachter Doppelstart eingeordnet.

Normale Post-Refreshes aktualisierten Post-Caches. Der bei der Tastaturprüfung aufgedeckte Command-R-Fehler löste außerdem den beschriebenen gültigen globalen Messbatch aus. Die Follower-Gesamtsumme blieb beobachtet bei 24.790; Messhistorien und Abrufzeitpunkte wurden durch diesen Batch trotzdem fortgeschrieben. Es wird deshalb ausdrücklich **nicht** behauptet, die gesamte Benutzerdatenbank sei während des interaktiven Audits unverändert geblieben.

Der abschließende schreibgeschützte Snapshot um **14:09:27** bestätigt: weiterhin acht Accounts und dieselbe Gesamtsumme. Sämtliche maßgeblichen Tabellen-Hashes entsprechen exakt dem Zwischenstand nach dem globalen Command-R-Batch; spätere Post-Anfragen haben also keine weiteren Follower-/Repository-/Einstellungsdaten verändert. Die vier Post-Cachezeiten sind Instagram 13:56:48.244, TikTok 13:57:09.987, Threads 14:01:27.281 und X 14:08:18.913. Nur die ursprüngliche aktuelle `dist`-Instanz mit PID 62930 läuft noch; Binärdatei, mitgelieferte Engine und Source-/Manifest-/Lockfile-Hashes blieben während des Audits unverändert.

Keine Accounts oder Historien wurden gelöscht, keine Anmeldedaten ausgegeben, keine Nutzer-Systemeinstellungen geändert und keine Produktionsquellen korrigiert. Erstellt wurden Audit-/Diagnosenachweise. Die laufende aktuelle App bleibt erhalten.

## Empfohlene Reihenfolge

1. Command-R routenabhängig korrigieren und durch einen AppKit-Integrationstest absichern.
2. Sichtbarwerden eines noch ausgewählten Post-Details in die TTL-Prüfung einbeziehen.
3. „Text nicht verfügbar“, sichere Caption-Erweiterung und eine zusammengefasste Accessibility-Aktion umsetzen.
4. Fetcharys Status-999-Sanitization separat reparieren und anschließend LinkedIn mit identischem Sitzungs-/Zugriffskontext erneut prüfen.
5. Für vollständigere Instagram-/TikTok-/X-Post-Metadaten an den jeweiligen Fetchary-Captures/Parsern weiterarbeiten. Erst danach fehlende Medien mit echten Live-Post-Daten im nativen UI abnehmen.


## Behebung und Nachprüfung mit Fetchary 3.1.1

Die npm-Abhängigkeit, Install-Script-Freigabe, Lockdatei und lokale Installation sind auf **3.1.1** aktualisiert. CloutDocks App-Version bleibt **0.3.0**. Der ursprüngliche Audit und seine Nachweise bleiben als historischer Befund erhalten.

Die fünf CloutDock-Korrekturen:

| Befund | Korrektur | Nachweis |
| --- | --- | --- |
| Command-R startet globalen Refresh | AppKit und sichtbare SwiftUI-Buttons verwenden dieselbe routenabhängige Aktion: Post, GitHub-Account/Repositories oder Übersicht. Einstellungen und überlagerte Dialoge starten keinen unsichtbaren Refresh. | Echte NSEvent-Weiterleitung mit isoliertem Worker; zusätzlich native X-Prüfung mit Datenbankvergleich. |
| TTL fehlt beim Popover-Wiederöffnen | Der tatsächliche `NSPopoverDelegate.popoverDidShow`-Callback prüft den noch ausgewählten Post. Auch die Rückkehr aus Einstellungen benutzt den gemeinsamen Hook; aktive/ausstehende Anfragen werden dedupliziert. | Callback-Integrationstest mit injizierter Uhr überschreitet die TTL ohne Änderung der Systemzeit oder Benutzerdatenbank; frisches Detail wurde zusätzlich nativ geschlossen/wieder geöffnet. |
| Abgeschnittene Unicode-Caption ohne Erweiterung | Die tatsächlichen begrenzten und vollständigen SwiftUI-Textlayouts werden bei derselben Breite verglichen. | Gehostete View-Tests für LF, CR, CRLF, U+2028, U+2029, schmal/breit, Erweiterung und erreichbares Einklappen. |
| Unbekannter Text wird als leer behauptet | Fehlende Caption-Metadaten heißen in Deutsch, Englisch und Spanisch entsprechend „Text nicht verfügbar“. | UI-Verwendung und Lokalisierungen geprüft. |
| Fragmentierte Account-Aktion | Post-Zeilen verwenden einen nativen Button mit gemeinsamem verständlichem Label. Eine nötige Anmeldung bleibt ein eigener benachbarter Button. | Semantiktests und erneute native AX-Prüfung. Bei der ersten Nachprüfung wurde zusätzlich eine durch `children: .ignore` verlorene Button-Rolle entdeckt; diese Modifikation wurde entfernt. Der explizite Tastaturfokus sowie Return/Space-Aktivierung bleiben erhalten. |

Der native X-Test zeigt jetzt den Originaltext zum OpenEmperor-Projekt **und das echte Bild**, während das unbekannte Veröffentlichungsdatum weiterhin ausdrücklich unbekannt bleibt. Command-R zeigte den Post-Ladezustand und schrieb nur einen neuen X-Post-Cachezeitpunkt. Alle maßgeblichen Tabellen einschließlich Follower-Messungen, Abrufversuchen, GitHub-Repositories und Einstellungen blieben gegenüber dem Snapshot **nach Abschluss des App-Starts** exakt gleich. Der globale Zeitplan änderte sich durch diesen Post-Refresh nicht.

LinkedIn zeigt jetzt „Die Plattform blockiert den Post-Abruf. Bitte später erneut versuchen.“ Der direkte SDK-Vergleich bestätigt den erhaltenen authentifizierten HTTP-Status **999**, den stabilen CloutDock-Code `latest_post_blocked` und eine unveränderte gespeicherte Sitzung. Die gleiche Fehlerkategorie gilt für bestätigte 403-/429-Blocks. Fehlgeschlagene Anfragen behalten einen vorhandenen Post-Cache und dessen letzten erfolgreichen Zeitpunkt.

Der [aktuelle SDK-/Normalizer-Vergleich](../evidence/latest-post-fetchary-3.1.1.json) zeigt außerdem:

- Instagram: zwölf eigene Posts mit Captions und jetzt zwölf Bildvorschauen. Die Datumsangaben fehlen weiterhin; CloutDock behauptet deshalb keine gesicherte chronologische Neuheit.
- X: fünf Captions; der zuvor nur als Link erfasste ausgewählte Post enthält jetzt Text und Bild.
- Threads: der neueste gelieferte datierte Post wird korrekt ausgewählt. Der Live-Inhalt hat sich seit dem ursprünglichen Audit weiterentwickelt.
- TikTok: weiterhin HTTP 200 mit leerem SDK-Array; CloutDock filtert keine vorhandenen Posts heraus. Das bleibt eine Upstream-/Zugriffsgrenze.
- LinkedIn: bestätigter Server-Block. Die Diagnose ist korrigiert; das Update garantiert keinen Zugriff auf die Daten.

Vier erste Browser-Launch-Versuche überlappten mit der Neuinstallation während des Builds. Sie sind im Nachweis separat als ungeeignet für Plattform-Aussagen erhalten; die vier öffentlichen Captures wurden erst nach erfolgreicher Browser-Startprüfung bei stabiler Installation erneut ausgeführt. LinkedIn wurde nach dem bestätigten Block nicht wiederholt.

Die [Nachprüfungsdatei](../evidence/latest-post-audit-fixes-2026-12-06.json) enthält Prüfzahlen, native Beobachtungen und die schreibgeschützten Vorher-/Nachher-Snapshots. Normale App-Neustarts haben die bestehenden automatischen Follower-/Repository-Abrufe ausgelöst. Die Datenbank war deshalb nicht über die gesamte Migration unverändert; die nachgewiesene Unverändertheit betrifft ausdrücklich die Post-Operationen nach Abschluss des Starts. Keine Anmeldung wurde durchgeführt und keine Historie gelöscht.

Ein erneuter vollständiger nativer 15-Minuten-Warteversuch, VoiceOver-Audio sowie alle Darstellungsvarianten sind nicht als abgenommen ausgewiesen. Der abgelaufene Wiederöffnungsfall wird stattdessen am echten AppKit-Callback deterministisch getestet. Diese Grenzen sind von den korrigierten und geprüften CloutDock-Fehlern getrennt dokumentiert.

Automatisierte Nachprüfung: **112/112 Engine-Tests, 153/153 Skript-Tests und 154/154 Swift-Tests**, ohne Fehler oder ausgelassene Tests. Darunter sind fünf zusätzliche AppKit-/Lifecycle-Regressionstests und sieben gehostete Layout-/Semantiktests. Der isolierte Offscreen-Host stellt keinen gefüllten Accessibility-Baum bereit; die tatsächliche Button-Rolle wird deshalb am gebauten nativen App-Prozess geprüft und nicht aus Label-Tests abgeleitet.

Die native Bildprüfung bestätigt zusätzlich die tatsächlich geladene Instagram-Vorschau zum GPMI-Post. Es wurde kein Testbild in die Benutzerdatenbank geschrieben.

Die abschließende native Prüfung am erneut gebauten Prozess bestätigt je einen echten Button pro Post-Account. Return auf Instagram öffnet dessen Detail; Tab wechselt zur TikTok-Zeile und Leertaste öffnet TikTok. Der explizite Fokus verhindert damit eine Regression bei ausgeschalteter allgemeiner Button-Tabnavigation. Die gebaute App enthält Fetchary 3.1.1; Manifest, Lockdatei und Engine stimmen mit dem Arbeitsverzeichnis überein.

Die finale Plattformprüfung bestätigt außerdem TikToks erfolgreichen Leerzustand, Threads mit dem aktualisierten datierten Post um 14:44 Ortszeit und die unveränderte GitHub-Repositoryansicht mit acht gemessenen Repositories und 167 Stars. Die neue App bleibt in der Übersicht geöffnet.


## Spätere Erweiterung: YouTube und TikTok-Nachprüfung

YouTube unterstützt nun ebenfalls die gemeinsame Detailroute, über Fetcharys öffentliches `extractVideos` statt `extractPosts`. Ein einzelner Abruf der kanalzugehörigen `/videos`-Seite wird auf das Upload-Grid begrenzt; ein Link außerhalb dieses Bereichs wurde im echten Capture ausgeschlossen. Das SDK liefert keine gesicherten Titel, Veröffentlichungsdaten oder Vorschaubilder für diese Videolinks. Die Karte heißt deshalb „Gefundenes Video“, zeigt unbekannte Metadaten offen und öffnet die validierte Watch-URL. Die Subscriber-Zahl bleibt davon getrennt. Der frühere Audit-Eintrag, dass YouTube keine Detailansicht öffnet, beschreibt den Stand vor dieser Erweiterung.

Die erneute TikTok-Prüfung bestätigt ein weiterhin ungelöstes Lieferproblem: Das Profil nennt 864 Videos, während `/api/post/item_list` mit HTTP 200 und einem Body von null Bytes antwortet. Weder der SDK-Standardaufruf ohne CloutDock noch `extractVideos` liefert auslesbare Einträge. Ein frischer anonymer Chromium-Vergleich ohne Fetcharys Anfrage-Proxy erhielt ebenfalls leere Antworten und wurde bei einem konservativen Challenge-Markup-Treffer beendet. Die Sichtbarkeit dieser Challenge wurde nicht geprüft; sie wurde nicht bedient. Daraus wird keine bewiesene Lösung durch Anmeldung, andere TLS-Profile oder Parser-Heuristiken abgeleitet.

CloutDock zeigt für den leeren TikTok-Befund jetzt „Keine TikTok-Posts verfügbar“ und bietet das öffentliche Profil an. Das ist eine Darstellungsverbesserung, **keine reparierte TikTok-Extraktion**. Ein zweiter leerer Video-Abruf wird nicht als Fallback ausgeführt. Fetchary benötigt eine eindeutige Weitergabe von Zugriff-/Verfügbarkeitsproblemen statt eines stillen leeren Erfolgs; die eigentliche öffentliche Datenlieferung bleibt gesondert zu klären.

Nachweise: [YouTube-Scope und Videolinks](../evidence/youtube-videos-2026-12-06.json), [TikTok-SDK-/Transportvergleich und konkreter Upstream-Folgeauftrag](../evidence/tiktok-video-diagnosis-2026-12-06.json). Automatisierte Checks: 270 Node-Tests und 158 Swift-Tests vollständig grün; die 15 UI-/Lokalisierungschecks nach der letzten Textänderung ebenfalls grün. Keine Fetchary-Quellen oder Zugangsdaten wurden geändert.

Die neu gebaute App wurde abschließend nativ geprüft: YouTube ist ein einzelner Account-Button mit „Video anzeigen“, der Abruf wartet korrekt hinter dem normalen Start-Refresh und die fertige Videokarte enthält `4mwxAcGQjnI` mit der validierten Watch-URL. Die fehlenden Metadaten bleiben ausdrücklich unbekannt. Die App läuft mit dieser YouTube-Ansicht weiter. [Native UI-/Cache-Prüfung](../evidence/youtube-ui-2026-12-06.json). Nach dem TikTok-Challenge-Signal wurde kein weiterer nativer TikTok-Postabruf ausgelöst.


## Nachprüfung mit Fetchary 3.2.0 am 7. Dezember 2026

Die auf 3.2.0 aktualisierte und neu gebaute App verwendet jetzt auch für YouTube `extractPosts`: Der Kanal liefert echte Titel und Vorschaubilder, ein gezielter Abruf des ausgewählten Videos ergänzt vorhandenen Text, Bild und absolute Veröffentlichungszeit. Die native Karte zeigt diese Felder; „Mehr anzeigen“/„Weniger anzeigen“ funktionieren. Der Begriff „Gefundenes Video“ bleibt erhalten, weil das Datum eines einzelnen angereicherten Kandidaten keine vollständige Kanalchronologie belegt.

TikTok liefert auch in diesem SDK weiterhin keine Posts. CloutDock behandelt einen solchen Befund nun als `latest_post_unavailable` und erhält Cache und letzten erfolgreichen Zeitpunkt. Die native Fehleranzeige und der Profil-Link wurden geprüft. Der schreibgeschützte Datenbankvergleich nach Abschluss des Starts/YouTube-Abrufs und nach dem TikTok-Versuch zeigt exakt unveränderte Tabellen und Cachezeiten. Eine erfolgreiche Reparatur des TikTok-Zugriffs wird nicht behauptet.

275 Node-Tests und 162 Swift-Tests bestanden; die anschließenden 15 UI-/Lokalisierungschecks ebenfalls. Nachweise: [SDK-Captures](../evidence/fetchary-3.2.0-social-2026-12-07.json), [native Oberfläche, Cache-Erhalt und Bundle-Abgleich](../evidence/fetchary-3.2.0-native-2026-12-07.json). Die aktualisierte App bleibt mit der YouTube-Ansicht geöffnet.
