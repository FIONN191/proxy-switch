#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_BIN="${ROOT}/build/ProxySwitchTests"
mkdir -p "${ROOT}/build"

swiftc \
  -swift-version 5 \
  -parse-as-library \
  -O \
  -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework ApplicationServices \
  -framework Foundation \
  -lsqlite3 \
  "${ROOT}/Sources/Models.swift" \
  "${ROOT}/Sources/SystemProbe.swift" \
  "${ROOT}/Sources/SwitchEngine.swift" \
  "${ROOT}/Sources/UpdateManager.swift" \
  "${ROOT}/Sources/XingyunAutoStartManager.swift" \
  "${ROOT}/Tests/ProxySwitchTests.swift" \
  -o "${OUT_BIN}"

"${OUT_BIN}"
