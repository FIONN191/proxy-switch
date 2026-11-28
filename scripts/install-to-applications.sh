#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="${ROOT}/build/ProxySwitch.app"
DST="/Applications/ProxySwitch.app"

if [[ ! -d "${SRC}" ]]; then
  echo "未找到 ${SRC}，先执行构建..."
  bash "${ROOT}/scripts/build.sh"
fi

rm -rf "${DST}"
ditto "${SRC}" "${DST}"
codesign --verify --deep --strict "${DST}"
echo "已安装到：${DST}"
