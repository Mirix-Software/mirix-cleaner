# Sourced by build_app.sh and run_checks.sh: compiler flags in SWIFTC_FLAGS and the function compile_swift. Needs BUILD_DIR.
SWIFTC_FLAGS=(
    -target arm64-apple-macosx14.0
    -swift-version 5
    -framework SwiftUI
    -framework AppKit
    -framework SceneKit
    -framework CFNetwork
    -framework IOKit
    -framework CoreAudio
    -framework AVFoundation
    -framework CoreServices
    -framework ServiceManagement
    -framework CoreWLAN
    -framework ImageIO
    -framework Security
    -framework SystemConfiguration
)

# Handle CLT SDKs (e.g., macOS 27.x) whose SwiftUICore declares StateMacro without bundling the SwiftUIMacros plugin
if [[ -z "${SDKROOT:-}" ]]; then
    DEFAULT_SDK="$(xcrun --show-sdk-path 2>/dev/null || true)"
    DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
    if [[ -n "$DEFAULT_SDK" ]] && grep -q "StateMacro" "$DEFAULT_SDK"/System/Library/Frameworks/SwiftUI*.framework/Modules/*/*.swiftinterface 2>/dev/null; then
        if ! find "$DEV_DIR" -maxdepth 6 -name "*SwiftUIMacros*" -print -quit 2>/dev/null | grep -q .; then
            SDK_PARENT="$(dirname "$DEFAULT_SDK")"
            while IFS= read -r candidate; do
                [[ -d "$candidate/System/Library/Frameworks/SwiftUI.framework" ]] || continue
                if ! grep -q "StateMacro" "$candidate"/System/Library/Frameworks/SwiftUI*.framework/Modules/*/*.swiftinterface 2>/dev/null; then
                    echo "==> Using compatible SDK $(basename "$candidate") (default SDK lacks SwiftUIMacros plugin)"
                    SWIFTC_FLAGS+=(-sdk "$candidate")
                    break
                fi
            done < <(ls -1d "$SDK_PARENT"/MacOSX[0-9]*.[0-9]*.sdk 2>/dev/null | sort -Vr)
        fi
    fi
fi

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

# compile_swift <binary> <flags> -- <files>
# Several compilers share the files in batches, about three times faster than one file after another. Each of them takes
# up to 700 MB of memory, so there are four at most.
compile_swift() {
    local binary="$1" flags=() jobs
    shift
    while [[ "$1" != "--" ]]; do
        flags+=("$1")
        shift
    done
    shift
    jobs="$(sysctl -n hw.ncpu)"
    if (( jobs > 4 )); then jobs=4; fi

    local objects="$binary.objects"
    rm -rf "$objects"
    mkdir -p "$objects"
    (cd "$objects" && swiftc "${SWIFTC_FLAGS[@]}" "${flags[@]}" -module-name MirixCleaner -enable-batch-mode -j"$jobs" -c "$@")
    swiftc "${SWIFTC_FLAGS[@]}" "$objects"/*.o -o "$binary"
}
