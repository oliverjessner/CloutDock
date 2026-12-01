#!/bin/bash
# Build a local .app for the current Mac architecture. No account credentials,
# service tokens or developer signing identities are required for a local build.
set -euo pipefail

CLOUTDOCK_PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'Die native App muss auf einem Mac gebaut werden.' >&2
  exit 1
fi
if ! /usr/bin/xcrun --find swift >/dev/null 2>&1; then
  printf '%s\n' 'Bitte zuerst die Xcode Command Line Tools installieren: xcode-select --install' >&2
  exit 1
fi
CLOUTDOCK_MAC_MAJOR="$(/usr/bin/sw_vers -productVersion)"
CLOUTDOCK_MAC_MAJOR="${CLOUTDOCK_MAC_MAJOR%%.*}"
if [[ "$CLOUTDOCK_MAC_MAJOR" -lt 14 ]]; then
  printf '%s\n' 'CloutDock benötigt macOS 14 oder neuer.' >&2
  exit 1
fi

CLOUTDOCK_RUNTIME_DIR="$(/bin/bash "$CLOUTDOCK_PROJECT_DIR/scripts/prepare-runtime.sh")"
export PATH="$CLOUTDOCK_RUNTIME_DIR/bin:$PATH"
CLOUTDOCK_NODE="$CLOUTDOCK_RUNTIME_DIR/bin/node"
CLOUTDOCK_NPM="$CLOUTDOCK_RUNTIME_DIR/lib/node_modules/npm/bin/npm-cli.js"
unset NODE_OPTIONS NODE_PATH NODE_EXTRA_CA_CERTS NODE_TLS_REJECT_UNAUTHORIZED
# Remove every inherited Puppeteer override, including variables added upstream.
for CLOUTDOCK_ENV_KEY in $(compgen -e); do
  case "$CLOUTDOCK_ENV_KEY" in PUPPETEER_*) unset "$CLOUTDOCK_ENV_KEY" ;; esac
done
unset PUPPETEER_SKIP_DOWNLOAD PUPPETEER_CHROME_SKIP_DOWNLOAD PUPPETEER_SKIP_CHROME_DOWNLOAD
unset PUPPETEER_CHROME_DOWNLOAD_BASE_URL

# Only stamp the staged app. Building must not mutate tracked source metadata.
CLOUTDOCK_VERSION="$("$CLOUTDOCK_NODE" -e '
  const fs = require("node:fs");
  const version = JSON.parse(fs.readFileSync(process.argv[1], "utf8")).version;
  if (typeof version !== "string" || !/^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/.test(version)) {
    process.stderr.write("package.json needs a stable numeric X.Y.Z version.\n");
    process.exit(1);
  }
  process.stdout.write(version);
' "$CLOUTDOCK_PROJECT_DIR/package.json")"

printf '%s\n' 'Installiere Fetchary und den zugehörigen Browser …'
# Fetchary's install script downloads Chrome for Testing once during the build.
# Its cache is package-local and is copied into the app below.
if [[ -f "$CLOUTDOCK_PROJECT_DIR/engine/package-lock.json" ]]; then
  "$CLOUTDOCK_NODE" "$CLOUTDOCK_NPM" ci --prefix "$CLOUTDOCK_PROJECT_DIR/engine" --omit=dev --ignore-scripts=false --no-audit --no-fund
else
  "$CLOUTDOCK_NODE" "$CLOUTDOCK_NPM" install --prefix "$CLOUTDOCK_PROJECT_DIR/engine" --omit=dev --ignore-scripts=false --no-audit --no-fund
fi
"$CLOUTDOCK_NODE" "$CLOUTDOCK_PROJECT_DIR/scripts/verify-engine.cjs" "$CLOUTDOCK_PROJECT_DIR/engine"

