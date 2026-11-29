# Quellen und Integrationsgrundlage

Prüfdatum: 29. November 2026.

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
- [NSDockTile](https://developer.apple.com/documentation/appkit/nsdocktile): Dock-Badge und App-Symbol.
- [badgeLabel](https://developer.apple.com/documentation/appkit/nsdocktile/badgelabel): kurze benutzerdefinierte Zeichenfolge am Dock-Symbol.

## Runtime

- [Node.js 26.13.1, offizielles Release vom 11. November 2026](https://nodejs.org/en/blog/release/v26.13.1/)
- [Offizielles Downloadverzeichnis](https://nodejs.org/dist/v26.13.1/)

Die in `scripts/prepare-runtime.sh` hinterlegten SHA-256-Werte stammen aus der offiziellen Release-Seite:

| Archiv | SHA-256 |
| --- | --- |
| `node-v26.13.1-darwin-arm64.tar.gz` | `aec2514ea1ceb2ba52455e9ec65986f6749a06dd759e5db2a72e6889668c9735` |
| `node-v26.13.1-darwin-x64.tar.gz` | `82bb96078a24ca50b9c9a38f2379e6be6d87171fcd400fc14c8934b3bce96e2f` |
