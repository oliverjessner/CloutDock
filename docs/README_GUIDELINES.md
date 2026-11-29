# Task: Standardize the README.md

Überarbeite die `README.md` dieses Repositories nach einem einheitlichen, produktorientierten Standard für alle Anwendungen von Oliver Jessner.

Das README soll wie eine hochwertige Produktseite funktionieren: klar, visuell, kompakt und für Endnutzer geschrieben.

**WICHTIG: Keine Entwicklerdokumentation im README.** Keine Architektur, Build-Anleitungen, Tests, Dependencies, Toolchains, Entwicklungsumgebungen oder internen Implementierungsdetails.

Die README-Sprache ist Englisch.

## 1. Repository analysieren

Untersuche vor der Überarbeitung:

- Aktuelle README und vorhandene Produktdokumentation.
- Offiziellen App-Namen und zugehöriges Emoji.
- Vorhandene Logos und Icons.
- Screenshots und ihre tatsächlichen Inhalte.
- Tatsächlich verfügbare Funktionen.
- Installationsmöglichkeiten (Download, Homebrew, npm usw.).
- Vorhandene CLI- und MCP-Funktionen.
- Kompatibilitätslisten und andere relevante Benutzerdokumentationen.
- GitHub-Actions-Workflows.
- Changelog und Lizenz.

Verwende ausschließlich Funktionen und Installationsmöglichkeiten, die tatsächlich existieren.

Keine erfundenen Features, Screenshots, Kommandos oder Links.

## 2. Verbindliche README-Struktur

Halte die folgende Reihenfolge exakt ein.

### A. Logo

Beginne mit dem offiziellen Logo der Anwendung.

- Verwende ein vorhandenes Logo oder App-Icon aus dem Repository.
- Bevorzuge das eigentliche Markenlogo gegenüber generischen Platzhaltern.
- Zentriere es.
- Verwende eine angemessene Größe, ungefähr 96 bis 128 Pixel.
- Erstelle keine neuen Logos.
- Falls kein geeignetes Logo existiert, überspringe es und erwähne das im Abschlussbericht.

### B. App-Name und Emoji

Direkt unter dem Logo steht der App-Name als H1.

Beispiele:

- `# BulkPixel 🖼️`
- `# NO BULLSHIT RSS 💩`
- `# PineFetch 🍍`
- `# Pitchary 🎯`

Behalte vorhandene Marken-Emojis bei. Verwende ansonsten ein passendes einzelnes Emoji.

### C. GitHub-Badges

Direkt unter dem Namen stehen die beiden Badges:

**Dependabot Updates**

`[![Dependabot Updates](https://github.com/OWNER/REPO/actions/workflows/dependabot/dependabot-updates/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/dependabot/dependabot-updates)`

**CI**

`[![CI](https://github.com/OWNER/REPO/actions/workflows/WORKFLOW.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/WORKFLOW.yml)`

Ersetze OWNER, REPO und WORKFLOW durch die tatsächlichen Werte.

- Beide Badges sollen nebeneinander in einer Zeile erscheinen.
- Ermittle den wirklichen CI-Workflow, beispielsweise `quality.yml` oder `ci.yml`.
- Zeige nur Badges für tatsächlich vorhandene beziehungsweise aktivierte Workflows.
- Keine kaputten Badges.
- Keine neuen Workflows nur für die README erstellen.

### D. Produktbeschreibung

Schreibe genau drei kurze, vollständige englische Sätze auf drei Zeilen.

Diese beantworten:

1. Was ist die Anwendung?
2. Welches Problem löst sie?
3. Was ist ihr wichtigster Vorteil?

Keine Bulletpoints und keine technischen Implementierungsdetails.

Schreibe natürlich und verständlich, ohne Marketingfloskeln.

### E. Hauptscreenshot

Zeige unmittelbar danach den ersten großen Screenshot der Hauptansicht.

- Verwende einen bereits vorhandenen Screenshot.
- Wähle die primäre Benutzeroberfläche, nicht irgendeine Einstellungsseite.
- Bevorzuge das beste vorhandene Bildformat, beispielsweise WebP.
- Verwende einen aussagekräftigen Alt-Text.
- Keine Screenshot-Galerie an dieser Stelle.
- Falls keine Screenshots existieren, diesen Teil weglassen.

### F. Erklärender Absatz

Nach dem Hauptscreenshot folgt ein kurzer Fließtext von ungefähr zwei bis vier Sätzen.

Erkläre den typischen Workflow und welchen konkreten Nutzen die Anwendung bietet.

Keine Wiederholung der drei Einführungssätze.

### G. What it does

Verwende die Headline:

`## What it does`

