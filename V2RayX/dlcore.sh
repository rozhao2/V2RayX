#!/bin/bash
set -euo pipefail

export PATH="/usr/local/go/bin:/opt/homebrew/bin:${HOME}/go/bin:${PATH}"

VERSION="${V2RAY_CORE_VERSION:-5.30.0}"
BUILD_FROM_SOURCE="${V2RAY_BUILD_FROM_SOURCE:-1}"
SOURCE_URL="https://github.com/v2fly/v2ray-core/archive/refs/tags/v${VERSION}.tar.gz"
ASSET_NAME="v2ray-macos-arm64-v8a.zip"
DOWNLOAD_URL="https://github.com/v2fly/v2ray-core/releases/download/v${VERSION}/${ASSET_NAME}"
GEOIP_URL="https://github.com/v2fly/geoip/releases/latest/download/geoip.dat"
GEOSITE_URL="https://github.com/v2fly/domain-list-community/releases/latest/download/dlc.dat"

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
    if [[ "$BUILD_FROM_SOURCE" == "1" ]]; then
        if strings "$bin_path" 2>/dev/null | grep -qi "anti-censorship"; then
            return 1
        fi
    fi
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

ensure_geo_assets() {
    if [[ ! -f "${BIN_DIR}/geoip.dat" ]]; then
        echo "Downloading geoip.dat..."
        curl -fSL --connect-timeout 15 --max-time 120 -o "${BIN_DIR}/geoip.dat" "$GEOIP_URL" || true
    fi
    if [[ ! -f "${BIN_DIR}/geosite.dat" ]]; then
        echo "Downloading geosite.dat..."
        curl -fSL --connect-timeout 15 --max-time 120 -o "${BIN_DIR}/geosite.dat" "$GEOSITE_URL" || true
    fi
}

build_clean_core_from_source() {
    if ! command -v go >/dev/null 2>&1; then
        echo "error: Go toolchain is required to build v2ray-core from source (install Go or set V2RAY_BUILD_FROM_SOURCE=0)." >&2
        return 1
    fi

    local work_dir
    work_dir=$(mktemp -d)
    trap 'rm -rf "$work_dir"' RETURN

    local tar_path="${work_dir}/v2ray-core-${VERSION}.tar.gz"
    echo "Downloading v2fly/v2ray-core v${VERSION} source..."
    if ! curl -fSL --connect-timeout 15 --max-time 180 -o "$tar_path" "$SOURCE_URL"; then
        if [[ -f "${HOME}/Downloads/v2ray-core-${VERSION}.tar.gz" ]]; then
            cp -f "${HOME}/Downloads/v2ray-core-${VERSION}.tar.gz" "$tar_path"
        else
            return 1
        fi
    fi

    tar -xzf "$tar_path" -C "$work_dir"
    local src_dir="${work_dir}/v2ray-core-${VERSION}"
    [[ -d "$src_dir" ]] || return 1

    echo "Removing banner slogan from v2ray-core source..."
    python3 - "$src_dir" <<'PY'
import os, sys

src_dir = sys.argv[1]
core_go = os.path.join(src_dir, "core.go")
if os.path.isfile(core_go):
    with open(core_go, "r", encoding="utf-8") as f:
        content = f.read()
    content = content.replace("A unified platform for anti-censorship.", "")
    content = content.replace("\t\tintro,\n", "")
    with open(core_go, "w", encoding="utf-8") as f:
        f.write(content)

for root, _, files in os.walk(src_dir):
    for name in files:
        if not name.endswith(".go"):
            continue
        path = os.path.join(root, name)
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            text = f.read()
        if "anti-censorship" in text.lower():
            updated = text.replace("A unified platform for anti-censorship.", "")
            updated = updated.replace("anti-censorship", "network proxy")
            updated = updated.replace("Anti-censorship", "Network proxy")
            with open(path, "w", encoding="utf-8") as f:
                f.write(updated)
PY

    echo "Building clean v2fly/v2ray-core v${VERSION} (darwin/arm64)..."
    (
        cd "$src_dir"
        CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build \
            -trimpath \
            -ldflags "-s -w" \
            -o "${BIN_DIR}/v2ray" \
            ./main
    )
    chmod 755 "${BIN_DIR}/v2ray"

    if strings "${BIN_DIR}/v2ray" 2>/dev/null | grep -qi "anti-censorship"; then
        echo "error: Built v2ray binary still contains removed slogan string." >&2
        rm -f "${BIN_DIR}/v2ray"
        return 1
    fi

    ensure_geo_assets
    return 0
}

if is_valid_arm64_core "${BIN_DIR}/v2ray"; then
    echo "v2fly/v2ray-core v${VERSION} (arm64) already present."
    ensure_geo_assets
    install_into_bundle
    exit 0
fi

if [[ "${SKIP_V2RAY_DOWNLOAD:-0}" == "1" ]]; then
    echo "warning: SKIP_V2RAY_DOWNLOAD=1 set and clean arm64 v2ray-core v${VERSION} is not cached in ${BIN_DIR}."
    install_into_bundle
    exit 0
fi

mkdir -p "$BIN_DIR"

if [[ "$BUILD_FROM_SOURCE" == "1" ]]; then
    if build_clean_core_from_source; then
        install_into_bundle
        echo "Built and installed clean v2fly/v2ray-core v${VERSION} (arm64) from source."
        exit 0
    else
        echo "warning: Failed to build v2ray-core from source. Check network / Go toolchain, or place v2ray-core-${VERSION}.tar.gz in ~/Downloads/."
        exit 1
    fi
fi

ZIP_PATH="${BIN_DIR}/${ASSET_NAME}"
echo "Downloading v2fly/v2ray-core v${VERSION} (${ASSET_NAME})..."
if ! curl -fSL --connect-timeout 15 --max-time 120 -o "$ZIP_PATH" "$DOWNLOAD_URL"; then
    if [[ -f "${HOME}/Downloads/${ASSET_NAME}" ]]; then
        cp -f "${HOME}/Downloads/${ASSET_NAME}" "$ZIP_PATH"
    else
        echo "warning: Failed to download ${DOWNLOAD_URL}."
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
