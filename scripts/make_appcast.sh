#!/bin/bash
# Write appcast.xml, the update feed of the Mac app (SUFeedURL), for the DMG of
# the current VERSION. Attach it to every GitHub release marked as latest.
#
#   scripts/make_appcast.sh <EdDSA key file>
set -euo pipefail

KEY="${1:?usage: make_appcast.sh <EdDSA key file>}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION=$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")
NAME="OpenSidePad-$VERSION-mac-universal"
RELEASES="https://github.com/wanggc1724-spec/opensidepad/releases"

INPUT=$(mktemp -d)
trap 'rm -rf "$INPUT"' EXIT
cp "$ROOT_DIR/$NAME.dmg" "$INPUT/"
"$ROOT_DIR/scripts/changelog_html.py" "$VERSION" < "$ROOT_DIR/CHANGELOG.md" > "$INPUT/$NAME.html"
"$ROOT_DIR/MacHost/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
  --ed-key-file "$KEY" --embed-release-notes \
  --download-url-prefix "$RELEASES/download/v$VERSION/" --link "$RELEASES" \
  -o "$ROOT_DIR/appcast.xml" "$INPUT"
