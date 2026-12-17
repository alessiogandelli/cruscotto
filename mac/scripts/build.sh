#!/bin/zsh
# Build Cruscotto.app from the Swift package.
# Usage: build.sh [universal]
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$MAC_DIR"

VERSION="$(tr -d '[:space:]' < VERSION)"
MODE="${1:-${ARCH_MODE:-native}}"

if [[ "$MODE" == "universal" ]]; then
  swift build -c release --arch arm64 --arch x86_64 >&2
else
  swift build -c release >&2
fi

BIN_DIR="$(swift build -c release --show-bin-path)"
APP_DIR="$MAC_DIR/dist/Cruscotto.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/Cruscotto" "$APP_DIR/Contents/MacOS/Cruscotto"
cp "$MAC_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
if [[ -f "$MAC_DIR/Resources/AppIcon.icns" ]]; then
  cp "$MAC_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP_DIR/Contents/Info.plist"
plutil -lint "$APP_DIR/Contents/Info.plist" >/dev/null

# Ad-hoc signature: enough to run locally and on another Mac after clearing
# the quarantine attribute.
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "$APP_DIR"