Darunter eine kompakte Bulletpoint-Liste mit den wichtigsten tatsächlichen Funktionen.

Beispiel für PineFetch:

- Download videos from YouTube, TikTok and other supported platforms.
- Extract captions and transcriptions.
- Analyze video content using OCR.
- Import and process multiple links.

Passe die Liste vollständig an die jeweilige Anwendung an.

Keine technischen oder internen Funktionen nennen, die für Endnutzer keine direkte Bedeutung haben.

### H. Compatibility

Falls eine vorhandene Kompatibilitätsliste existiert, verlinke sie nach den Bulletpoints.

Beispiel:

`See the [video and caption compatibility list](docs/COMPATIBILITY.md) for accepted links and caption behavior.`

Andere Anwendungen können beispielsweise eine Format-Kompatibilitätsliste besitzen.

- Keine eigene Compatibility-Headline erforderlich.
- Verwende den tatsächlichen Dokumentationspfad.
- Achte auf Groß- und Kleinschreibung.
- Fehlt eine passende Liste, diesen Teil vollständig weglassen.

### I. Install

Verwende die Headline:

`## Install`

Beschreibe ausschließlich die tatsächlich verfügbaren Installationsmöglichkeiten.

Mögliche Unterabschnitte:

`### Homebrew`

`### Download`

`### npm`

Regeln:

- Homebrew mit dem korrekten, kopierbaren Installationskommando.
- Download mit Link zum neuesten GitHub-Release.
- npm nur, wenn das Paket tatsächlich veröffentlicht und für Endnutzer vorgesehen ist.
- Unterstützte Betriebssysteme und wichtige Systemvoraussetzungen nennen.
- Falls notwendig, kurze Hinweise zum erstmaligen Start.
- Keine Installation aus dem Quellcode.
- Kein `git clone`, `npm ci`, `cargo build` oder Developer-Setup.
- Keine nicht verfügbaren Installationswege anführen.

### J. CLI (nur wenn vorhanden)

Falls die Anwendung tatsächlich eine nutzbare CLI anbietet, füge hinzu:

`## CLI`

Schreibe einen kurzen Satz, was sich über die Kommandozeile erledigen lässt.

Zeige ein realistisches, funktionierendes Beispielkommando in einem Shell-Codeblock.

Verlinke anschließend die vollständige CLI-Dokumentation:

`See the [CLI documentation](docs/CLI.md) for all commands and options.`

Prüfe den tatsächlichen Dateinamen und verwende dessen exakte Schreibweise, beispielsweise `docs/CLI.md` oder `docs/cli.md`.

Falls eine CLI existiert, aber keine Dokumentation, erstelle bei Bedarf eine kurze, rein benutzerorientierte CLI-Anleitung.

Falls keine CLI existiert, entfällt der gesamte Abschnitt.

### K. MCP (nur wenn vorhanden)

Falls die Anwendung einen funktionsfähigen MCP-Server beziehungsweise eine MCP-Integration anbietet, füge hinzu:

`## MCP`

Schreibe einen kurzen Satz, was die MCP-Integration ermöglicht.

Zeige ein minimales, funktionierendes Konfigurations- oder Nutzungsbeispiel.

Verlinke anschließend:

`See the [MCP documentation](docs/mcp.md) for setup and available tools.`

Verwende den tatsächlich vorhandenen Pfad. Falls notwendig, ergänze eine kurze benutzerorientierte Anleitung.

Falls kein MCP existiert, entfällt dieser Abschnitt vollständig.

### L. Library (nur wenn vorhanden)

Falls die Anwendung eine öffentlich nutzbare Library oder ein SDK anbietet, füge hinzu:

`## Library`

Schreibe einen kurzen Satz, was sich mit der Library in anderen Anwendungen umsetzen lässt.

Zeige ein minimales, funktionierendes Codebeispiel mit der tatsächlichen öffentlichen API.

Verlinke anschließend:

`See the [Library documentation](docs/library.md) for usage examples and the public API.`

Verwende den tatsächlich vorhandenen Pfad. Falls notwendig, ergänze eine kurze benutzerorientierte Anleitung.

Falls keine öffentlich nutzbare Library existiert, entfällt dieser Abschnitt vollständig.

### M. Feature-Abschnitte

Nach Install, CLI, MCP und LIB folgen die wichtigsten Produktfunktionen als eigene Abschnitte.

Beispiel:

`## Queue, history and batch imports`

Darunter:

- Ein bis zwei kurze Sätze zur Funktion.
- Ein passender vorhandener Screenshot.
- Anschließend der nächste Feature-Abschnitt.

Wiederhole dieses Muster für die wesentlichen Funktionen der jeweiligen App.

Regeln:

