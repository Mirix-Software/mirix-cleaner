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

# Ensure open-source Mole CLI is staged inside Vendor/mole before packaging
if [[ ! -x "$PROJECT_DIR/Vendor/mole/mole" ]]; then
    "$PROJECT_DIR/Scripts/fetch_mole.sh"
fi

SWIFTC_FLAGS=(
    -O
    -parse-as-library
    -target arm64-apple-macosx14.0
    -swift-version 5
    -framework SwiftUI
    -framework AppKit
    -framework SceneKit
    -framework IOKit
    -framework CoreAudio
    -framework AVFoundation
    -framework CoreServices
    -framework ServiceManagement
    -framework CoreWLAN
)

# Handle stale macOS CLT duplicate module.modulemap without modifying system files
if [[ -f "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap" && -f "/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap" ]]; then
    VFS_DIR="$BUILD_DIR/vfs"
    mkdir -p "$VFS_DIR"
    printf "// masked stale duplicate modulemap\n" > "$VFS_DIR/empty.modulemap"
    cat > "$VFS_DIR/overlay.yaml" <<YAML
version: 0
roots:
  - name: "/Library/Developer/CommandLineTools/usr/include/swift"
    type: directory
    contents:
      - name: "module.modulemap"
        type: file
        external-contents: "$VFS_DIR/empty.modulemap"
YAML
    SWIFTC_FLAGS+=(-vfsoverlay "$VFS_DIR/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$VFS_DIR/overlay.yaml")
fi

SWIFT_FILES=()
while IFS= read -r f; do
    SWIFT_FILES+=("$f")
done < <(find "$PROJECT_DIR/Sources/MirixCleaner" -name "*.swift" | sort)

echo "==> Compiling ${#SWIFT_FILES[@]} Swift files for $APP_NAME..."
BIN_PATH="$BUILD_DIR/$BIN_NAME"
swiftc "${SWIFTC_FLAGS[@]}" "${SWIFT_FILES[@]}" -o "$BIN_PATH"

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/Textures"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"

# Build native AppleSMC telemetry & fan control helper binary
if [[ -f "$PROJECT_DIR/Sources/SMCHelper/mirix-smc.c" ]]; then
    echo "==> Compiling mirix-smc helper..."
    clang -O2 -arch arm64 -framework IOKit "$PROJECT_DIR/Sources/SMCHelper/mirix-smc.c" -o "$APP_BUNDLE/Contents/MacOS/mirix-smc"
    chmod +x "$APP_BUNDLE/Contents/MacOS/mirix-smc"
fi
cp "$PROJECT_DIR/Sources/MirixCleaner/Resources/"*.png "$APP_BUNDLE/Contents/Resources/" 2>/dev/null || true
cp "$PROJECT_DIR/Sources/MirixCleaner/Resources/Textures/"*.jpg "$APP_BUNDLE/Contents/Resources/Textures/" 2>/dev/null || true

# Bundle self-contained open-source Mole CLI inside Contents/Resources/mole
if [[ -d "$PROJECT_DIR/Vendor/mole" ]]; then
    cp -R "$PROJECT_DIR/Vendor/mole" "$APP_BUNDLE/Contents/Resources/mole"
    chmod +x "$APP_BUNDLE/Contents/Resources/mole/mole" "$APP_BUNDLE/Contents/Resources/mole/bin/"* 2>/dev/null || true
fi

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

codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || true
echo "==> Done: $APP_BUNDLE"
