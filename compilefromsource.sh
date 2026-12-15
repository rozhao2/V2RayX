#!/bin/bash
set -euo pipefail

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "Xcode is required to build V2RayX." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

OUTPUT_DIR="${SCRIPT_DIR}/build/Release"

echo "-- Building V2RayX (ARM64, macOS 26.0+) --"
xcodebuild \
    -project V2RayX.xcodeproj \
    -scheme V2RayX \
    -configuration Release \
    -arch arm64 \
    CONFIGURATION_BUILD_DIR="${OUTPUT_DIR}" \
    build

echo "-- Build succeeded --"
echo "V2RayX.app: ${OUTPUT_DIR}/V2RayX.app"
