#!/bin/zsh
# Remove the app and both LaunchAgents from this Mac. Logs are kept unless
# --purge is passed.
set -euo pipefail

UID_NUM="$(id -u)"
LA_DIR="$HOME/Library/LaunchAgents"
APP_DST="$HOME/Applications/Cruscotto.app"
LOG_DIR="$HOME/Library/Logs/Cruscotto"

launchctl bootout "gui/$UID_NUM/com.cruscotto.menubar" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/com.cruscotto.server" 2>/dev/null || true
pkill -f "Cruscotto.app/Contents/MacOS/Cruscotto" 2>/dev/null || true

rm -f "$LA_DIR/com.cruscotto.menubar.plist" "$LA_DIR/com.cruscotto.server.plist"
rm -rf "$APP_DST"
defaults delete com.cruscotto.app serverURL 2>/dev/null || true

if [[ "${1:-}" == "--purge" ]]; then
  rm -rf "$LOG_DIR"
fi

echo "Cruscotto removed. Project files under the repository are untouched."
