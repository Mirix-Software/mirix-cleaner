#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Mirix Cleaner"
BIN_NAME="MirixCleaner"
VERSION="${APP_VERSION:-1.0.0}"
VERSION="${VERSION#v}"
BUILD_NUMBER="${APP_BUILD_NUMBER:-1}"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
BUILD_DIR="$PROJECT_DIR/.build"
mkdir -p "$BUILD_DIR"

source "$PROJECT_DIR/Scripts/compile_swift.sh"

SWIFT_FILES=()
while IFS= read -r f; do
    SWIFT_FILES+=("$f")
done < <(find "$PROJECT_DIR/Sources/MirixCleaner" -name "*.swift" | sort)

echo "==> Compiling ${#SWIFT_FILES[@]} Swift files for $APP_NAME..."
BIN_PATH="$BUILD_DIR/$BIN_NAME"
compile_swift "$BIN_PATH" -O -parse-as-library -- "${SWIFT_FILES[@]}"

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/Textures"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"

# Build native AppleSMC telemetry & fan control helper binary
if [[ -f "$PROJECT_DIR/Sources/SMCHelper/mirix-smc.c" ]]; then
    echo "==> Compiling mirix-smc helper..."
    clang -O2 -arch arm64 -mmacosx-version-min=14.0 -framework IOKit "$PROJECT_DIR/Sources/SMCHelper/mirix-smc.c" -o "$APP_BUNDLE/Contents/MacOS/mirix-smc"
    chmod +x "$APP_BUNDLE/Contents/MacOS/mirix-smc"
fi
cp "$PROJECT_DIR/Sources/MirixCleaner/Resources/"*.png "$APP_BUNDLE/Contents/Resources/" 2>/dev/null || true
cp "$PROJECT_DIR/Sources/MirixCleaner/Resources/Textures/"*.jpg "$APP_BUNDLE/Contents/Resources/Textures/" 2>/dev/null || true

# Temporary legacy updater compatibility stub so v1.0.6's in-app updater accepts v1.0.8.
# Contains zero Mole code and is never executed by Mirix Cleaner; removed in follow-up cleanup PR.
mkdir -p "$APP_BUNDLE/Contents/Resources/mole"
cat > "$APP_BUNDLE/Contents/Resources/mole/mole" <<'SH'
#!/bin/sh
# Legacy updater compatibility stub for Mirix Cleaner v1.0.6 upgrades.
exit 0
SH
chmod 755 "$APP_BUNDLE/Contents/Resources/mole/mole"

# Generate AppIcon.icns from AppIcon.png
ICON_PNG="$PROJECT_DIR/Sources/MirixCleaner/Resources/AppIcon.png"
if [[ -f "$ICON_PNG" ]]; then
    ICONSET="$BUILD_DIR/AppIcon.iconset"
    rm -rf "$ICONSET"
    mkdir -p "$ICONSET"
    for sz in 16 32 128 256 512; do
        sips -z $sz $sz "$ICON_PNG" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
        dbl=$((sz * 2))
        sips -z $dbl $dbl "$ICON_PNG" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>$BIN_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.mirix.cleaner</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_BUNDLE"
echo "==> Done: $APP_BUNDLE"
