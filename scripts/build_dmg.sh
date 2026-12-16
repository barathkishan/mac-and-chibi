#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Mac & Chibi.app"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME"
DMG_PATH="$DIST_DIR/Mac-and-Chibi.dmg"
VOLUME_NAME="Mac & Chibi"

cd "$ROOT_DIR"

"$ROOT_DIR/scripts/build_app.sh"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/MacAndChibiDMG.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "Staging $APP_NAME and /Applications shortcut..."
ditto --norsrc --noextattr "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME"
xattr -dr com.apple.FinderInfo "$STAGING_DIR/$APP_NAME" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$STAGING_DIR/$APP_NAME" 2>/dev/null || true
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"
echo "Creating compressed DMG at $DMG_PATH..."
hdiutil create \
    -volname "$VOLUME_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "Verifying $DMG_PATH..."
hdiutil verify "$DMG_PATH"

echo "Done! Installer DMG ready at:"
echo "  $DMG_PATH"
