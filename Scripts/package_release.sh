#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${APP_VERSION:-1.0.0}"
VERSION="${VERSION#v}"
ARCH="${APP_ARCH:-arm64}"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Mirix Cleaner.app"

APP_VERSION="$VERSION" "$PROJECT_DIR/Scripts/build_app.sh"

ZIP_NAME="Mirix-Cleaner-${VERSION}-${ARCH}.zip"
DMG_NAME="Mirix-Cleaner-${VERSION}-${ARCH}.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"
STAGE_DIR="$DIST_DIR/.dmg-stage"

echo "==> Creating ZIP archive: $ZIP_PATH"
rm -f "$ZIP_PATH" "$DMG_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Creating DMG image: $DMG_PATH"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -R "$APP_BUNDLE" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
    -volname "Mirix Cleaner ${VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

rm -rf "$STAGE_DIR"

echo "==> Writing SHA256SUMS.txt"
(
    cd "$DIST_DIR"
    shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "==> Release artifacts ready in $DIST_DIR:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$DIST_DIR/SHA256SUMS.txt"
