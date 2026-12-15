#!/bin/bash
set -euo pipefail

VERSION="${V2RAY_CORE_VERSION:-5.30.0}"
ASSET_NAME="v2ray-macos-arm64-v8a.zip"
DOWNLOAD_URL="https://github.com/v2fly/v2ray-core/releases/download/v${VERSION}/${ASSET_NAME}"

ROOT_DIR="${SRCROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
BIN_DIR="${ROOT_DIR}/v2ray-core-bin"

is_valid_arm64_core() {
    local bin_path="$1"
    [[ -f "$bin_path" ]] || return 1
    local archs
    archs=$(lipo -archs "$bin_path" 2>/dev/null || true)
    [[ "$archs" == *arm64* ]] || return 1
    local ver_out
    ver_out=$("$bin_path" version 2>/dev/null || true)
    [[ "$ver_out" == *"V2Ray ${VERSION}"* ]] || return 1
    return 0
}

install_into_bundle() {
    if [[ -n "${BUILT_PRODUCTS_DIR:-}" && -n "${CONTENTS_FOLDER_PATH:-}" && -f "${BIN_DIR}/v2ray" ]]; then
        local helpers_dir="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
        local resources_dir="${BUILT_PRODUCTS_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:-${CONTENTS_FOLDER_PATH}/Resources}"
        mkdir -p "$helpers_dir" "$resources_dir"
        cp -f "${BIN_DIR}/v2ray" "${helpers_dir}/v2ray"
        chmod 755 "${helpers_dir}/v2ray"
        if [[ -f "${BIN_DIR}/geoip.dat" ]]; then
            cp -f "${BIN_DIR}/geoip.dat" "${resources_dir}/geoip.dat"
        fi
        if [[ -f "${BIN_DIR}/geosite.dat" ]]; then
            cp -f "${BIN_DIR}/geosite.dat" "${resources_dir}/geosite.dat"
        fi
        local sign_id="${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}"
        codesign --force --options runtime --sign "$sign_id" "${helpers_dir}/v2ray" 2>/dev/null || \
            codesign --force --sign "-" "${helpers_dir}/v2ray"
    fi
}

if is_valid_arm64_core "${BIN_DIR}/v2ray"; then
    echo "v2fly/v2ray-core v${VERSION} (arm64) already present."
    install_into_bundle
    exit 0
fi

if [[ "${SKIP_V2RAY_DOWNLOAD:-0}" == "1" ]]; then
    echo "warning: SKIP_V2RAY_DOWNLOAD=1 set and arm64 v2ray-core v${VERSION} is not cached in ${BIN_DIR}."
    install_into_bundle
    exit 0
fi

mkdir -p "$BIN_DIR"
ZIP_PATH="${BIN_DIR}/${ASSET_NAME}"

echo "Downloading v2fly/v2ray-core v${VERSION} (${ASSET_NAME})..."
if ! curl -fSL --connect-timeout 15 --max-time 120 -o "$ZIP_PATH" "$DOWNLOAD_URL"; then
    if [[ -f "${HOME}/Downloads/${ASSET_NAME}" ]]; then
        echo "Network download failed; using ${HOME}/Downloads/${ASSET_NAME}."
        cp -f "${HOME}/Downloads/${ASSET_NAME}" "$ZIP_PATH"
    else
        echo "warning: Failed to download ${DOWNLOAD_URL}. Place ${ASSET_NAME} (v${VERSION}, arm64) in ~/Downloads/ or ~/Library/Application Support/V2RayX/v2ray-core/."
        rm -f "$ZIP_PATH"
        exit 0
    fi
fi

unzip -o "$ZIP_PATH" -d "$BIN_DIR" >/dev/null
rm -f "$ZIP_PATH"
chmod 755 "${BIN_DIR}/v2ray"

if ! lipo -archs "${BIN_DIR}/v2ray" 2>/dev/null | grep -q "arm64"; then
    echo "error: Downloaded v2ray binary is NOT arm64!" >&2
    rm -f "${BIN_DIR}/v2ray"
    exit 1
fi

install_into_bundle
echo "Installed v2fly/v2ray-core v${VERSION} (arm64) successfully."
