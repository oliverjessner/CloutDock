#!/usr/bin/env bash
set -euo pipefail
CLOUTDOCK_PUBLISH_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
exec node "$CLOUTDOCK_PUBLISH_ROOT/scripts/publish.cjs" "$@"
