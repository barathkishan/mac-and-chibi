#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Mac & Chibi.app"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME"
DMG_PATH="$DIST_DIR/Mac-and-Chibi.dmg"
CHECKSUM_PATH="$DIST_DIR/Mac-and-Chibi.dmg.sha256"
VOLUME_NAME="Mac & Chibi"
ICON_PATH="$ROOT_DIR/Resources/AppIcon.icns"

cd "$ROOT_DIR"

"$ROOT_DIR/scripts/build_app.sh"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/MacAndChibiDMG.XXXXXX")"
RW_DMG_PATH="${STAGING_DIR}/Mac-and-Chibi-rw.dmg"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet || true
    fi
    rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

echo "Staging $APP_NAME and /Applications shortcut..."
mkdir -p "$STAGING_DIR/payload"
PAYLOAD_DIR="$STAGING_DIR/payload"
ditto --norsrc --noextattr "$APP_BUNDLE" "$PAYLOAD_DIR/$APP_NAME"
xattr -dr com.apple.FinderInfo "$PAYLOAD_DIR/$APP_NAME" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$PAYLOAD_DIR/$APP_NAME" 2>/dev/null || true
ln -s /Applications "$PAYLOAD_DIR/Applications"

if [[ -f "$ICON_PATH" ]]; then
    COPYFILE_DISABLE=1 cp "$ICON_PATH" "$PAYLOAD_DIR/.VolumeIcon.icns"
fi

rm -f "$DMG_PATH" "$CHECKSUM_PATH"

CUSTOM_ICON_APPLIED=0
if [[ -f "$PAYLOAD_DIR/.VolumeIcon.icns" && -x "/usr/bin/SetFile" ]]; then
    echo "Creating temporary read-write DMG to apply volume icon..."
    if hdiutil create \
        -volname "$VOLUME_NAME" \
        -srcfolder "$PAYLOAD_DIR" \
        -ov \
        -format UDRW \
        "$RW_DMG_PATH" >/dev/null 2>&1; then
        MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/MacAndChibiMount.XXXXXX")"
        if hdiutil attach "$RW_DMG_PATH" -readwrite -noverify -noautoopen -mountpoint "$MOUNT_DIR" >/dev/null 2>&1; then
            /usr/bin/SetFile -a C "$MOUNT_DIR" || true
            hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet || true
            MOUNT_DIR=""
            echo "Converting compressed DMG at $DMG_PATH..."
            hdiutil convert "$RW_DMG_PATH" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH" >/dev/null
            CUSTOM_ICON_APPLIED=1
        else
            rmdir "$MOUNT_DIR" 2>/dev/null || true
            MOUNT_DIR=""
        fi
    fi
fi

if [[ "$CUSTOM_ICON_APPLIED" -eq 0 ]]; then
    if [[ -f "$PAYLOAD_DIR/.VolumeIcon.icns" && -x "/usr/bin/SetFile" ]]; then
        /usr/bin/SetFile -a C "$PAYLOAD_DIR" 2>/dev/null || true
    fi
    echo "Creating compressed DMG at $DMG_PATH..."
    hdiutil create \
        -volname "$VOLUME_NAME" \
        -srcfolder "$PAYLOAD_DIR" \
        -ov \
        -format UDZO \
        "$DMG_PATH"
fi

echo "Verifying $DMG_PATH..."
hdiutil verify "$DMG_PATH"

(cd "$DIST_DIR" && shasum -a 256 "Mac-and-Chibi.dmg" > "Mac-and-Chibi.dmg.sha256")

echo "Done! Installer DMG and SHA-256 checksum ready at:"
echo "  $DMG_PATH"
echo "  $CHECKSUM_PATH"
