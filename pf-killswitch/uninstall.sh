#!/bin/bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "错误：请使用 root 权限运行卸载脚本，例如："
  echo "  sudo bash \"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/uninstall.sh\""
  exit 1
fi

ANCHOR_NAME="com.local.anthropic-killswitch"
DST_ANCHOR="/etc/pf.anchors/${ANCHOR_NAME}"
DST_LOADER="/usr/local/libexec/anthropic-pf-load.sh"
DST_PLIST="/Library/LaunchDaemons/${ANCHOR_NAME}.plist"
PF_CONF="/etc/pf.conf"
TOKEN_FILE="/var/run/anthropic-pf-killswitch.token"

echo "[1/5] 卸载 LaunchDaemon..."
/bin/launchctl bootout "system/${ANCHOR_NAME}" 2>/dev/null || true

echo "[2/5] 删除安装文件..."
/bin/rm -f "${DST_PLIST}" "${DST_LOADER}" "${DST_ANCHOR}"

echo "[3/5] 从 ${PF_CONF} 移除 ${ANCHOR_NAME} 引用..."
TMP_PF="$(/usr/bin/mktemp /tmp/pf.conf.uninstall.XXXXXX)"
trap 'rm -f "${TMP_PF}"' EXIT

/usr/bin/grep -vF "${ANCHOR_NAME}" "${PF_CONF}" > "${TMP_PF}"
if ! /sbin/pfctl -nf "${TMP_PF}"; then
  echo "错误：清理后的 pf.conf 语法校验失败，已中止，未修改 ${PF_CONF}"
  exit 1
fi
/bin/cp "${TMP_PF}" "${PF_CONF}"
/bin/chmod 644 "${PF_CONF}"
/usr/sbin/chown root:wheel "${PF_CONF}"

echo "[4/5] 重载 ${PF_CONF}（不中断现有连接）..."
/sbin/pfctl -f "${PF_CONF}" >/dev/null 2>&1 || /sbin/pfctl -f "${PF_CONF}"

echo "[5/5] 释放本方案创建的 PF 启用引用计数..."
if [[ -s "${TOKEN_FILE}" ]]; then
  TOKEN="$(/bin/cat "${TOKEN_FILE}" | /usr/bin/tr -d '[:space:]')"
  if [[ -n "${TOKEN}" ]]; then
    /sbin/pfctl -X "${TOKEN}" >/dev/null 2>&1 || true
  fi
  /bin/rm -f "${TOKEN_FILE}"
fi

echo ""
echo "回滚卸载完成。当前 PF 状态："
/sbin/pfctl -s info | /usr/bin/head -n 6
