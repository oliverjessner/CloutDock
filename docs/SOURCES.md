# Quellen und Integrationsgrundlage

Prüfdatum: 30. November 2026.

## Plattformlogos und Markenfarben

Alle neun Plattformlogos stammen aus den offiziellen Brand-Ressourcen. Primärquellen, Farben und Rechtehinweise stehen in den [Brand-Asset-Quellen](../Sources/CloutDock/BrandAssets/README.md); das [Manifest](../Sources/CloutDock/BrandAssets/source-manifest.json) enthält Downloadquellen, Herkunfts- und Bundle-Prüfsummen sowie dokumentierte Formatkonvertierungen. Keine nachgezeichneten Ersatzzeichen oder externen Logo-Abfragen zur Laufzeit.

Native PDFs und die SVGs der HTML-Vorschau sind im Repository enthalten. Instagrams offizieller Verlauf enthält bereits in der Originaldatei Rasterdaten; dessen Auflösung wird für die lokale Nutzung reduziert, die originalen Vektor-Clippingpfade bleiben erhalten. TikToks mehrfarbiges Zeichen, LinkedIns Blau, YouTubes aktuelles Rot, Twitchs Violett und Telegrams Verlauf bleiben erhalten; X, Threads und GitHub verwenden Schwarz/Weiß.

## Fetchary

Alle Fetchary-Verweise sind auf den tatsächlich gelesenen Stand fixiert.

- [Repository-Stand / Commit](https://github.com/oliverjessner/fetchary/commit/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8)
- [Paket und Node-Anforderung](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/package.json)
- [Library-API und Social-Result-Schema](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/docs/LIBRARY.md)
- [Unterstützte Plattformen und Grenzen](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/docs/SOCIAL_SUPPORT.md)
- [Typescript-Typdefinitionen](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/src/index.d.ts)
- [Fehlertypen](https://github.com/oliverjessner/fetchary/blob/98b7fbe04730d9f6c61d671cdcca8533d79d3ed8/src/errors.js)

Die App verwendet `extractSocialInsights`, `login` und `logout`. Follower werden aus `data.metrics.followers`, Abonnenten aus `data.metrics.subscribers` gelesen. Verfügbarkeit und Präzision werden nicht aus einer fehlenden Zahl abgeleitet, sondern aus den jeweiligen Status- und Quellenfeldern übernommen.

Die Fetchary-Dokumentation beschreibt überwiegend fixturegestützte Parserabdeckung, keine Garantie für Live-Zugriff. Sie nennt insbesondere Login-Hürden und unbekannte Genauigkeit bei einigen älteren Follower-Parsern. Telegram ist in der Supportmatrix mit noch ausstehender Testausführung dokumentiert.

## macOS

- [NSVisualEffectView](https://developer.apple.com/documentation/appkit/nsvisualeffectview): native Transparenz und Vibrancy.
- [Behind-window blending](https://developer.apple.com/documentation/appkit/nsvisualeffectview/blendingmode-swift.enum/behindwindow): Hintergrundunschärfe über Desktop und anderen Fenstern.
- [NSStatusItem](https://developer.apple.com/documentation/appkit/nsstatusitem): dauerhaftes Menüleistenelement mit Gesamtzahl.
- [NSPopover](https://developer.apple.com/documentation/appkit/nspopover): unter dem Status-Item verankerte Übersicht.
- [Accessory-Aktivierungsrichtlinie](https://developer.apple.com/documentation/appkit/nsapplication/activationpolicy-swift.enum/accessory): App ohne Dock-Symbol.

## Runtime

- [Node.js 26.13.1, offizielles Release vom 11. November 2026](https://nodejs.org/en/blog/release/v26.13.1/)
- [Offizielles Downloadverzeichnis](https://nodejs.org/dist/v26.13.1/)

Die in `scripts/prepare-runtime.sh` hinterlegten SHA-256-Werte stammen aus der offiziellen Release-Seite:

| Archiv | SHA-256 |
| --- | --- |
| `node-v26.13.1-darwin-arm64.tar.gz` | `aec2514ea1ceb2ba52455e9ec65986f6749a06dd759e5db2a72e6889668c9735` |
| `node-v26.13.1-darwin-x64.tar.gz` | `82bb96078a24ca50b9c9a38f2379e6be6d87171fcd400fc14c8934b3bce96e2f` |
