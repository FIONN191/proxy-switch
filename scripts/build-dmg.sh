#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT}/build"
APP_PATH="${BUILD_DIR}/ProxySwitch.app"
DMG_NAME="${1:-ProxySwitch-arm64.dmg}"
DMG_PATH="${BUILD_DIR}/${DMG_NAME}"
STAGING_DIR="${BUILD_DIR}/dmg-staging"

if [[ "${REBUILD:-0}" == "1" || ! -d "${APP_PATH}" ]]; then
  bash "${ROOT}/scripts/build.sh"
fi

rm -rf "${STAGING_DIR}" "${DMG_PATH}" "${DMG_PATH}.sha256"
mkdir -p "${STAGING_DIR}"

echo "[1/3] 准备 DMG 打包目录..."
ditto "${APP_PATH}" "${STAGING_DIR}/ProxySwitch.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "[2/3] 生成压缩镜像 ${DMG_NAME}..."
/usr/bin/hdiutil create \
  -volname "ProxySwitch" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

rm -rf "${STAGING_DIR}"

echo "[3/3] 校验 DMG 完整性并生成 SHA-256..."
/usr/bin/hdiutil verify "${DMG_PATH}"
(
  cd "${BUILD_DIR}"
  /usr/bin/shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256"
)

ls -lh "${DMG_PATH}" "${DMG_PATH}.sha256"
cat "${DMG_PATH}.sha256"
