#!/bin/zsh
# Build and open the app for the live iteration loop.
# Usage: dev.sh [server-url]
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SERVER="${1:-${CRUSCOTTO_SERVER:-}}"

APP_DIR="$("$MAC_DIR/scripts/build.sh")"

pkill -f "Cruscotto.app/Contents/MacOS/Cruscotto" 2>/dev/null || true
sleep 0.3

ARGS=(--dashboard)
if [[ -n "$SERVER" ]]; then
  ARGS+=(--server "$SERVER")
fi

open -n "$APP_DIR" --args "${ARGS[@]}"
echo "opened $APP_DIR ${ARGS[*]}"