printf '%s\n' 'Prüfe den Worker …'
"$CLOUTDOCK_NODE" --test "$CLOUTDOCK_PROJECT_DIR"/engine/test/*.test.cjs

printf '%s\n' 'Kompiliere die macOS-Oberfläche …'
/usr/bin/xcrun swift build --package-path "$CLOUTDOCK_PROJECT_DIR" --configuration release
CLOUTDOCK_BINARY_DIR="$(/usr/bin/xcrun swift build --package-path "$CLOUTDOCK_PROJECT_DIR" --configuration release --show-bin-path)"
CLOUTDOCK_OUTPUT_DIR="$CLOUTDOCK_PROJECT_DIR/dist"
mkdir -p "$CLOUTDOCK_OUTPUT_DIR"
CLOUTDOCK_STAGE_DIR="$(mktemp -d "$CLOUTDOCK_OUTPUT_DIR/.cloutdock-build.XXXXXX")"
trap 'rm -rf "$CLOUTDOCK_STAGE_DIR"' EXIT
CLOUTDOCK_APP="$CLOUTDOCK_STAGE_DIR/CloutDock.app"
mkdir -p "$CLOUTDOCK_APP/Contents/MacOS/runtime" "$CLOUTDOCK_APP/Contents/Resources/engine"
cp "$CLOUTDOCK_BINARY_DIR/CloutDock" "$CLOUTDOCK_APP/Contents/MacOS/CloutDock"
# SwiftPM's generated Bundle.module locates this bundle in Contents/Resources.
CLOUTDOCK_BRAND_BUNDLE="$CLOUTDOCK_BINARY_DIR/CloutDock_CloutDock.bundle"
CLOUTDOCK_BRAND_ASSETS="$CLOUTDOCK_BRAND_BUNDLE/Contents/Resources/BrandAssets"
if [[ ! -d "$CLOUTDOCK_BRAND_ASSETS" ]]; then
  printf '%s\n' 'Die lokalen Plattformlogos fehlen im SwiftPM-Build.' >&2
  exit 1
fi
for CLOUTDOCK_PLATFORM in instagram tiktok linkedin youtube x threads twitch github telegram; do
  if [[ ! -s "$CLOUTDOCK_BRAND_ASSETS/$CLOUTDOCK_PLATFORM.pdf" ]]; then
    printf '%s\n' "Das Plattformlogo fehlt: $CLOUTDOCK_PLATFORM" >&2
    exit 1
  fi
done
for CLOUTDOCK_LANGUAGE in de en es; do
  if [[ ! -s "$CLOUTDOCK_BRAND_BUNDLE/Contents/Resources/$CLOUTDOCK_LANGUAGE.lproj/Localizable.strings" ]]; then
    printf '%s\n' "Die Übersetzungen fehlen: $CLOUTDOCK_LANGUAGE" >&2
    exit 1
  fi
done
/usr/bin/ditto "$CLOUTDOCK_BRAND_BUNDLE" "$CLOUTDOCK_APP/Contents/Resources/CloutDock_CloutDock.bundle"
cp "$CLOUTDOCK_RUNTIME_DIR/bin/node" "$CLOUTDOCK_APP/Contents/MacOS/runtime/node"
cp "$CLOUTDOCK_PROJECT_DIR/Resources/Info.plist" "$CLOUTDOCK_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CLOUTDOCK_VERSION" "$CLOUTDOCK_APP/Contents/Info.plist"
cp "$CLOUTDOCK_PROJECT_DIR/LICENSE" "$CLOUTDOCK_APP/Contents/Resources/LICENSE"
cp "$CLOUTDOCK_RUNTIME_DIR/LICENSE" "$CLOUTDOCK_APP/Contents/Resources/NODE-LICENSE"
cp "$CLOUTDOCK_PROJECT_DIR/engine/package.json" "$CLOUTDOCK_APP/Contents/Resources/engine/package.json"
cp "$CLOUTDOCK_PROJECT_DIR"/engine/*.cjs "$CLOUTDOCK_APP/Contents/Resources/engine/"
if [[ -f "$CLOUTDOCK_PROJECT_DIR/engine/package-lock.json" ]]; then
  cp "$CLOUTDOCK_PROJECT_DIR/engine/package-lock.json" "$CLOUTDOCK_APP/Contents/Resources/engine/package-lock.json"
fi
if [[ -d "$CLOUTDOCK_PROJECT_DIR/engine/lib" ]]; then
  /usr/bin/ditto "$CLOUTDOCK_PROJECT_DIR/engine/lib" "$CLOUTDOCK_APP/Contents/Resources/engine/lib"
fi
/usr/bin/ditto "$CLOUTDOCK_PROJECT_DIR/engine/node_modules" "$CLOUTDOCK_APP/Contents/Resources/engine/node_modules"
"$CLOUTDOCK_NODE" "$CLOUTDOCK_PROJECT_DIR/scripts/verify-engine.cjs" "$CLOUTDOCK_APP/Contents/Resources/engine"

# Generate the app icon using AppKit; no design tools or raster dependencies.
/usr/bin/xcrun swift "$CLOUTDOCK_PROJECT_DIR/scripts/make-icon.swift" "$CLOUTDOCK_STAGE_DIR/AppIcon.iconset"
/usr/bin/iconutil --convert icns "$CLOUTDOCK_STAGE_DIR/AppIcon.iconset" --output "$CLOUTDOCK_APP/Contents/Resources/AppIcon.icns"

# Keep upstream Chrome signatures intact. Local ad-hoc signatures are for the
# wrapper and embedded node only; public distribution needs a separate release
# signing/notarization pass with an appropriate Developer ID.
/usr/bin/codesign --force --sign - "$CLOUTDOCK_APP/Contents/MacOS/runtime/node"
/usr/bin/codesign --force --sign - "$CLOUTDOCK_APP"
/usr/bin/codesign --verify "$CLOUTDOCK_APP"

CLOUTDOCK_FINAL_APP="$CLOUTDOCK_OUTPUT_DIR/CloutDock.app"
if [[ -e "$CLOUTDOCK_FINAL_APP" ]]; then
  printf '%s\n' "Eine frühere App bleibt als CloutDock.previous.app erhalten."
  if [[ -e "$CLOUTDOCK_OUTPUT_DIR/CloutDock.previous.app" ]]; then
    CLOUTDOCK_BACKUP_NAME="CloutDock.previous.$(date +%Y%m%d-%H%M%S).app"
  else
    CLOUTDOCK_BACKUP_NAME="CloutDock.previous.app"
  fi
  mv "$CLOUTDOCK_FINAL_APP" "$CLOUTDOCK_OUTPUT_DIR/$CLOUTDOCK_BACKUP_NAME"
fi
mv "$CLOUTDOCK_APP" "$CLOUTDOCK_FINAL_APP"
printf '\n%s\n' "Fertig: $CLOUTDOCK_FINAL_APP"
printf '%s\n' 'Öffne die App im Finder. Für die Nutzung sind keine Terminal-Befehle nötig.'
