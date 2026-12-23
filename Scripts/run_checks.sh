#!/bin/bash
# Compiles the app code with Tests/CleanupChecks and runs it with a temporary home folder.
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/.build"
mkdir -p "$BUILD_DIR"
source "$PROJECT_DIR/Scripts/compile_swift.sh"

SWIFT_FILES=()
while IFS= read -r f; do
    SWIFT_FILES+=("$f")
done < <(find "$PROJECT_DIR/Sources/MirixCleaner" "$PROJECT_DIR/Tests/CleanupChecks" -name "*.swift" ! -name "MirixCleanerApp.swift" | sort)

echo "==> Compiling cleanup checks..."
compile_swift "$BUILD_DIR/cleanup-checks" -Onone -- "${SWIFT_FILES[@]}"

# Not in $TMPDIR: it is behind a symlink, and the cleanup never follows those.
CHECKS_HOME="$(mktemp -d "$BUILD_DIR/mirix-checks.XXXXXX")"
trap 'rm -rf "$CHECKS_HOME"' EXIT
echo "==> Running cleanup checks..."
CFFIXED_USER_HOME="$CHECKS_HOME" HOME="$CHECKS_HOME" "$BUILD_DIR/cleanup-checks"
