#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Mac & Chibi.app"
EXECUTABLE_NAME="MacAndChibi"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_PATH="$ROOT_DIR/Resources/AppIcon.icns"

SWIFT_BUILD_FLAGS="${SWIFT_BUILD_FLAGS:---disable-sandbox}"
read -r -a BUILD_FLAGS_ARRAY <<< "$SWIFT_BUILD_FLAGS"

cd "$ROOT_DIR"

if [[ ! -f "$ICON_PATH" ]]; then
    echo "Error: Resources/AppIcon.icns not found at $ICON_PATH" >&2
    exit 1
fi

echo "Building $EXECUTABLE_NAME (release)..."
swift build -c release "${BUILD_FLAGS_ARRAY[@]}"

BIN_PATH="$(swift build -c release "${BUILD_FLAGS_ARRAY[@]}" --show-bin-path)/$EXECUTABLE_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built executable not found at $BIN_PATH" >&2
    exit 1
fi

echo "Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE_NAME"
chmod +x "$MACOS_DIR/$EXECUTABLE_NAME"

cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
COPYFILE_DISABLE=1 cp "$ICON_PATH" "$RESOURCES_DIR/AppIcon.icns"
COPYFILE_DISABLE=1 cp -R "$ROOT_DIR/Resources/Characters" "$RESOURCES_DIR/Characters"

echo "Stripping Finder/resource xattrs and ad-hoc signing $APP_BUNDLE..."
xattr -dr com.apple.FinderInfo "$APP_BUNDLE" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$APP_BUNDLE" 2>/dev/null || true
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Done! Standalone app bundle ready at:"
echo "  $APP_BUNDLE"
