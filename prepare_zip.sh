#!/bin/bash
set -euo pipefail

CONFIG="${1:-Release}"
BUILD_DIR="${BUILD_DIR:-build}"

xcodebuild \
    -project V2RayX.xcodeproj \
    -scheme V2RayX \
    -configuration "$CONFIG" \
    -arch arm64 \
    CONFIGURATION_BUILD_DIR="$(pwd)/${BUILD_DIR}/${CONFIG}" \
    build

cd "${BUILD_DIR}/${CONFIG}"
zip -r -y V2RayX-arm64.app.zip V2RayX.app
cd ../..
echo "Created ${BUILD_DIR}/${CONFIG}/V2RayX-arm64.app.zip"
