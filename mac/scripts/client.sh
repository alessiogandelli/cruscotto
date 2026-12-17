#!/bin/zsh
# Install or update the Cruscotto client on a Mac that talks to the mini.
#
#   client.sh install <server-url>   first install: app, server address, login item
#   client.sh update  [server-url]   update only if a newer build is published
#   client.sh version                print the installed version
#
# The mini publishes this script and the builds under <server-url>/download/.
# Personal addresses are passed on the command line, never stored in this file.
set -euo pipefail

BUNDLE_ID="com.cruscotto.app"
MIN_MACOS="14.0"
APP_BIN_REL="Contents/MacOS/Cruscotto"
APP_DST="$HOME/Applications/Cruscotto.app"
BACKUP="$HOME/Applications/.Cruscotto.app.bak"
LOGIN_PLIST="$HOME/Library/LaunchAgents/com.cruscotto.menubar.plist"

TMP_DIR=""
cleanup() { [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"; }
trap cleanup EXIT

die() { print -u2 -- "error: $*"; exit 1; }
say() { print -- "$*"; }

usage() {
  cat <<'TEXT'
usage:
  client.sh install <server-url>   first install
  client.sh update  [server-url]   update if newer
  client.sh version                print the installed version

<server-url> is the address published by tailscale serve on the mini,
for example https://your-mac.your-tailnet.ts.net:8443
TEXT
}

need_macos() {
  local current
  current="$(sw_vers -productVersion)"
  autoload -Uz is-at-least
  is-at-least "$MIN_MACOS" "$current" ||
    die "macOS $MIN_MACOS or newer is required (this Mac runs $current)"
}

normalize_url() {
  local url="${1%/}"
  [[ "$url" == http://* || "$url" == https://* ]] ||
    die "server URL must start with http:// or https://"
  print -r -- "$url"
}

installed_version() {
  local plist="$APP_DST/Contents/Info.plist"
  [[ -f "$plist" ]] || return 0
  plutil -extract CFBundleShortVersionString raw -o - "$plist" 2>/dev/null || true
}

json_value() {  # json_value <file> <key>
  plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}

download_latest() {  # sets LATEST, VERSION, SHA, SIZE, ZIP_URL
  local base="$1"
  LATEST="$TMP_DIR/latest.json"
  curl -fsS --max-time 20 "$base/download/latest.json" -o "$LATEST" ||
    die "cannot reach $base/download/latest.json"
  VERSION="$(json_value "$LATEST" version)"
  SHA="$(json_value "$LATEST" sha256)"
  SIZE="$(json_value "$LATEST" size)"
  local rel
  rel="$(json_value "$LATEST" url)"
  [[ -n "$VERSION" && -n "$SHA" ]] || die "latest.json is incomplete"
  ZIP_URL="$base/${rel:-download/Cruscotto-$VERSION.zip}"
}

verify_zip() {  # verify_zip <path>
  local zip="$1"
  print -rn -- "$SHA  $zip" | shasum -a 256 -c - >/dev/null 2>&1 ||
    die "checksum mismatch for $zip"
  [[ -z "$SIZE" || "$(stat -f%z "$zip")" == "$SIZE" ]] ||
    die "size mismatch for $zip"
}

stage_app() {  # stage_app <zip>; sets STAGED
  local zip="$1"
  ditto -x -k "$zip" "$TMP_DIR/unpacked" ||
    die "cannot extract $zip"
  STAGED="$TMP_DIR/unpacked/Cruscotto.app"
  [[ -x "$STAGED/$APP_BIN_REL" ]] ||
    die "the archive does not contain Cruscotto.app"
  local staged_version
  staged_version="$(plutil -extract CFBundleShortVersionString raw -o - "$STAGED/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$staged_version" == "$VERSION" ]] ||
    die "archive version $staged_version does not match latest.json ($VERSION)"
  codesign --verify --deep --strict "$STAGED" >/dev/null 2>&1 ||
    die "the downloaded app has an invalid signature"
}

install_app() {  # install_app <server-url>
  local base="$1"
  mkdir -p "$HOME/Applications" "$(dirname "$LOGIN_PLIST")"

  pkill -f "$APP_DST/$APP_BIN_REL" 2>/dev/null || true
  sleep 0.4

  rm -rf "$BACKUP"
  if [[ -d "$APP_DST" ]]; then
    mv "$APP_DST" "$BACKUP"
  fi
  if ! ditto "$STAGED" "$APP_DST"; then
    rm -rf "$APP_DST"
    [[ -d "$BACKUP" ]] && mv "$BACKUP" "$APP_DST"
    die "cannot write $APP_DST; the previous app was restored"
  fi
  xattr -dr com.apple.quarantine "$APP_DST" 2>/dev/null || true

  defaults write "$BUNDLE_ID" serverURL "$base"

  cat > "$LOGIN_PLIST" <<PLIST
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
  plutil -lint "$LOGIN_PLIST" >/dev/null

  launchctl bootout "gui/$(id -u)/com.cruscotto.menubar" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$LOGIN_PLIST" 2>/dev/null || true

  rm -rf "$BACKUP"
  open -g "$APP_DST"
}

cmd_install() {
  local base
  base="$(normalize_url "${1:-}")"
  need_macos
  TMP_DIR="$(mktemp -d)"
  download_latest "$base"
  say "installing Cruscotto $VERSION from $base"
  local zip="$TMP_DIR/app.zip"
  curl -fsS --max-time 120 "$ZIP_URL" -o "$zip" || die "cannot download $ZIP_URL"
  verify_zip "$zip"
  stage_app "$zip"
  install_app "$base"
  say "installed $APP_DST (version $VERSION, server $base)"
  say "menu bar item started; open the dashboard from its menu"
}

cmd_update() {
  local base="${1:-}"
  if [[ -z "$base" ]]; then
    base="$(defaults read "$BUNDLE_ID" serverURL 2>/dev/null || true)"
  fi
  [[ -n "$base" ]] ||
    die "no server configured; pass the URL or install first"
  base="$(normalize_url "$base")"
  need_macos

  local current
  current="$(installed_version)"
  TMP_DIR="$(mktemp -d)"
  download_latest "$base"

  if [[ -n "$current" ]]; then
    autoload -Uz is-at-least
    if [[ "$current" == "$VERSION" ]] || ! is-at-least "$current" "$VERSION"; then
      say "already up to date (installed $current, published $VERSION)"
      return 0
    fi
    say "updating $current -> $VERSION"
  else
    say "updating (no app installed) -> $VERSION"
  fi

  local zip="$TMP_DIR/app.zip"
  curl -fsS --max-time 120 "$ZIP_URL" -o "$zip" || die "cannot download $ZIP_URL"
  verify_zip "$zip"
  stage_app "$zip"
  install_app "$base"
  say "updated to $VERSION"
}

case "${1:-}" in
  install) shift; [[ $# -eq 1 ]] || { usage; exit 1 }; cmd_install "$1" ;;
  update) shift; [[ $# -le 1 ]] || { usage; exit 1 }; cmd_update "${1:-}" ;;
  version) installed_version ;;
  ""|-h|--help) usage ;;
  *) usage; exit 1 ;;
esac
