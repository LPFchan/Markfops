#!/usr/bin/env bash
set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
    echo "scripts/ci.sh: skipping Xcode build/test on non-macOS host ($(uname -s))."
    exit 0
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA_PATH="${MARKFOPS_DERIVED_DATA_PATH:-$ROOT_DIR/.build/DerivedData}"

cd "$ROOT_DIR"

if command -v xcpretty >/dev/null 2>&1; then
    xcodebuild test \
        -project Markfops.xcodeproj \
        -scheme MarkfopsTests \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED_DATA_PATH" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_REQUIRED=NO \
        | xcpretty
else
    xcodebuild test \
        -project Markfops.xcodeproj \
        -scheme MarkfopsTests \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED_DATA_PATH" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_REQUIRED=NO
fi