- Nutze aussagekräftige, konkrete Feature-Überschriften.
- Gruppiere zusammengehörige Funktionen sinnvoll.
- Bevorzuge kurze Absätze statt langer Beschreibungen.
- Jeder Screenshot muss wirklich zum beschriebenen Feature passen.
- Kein Screenshot darf nur zur Dekoration eingebaut werden.
- Vermeide doppelte Screenshots.
- Falls zu einem Feature kein Screenshot existiert, darf der Abschnitt ausschließlich Text enthalten.
- Vermeide technische Erklärungen.
- Behalte eine sinnvolle Reihenfolge entsprechend dem typischen Nutzerworkflow bei.
- Die Zahl der Feature-Abschnitte richtet sich nach dem tatsächlichen Funktionsumfang.

### N. Who it is for

Verwende die Headline:

`## Who it is for`

Darunter eine kompakte Liste konkreter Zielgruppen.

Beispiel:

- Bloggers and journalists preparing web images.
- Content creators managing large media collections.
- Professionals automating repetitive workflows.

Passe diese Zielgruppen an die tatsächliche Anwendung an.

Vermeide generische Formulierungen wie "Everyone who wants to be more productive".

### O. Changelog

**Dieser Abschnitt ist verpflichtend und steht unmittelbar vor License.**

Verwende exakt die Headline:

`## Changelog`

Darunter ausschließlich diesen kurzen Satz mit Link:

`See the [changelog](docs/changelog.md) for release notes and changes.`

Stelle sicher, dass `docs/changelog.md` existiert, und passe die Schreibweise gegebenenfalls an.

Keine Release-Historie und keine Versionslisten direkt in die README kopieren.

### P. License

Der letzte Abschnitt lautet:

`## License`

Darunter:

`MIT`

Prüfe vorher die tatsächliche Lizenz des Repositories. Falls keine MIT-Lizenz nachweisbar ist, behaupte sie nicht einfach und melde die Abweichung im Abschlussbericht. Ändere bestehende Lizenzbedingungen nicht eigenmächtig.

## 3. Redaktionelle Regeln

- Eine einzige H1 für den App-Namen, alle Hauptabschnitte mit H2.
- Englische Sprache im gesamten README.
- Produkt- und Nutzenorientierung statt Entwicklerperspektive.
- Kurze, klare Sätze.
- Sachlich, professionell, nicht werblich.
- Keine Emojis außer dem Emoji im App-Titel.
- Keine Tabellen außer wenn sie einen echten Mehrwert bieten.
- Keine Platzhalter.
- Keine toten Links.
- Keine Wiederholungen.
- Keine unnötigen Badges.
- Keine Roadmap.
- Keine Developer- oder Contributor-Anleitungen.
- Keine technischen Architekturdiagramme.
- Kein Abschnitt "Built with".
- Kein Abschnitt "Development".
- Kein Abschnitt "Testing".
- Kein Abschnitt "Build from source".

Das README soll vermitteln, dass es sich um eine fertige, nutzbare Anwendung handelt, nicht um die Dokumentation eines Entwicklungsprojekts.

## 4. Umsetzung und Qualitätssicherung

1. Prüfe den tatsächlichen Funktionsumfang anhand bestehender README, Dokumentation und gegebenenfalls Implementierung.
2. Überarbeite die bestehende `README.md` vollständig nach der vorgegebenen Struktur.
3. Übernimm vorhandene korrekte Informationen, aber entferne redundante oder entwicklerorientierte Inhalte aus dem README.
4. Verwende bestehende Bilder und Dokumentationsdateien. Verändere keine Produktfunktionen.
5. Prüfe sämtliche relativen Bild- und Dokumentationslinks.
6. Prüfe Installationskommandos und Release-Links.
7. Prüfe, ob die GitHub-Badges auf tatsächlich vorhandene Workflows zeigen.
8. Stelle sicher, dass der Changelog-Abschnitt unmittelbar vor der Lizenz steht.
9. Kontrolliere die finale Reihenfolge der Abschnitte.
10. Führe nur die notwendigen Dokumentationsänderungen durch und erstelle einen Commit mit einer aussagekräftigen Commit-Message.

Zum Abschluss eine kurze Zusammenfassung:

- Welche README-Abschnitte wurden erstellt oder angepasst?
- Welche optionalen Abschnitte wurden mangels Funktion weggelassen?
- Welche Screenshots und Dokumentationslinks wurden verwendet?
- Gibt es fehlende Logos, Workflows, Dokumentationsdateien oder Lizenzinformationen?

**Ziel:** Eine konsistente README-Familie über alle Anwendungen hinweg, mit identischer Struktur, aber individuellen Inhalten und Screenshots. Die README muss für normale Nutzer sofort verständlich sein.
