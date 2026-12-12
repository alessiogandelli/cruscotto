#!/bin/zsh
# Publish a versioned build of the native app for the MacBook client.
#
# Usage: release.sh [--notes "text"] [--github] [--force]
#
#   --notes   release notes written into latest.json
#   --github  also publish a GitHub release (needs CRUSCOTTO_GITHUB_REPO)
#   --force   overwrite an existing zip for the current VERSION
#
# Walkthrough: bump mac/VERSION, run release.sh, then on the MacBook run
# `client.sh update`. Personal URLs come from ../.env, which is git-ignored.
set -euo pipefail

MAC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_DIR="$(dirname "$MAC_DIR")"
cd "$MAC_DIR"

VERSION="$(tr -d '[:space:]' < VERSION)"
RELEASE_DIR="$MAC_DIR/dist/release"
ZIP_NAME="Cruscotto-$VERSION.zip"
ZIP="$RELEASE_DIR/$ZIP_NAME"

NOTES=""
GITHUB=0
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --notes) NOTES="${2:-}"; shift 2 ;;
    --github) GITHUB=1; shift ;;
    --force) FORCE=1; shift ;;
    *) print -u2 -- "Unknown argument: $1"; exit 1 ;;
  esac
done

if [[ -f "$ZIP" && "$FORCE" != "1" ]]; then
  print -u2 -- "Release $VERSION already exists: $ZIP"
  print -u2 -- "Bump mac/VERSION or pass --force."
  exit 1
fi

if [[ -f "$PROJECT_DIR/.env" ]]; then
  set -a
  source "$PROJECT_DIR/.env"
  set +a
fi

./scripts/build.sh >/dev/null

mkdir -p "$RELEASE_DIR"
rm -f "$ZIP"
ditto -c -k --keepParent "$MAC_DIR/dist/Cruscotto.app" "$ZIP"

SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
SIZE="$(stat -f%z "$ZIP")"

json_escape() {
  print -rn -- "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

cat > "$RELEASE_DIR/latest.json" <<JSON
{
  "version": "$VERSION",
  "min_macos": "14.0",
  "sha256": "$SHA",
  "size": $SIZE,
  "url": "download/$ZIP_NAME",
  "server_url": "$(json_escape "${CRUSCOTTO_SERVER_URL:-}")",
  "notes": "$(json_escape "$NOTES")",
  "released": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
JSON

# The client script travels with the release, so a new Mac needs one file.
cp "$MAC_DIR/scripts/client.sh" "$RELEASE_DIR/client.sh"

print -- "release $VERSION"
print -- "  zip    $ZIP"
print -- "  sha256 $SHA"
print -- "  size   $SIZE bytes"
print -- "  latest $RELEASE_DIR/latest.json"

if [[ "$GITHUB" == "1" ]]; then
  REPO="${CRUSCOTTO_GITHUB_REPO:-}"
  if [[ -z "$REPO" ]]; then
    print -u2 -- "--github needs CRUSCOTTO_GITHUB_REPO in .env"
    exit 1
  fi
  if gh release view "v$VERSION" --repo "$REPO" >/dev/null 2>&1; then
    print -- "  github release v$VERSION already exists"
  else
    gh release create "v$VERSION" "$ZIP" --repo "$REPO" \
      --title "Cruscotto $VERSION" --notes "${NOTES:-Cruscotto $VERSION}"
    print -- "  github release v$VERSION published"
  fi
fi
