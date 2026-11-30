#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT}/build"
APP_DIR="${BUILD_DIR}/ProxySwitch.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RES_DIR="${CONTENTS_DIR}/Resources"
ICONSET_DIR="${BUILD_DIR}/AppIcon.iconset"

rm -rf "${APP_DIR}" "${ICONSET_DIR}"
mkdir -p "${MACOS_DIR}" "${RES_DIR}" "${ICONSET_DIR}"

echo "[1/4] 生成应用图标 AppIcon.icns..."
BASE_PNG="${BUILD_DIR}/icon_1024.png"
swift "${ROOT}/scripts/generate_icon.swift" "${BASE_PNG}"

for px in 16 32 128 256 512; do
  sips -z "${px}" "${px}" "${BASE_PNG}" --out "${ICONSET_DIR}/icon_${px}x${px}.png" >/dev/null
  px2=$((px * 2))
  sips -z "${px2}" "${px2}" "${BASE_PNG}" --out "${ICONSET_DIR}/icon_${px}x${px}@2x.png" >/dev/null
done
iconutil -c icns "${ICONSET_DIR}" -o "${RES_DIR}/AppIcon.icns"
rm -rf "${ICONSET_DIR}" "${BASE_PNG}"

echo "[2/4] 编译原生 SwiftUI + AppKit 二进制..."
BUILD_COMMIT="$(git -C "${ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILD_TIME="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
swiftc \
  -swift-version 5 \
  -O \
  -target arm64-apple-macosx14.0 \
  -framework SwiftUI \
  -framework AppKit \
  -framework ApplicationServices \
  -framework Foundation \
  -lsqlite3 \
  "${ROOT}/Sources/Models.swift" \
  "${ROOT}/Sources/SystemProbe.swift" \
  "${ROOT}/Sources/SwitchEngine.swift" \
  "${ROOT}/Sources/UpdateManager.swift" \
  "${ROOT}/Sources/XingyunAutoStartManager.swift" \
  "${ROOT}/Sources/EgoTheme.swift" \
  "${ROOT}/Sources/MainWindowView.swift" \
  "${ROOT}/Sources/MenuBarPopoverView.swift" \
  "${ROOT}/Sources/main.swift" \
  -o "${MACOS_DIR}/ProxySwitch"

echo "[3/4] 写入 Info.plist..."
cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>ProxySwitch</string>
  <key>CFBundleExecutable</key>
  <string>ProxySwitch</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.fionn191.proxyswitch</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>ProxySwitch</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>ProxySwitchBuildCommit</key>
  <string>${BUILD_COMMIT}</string>
  <key>ProxySwitchBuildTime</key>
  <string>${BUILD_TIME}</string>
</dict>
</plist>
PLIST

echo "[4/4] Ad-hoc 签名并校验..."
codesign --force --deep --sign - "${APP_DIR}"
codesign --verify --deep --strict "${APP_DIR}"

echo "构建成功：${APP_DIR}"
