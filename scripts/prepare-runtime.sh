#!/bin/bash
# Download the official, portable Node distribution. Homebrew's node may depend
# on machine-specific dylibs, so it must not be copied into a distributable app.
set -euo pipefail

CLOUTDOCK_PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLOUTDOCK_NODE_VERSION="26.13.1"

if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' 'Dieser Build benötigt macOS 14 oder neuer.' >&2
  exit 1
fi

case "$(uname -m)" in
  arm64)
    CLOUTDOCK_NODE_ARCH="arm64"
    CLOUTDOCK_NODE_SHA="aec2514ea1ceb2ba52455e9ec65986f6749a06dd759e5db2a72e6889668c9735"
    ;;
  x86_64)
    CLOUTDOCK_NODE_ARCH="x64"
    CLOUTDOCK_NODE_SHA="82bb96078a24ca50b9c9a38f2379e6be6d87171fcd400fc14c8934b3bce96e2f"
    ;;
  *) printf '%s\n' 'Nicht unterstützte Mac-Architektur.' >&2; exit 1 ;;
esac

CLOUTDOCK_ARCHIVE_NAME="node-v${CLOUTDOCK_NODE_VERSION}-darwin-${CLOUTDOCK_NODE_ARCH}.tar.gz"
CLOUTDOCK_RUNTIME_DIR="$CLOUTDOCK_PROJECT_DIR/.cache/node-v${CLOUTDOCK_NODE_VERSION}-darwin-${CLOUTDOCK_NODE_ARCH}"
CLOUTDOCK_ARCHIVE_PATH="$CLOUTDOCK_PROJECT_DIR/.cache/$CLOUTDOCK_ARCHIVE_NAME"
mkdir -p "$CLOUTDOCK_PROJECT_DIR/.cache"

fg_verify_archive() {
  [[ -f "$CLOUTDOCK_ARCHIVE_PATH" ]] || return 1
  local fg_actual_sha
  fg_actual_sha="$(/usr/bin/shasum -a 256 "$CLOUTDOCK_ARCHIVE_PATH")"
  [[ "${fg_actual_sha%% *}" == "$CLOUTDOCK_NODE_SHA" ]]
}

if ! fg_verify_archive; then
  printf '%s\n' "Lade Node.js $CLOUTDOCK_NODE_VERSION ($CLOUTDOCK_NODE_ARCH) …" >&2
  /usr/bin/curl --fail --location --proto '=https' --proto-redir '=https' \
    --retry 2 --connect-timeout 20 --max-time 600 \
    "https://nodejs.org/dist/v${CLOUTDOCK_NODE_VERSION}/$CLOUTDOCK_ARCHIVE_NAME" \
    --output "$CLOUTDOCK_ARCHIVE_PATH.download"
  mv "$CLOUTDOCK_ARCHIVE_PATH.download" "$CLOUTDOCK_ARCHIVE_PATH"
fi

if ! fg_verify_archive; then
  printf '%s\n' 'SHA-256 des Node-Downloads stimmt nicht. Build abgebrochen.' >&2
  exit 1
fi

# Re-extract the verified archive, even if a previous local copy was modified.
/usr/bin/tar -xzf "$CLOUTDOCK_ARCHIVE_PATH" -C "$CLOUTDOCK_PROJECT_DIR/.cache"
if [[ "$("$CLOUTDOCK_RUNTIME_DIR/bin/node" --version)" != "v$CLOUTDOCK_NODE_VERSION" ]]; then
  printf '%s\n' 'Die gebündelte Node-Version ist ungültig.' >&2
  exit 1
fi
printf '%s\n' "$CLOUTDOCK_RUNTIME_DIR"
