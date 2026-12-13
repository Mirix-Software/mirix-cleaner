#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_DIR="$PROJECT_DIR/Vendor/mole"

if [[ -x "$TARGET_DIR/mole" && "${FORCE_FETCH:-0}" != "1" ]]; then
    echo "==> Using existing bundled Mole CLI at $TARGET_DIR"
    exit 0
fi

find_homebrew_mole() {
    local prefix
    for prefix in /opt/homebrew /usr/local; do
        if [[ -x "$prefix/opt/mole/libexec/mole" ]]; then
            echo "$prefix/opt/mole/libexec"
            return 0
        fi
        if [[ -x "$prefix/opt/mole/bin/mole" ]]; then
            echo "$prefix/opt/mole"
            return 0
        fi
    done
    if command -v brew >/dev/null 2>&1; then
        local brew_mole
        brew_mole="$(brew --prefix mole 2>/dev/null || true)"
        if [[ -n "$brew_mole" && -x "$brew_mole/libexec/mole" ]]; then
            echo "$brew_mole/libexec"
            return 0
        fi
    fi
    return 1
}

SRC_DIR=""
if ! SRC_DIR="$(find_homebrew_mole)"; then
    if command -v brew >/dev/null 2>&1; then
        echo "==> Installing open-source mole CLI via Homebrew..."
        brew install mole
        SRC_DIR="$(find_homebrew_mole)"
    else
        echo "ERROR: Mole CLI not found and Homebrew is unavailable. Install via 'brew install mole'." >&2
        exit 1
    fi
fi

echo "==> Copying Mole CLI from $SRC_DIR into $TARGET_DIR..."
rm -rf "$TARGET_DIR"
mkdir -p "$TARGET_DIR"
cp -RL "$SRC_DIR/." "$TARGET_DIR/"
chmod +x "$TARGET_DIR/mole" "$TARGET_DIR/bin/"* 2>/dev/null || true

# Copy GPL-3.0 LICENSE if present in Homebrew Cellar
if [[ ! -f "$TARGET_DIR/LICENSE" && -f "$SRC_DIR/../LICENSE" ]]; then
    cp "$SRC_DIR/../LICENSE" "$TARGET_DIR/LICENSE"
fi

echo "==> Bundled Mole CLI ready: $("$TARGET_DIR/mole" --version 2>/dev/null || echo 'ok')"
