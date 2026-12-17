#!/bin/zsh
# Install Cruscotto on this Mac: app in ~/Applications, server and menu bar
# item as LaunchAgents. Run scripts/check.sh and log the change first when you
# are an agent following ~/AGENTS.md.
#
# Usage: install-mini.sh [--force]
#   --force  stop whatever is listening on 8766 (the old manual server)
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(dirname "$MAC_DIR")"
UID_NUM="$(id -u)"
APP_SRC="$MAC_DIR/dist/Cruscotto.app"
APP_DST="$HOME/Applications/Cruscotto.app"
LA_DIR="$HOME/Library/LaunchAgents"
LOG_DIR="$HOME/Library/Logs/Cruscotto"
PYTHON="$HOME/.local/bin/python3"

FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

if [[ ! -x "$PYTHON" ]]; then
  echo "python3 not found at $PYTHON. Install it with: uv python install 3.15 --default" >&2
  exit 1
fi

"$MAC_DIR/scripts/build.sh" >/dev/null

LISTENER="$(lsof -nP -iTCP:8766 -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
if [[ -n "$LISTENER" ]]; then
  echo "Port 8766 is already in use by PID $LISTENER:"
  ps -p "$LISTENER" -o command=
  if [[ "$FORCE" != "1" ]]; then
    echo "Stop that process, or re-run with --force." >&2
    exit 1
  fi
  kill "$LISTENER" 2>/dev/null || true
  sleep 1
fi

mkdir -p "$HOME/Applications" "$LA_DIR" "$LOG_DIR"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

cat > "$LA_DIR/com.cruscotto.server.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.cruscotto.server</string>
    <key>ProgramArguments</key>
    <array>
        <string>$PYTHON</string>
        <string>$PROJECT_DIR/server.py</string>
        <string>--host</string>
        <string>127.0.0.1</string>
        <string>--port</string>
        <string>8766</string>
        <string>--interval</string>
        <string>5</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$PROJECT_DIR</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>15</integer>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/server.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/server.err</string>
</dict>
</plist>
PLIST

cat > "$LA_DIR/com.cruscotto.menubar.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.cruscotto.menubar</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>$APP_DST</string>
        <string>--args</string>
        <string>--background</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
</dict>
</plist>
PLIST

plutil -lint "$LA_DIR/com.cruscotto.server.plist" >/dev/null
plutil -lint "$LA_DIR/com.cruscotto.menubar.plist" >/dev/null

# Restart the app and the service under launchd.
pkill -f "Cruscotto.app/Contents/MacOS/Cruscotto" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/com.cruscotto.server" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/com.cruscotto.menubar" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$LA_DIR/com.cruscotto.server.plist"
launchctl bootstrap "gui/$UID_NUM" "$LA_DIR/com.cruscotto.menubar.plist"

# This machine talks to its own loopback server.
defaults write com.cruscotto.app serverURL "http://127.0.0.1:8766"

sleep 3
if curl -fsS http://127.0.0.1:8766/api/info >/dev/null 2>&1; then
  echo "server ok on http://127.0.0.1:8766"
else
  echo "server not responding yet; see $LOG_DIR/server.err" >&2
fi
echo "app installed at $APP_DST"
