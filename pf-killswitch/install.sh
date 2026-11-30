#!/bin/bash
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "错误：请使用 root 权限运行安装脚本，例如："
  echo "  sudo bash \"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install.sh\""
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANCHOR_NAME="com.local.anthropic-killswitch"
SRC_ANCHOR="${SCRIPT_DIR}/${ANCHOR_NAME}"
SRC_LOADER="${SCRIPT_DIR}/anthropic-pf-load.sh"
SRC_PLIST="${SCRIPT_DIR}/${ANCHOR_NAME}.plist"

DST_ANCHOR="/etc/pf.anchors/${ANCHOR_NAME}"
DST_LOADER="/usr/local/libexec/anthropic-pf-load.sh"
DST_PLIST="/Library/LaunchDaemons/${ANCHOR_NAME}.plist"
PF_CONF="/etc/pf.conf"
TOKEN_FILE="/var/run/anthropic-pf-killswitch.token"

for f in "${SRC_ANCHOR}" "${SRC_LOADER}" "${SRC_PLIST}"; do
  if [[ ! -f "${f}" ]]; then
    echo "错误：缺少源文件 ${f}"
    exit 1
  fi
done

echo "[1/6] 校验规则文件语法..."
/sbin/pfctl -nf "${SRC_ANCHOR}"
/usr/bin/plutil -lint "${SRC_PLIST}" >/dev/null

BACKUP_PATH="/etc/pf.conf.bak.$(date +%Y%m%d-%H%M%S)"
echo "[2/6] 备份 ${PF_CONF} -> ${BACKUP_PATH}"
/bin/cp -p "${PF_CONF}" "${BACKUP_PATH}"

echo "[3/6] 安装 anchor 规则与加载脚本..."
/bin/mkdir -p /etc/pf.anchors /usr/local/libexec
/usr/bin/install -o root -g wheel -m 644 "${SRC_ANCHOR}" "${DST_ANCHOR}"
/usr/bin/install -o root -g wheel -m 755 "${SRC_LOADER}" "${DST_LOADER}"

echo "[4/6] 校验并更新 ${PF_CONF}（不中断现有 TUN 连接）..."
TMP_PF="$(/usr/bin/mktemp /tmp/pf.conf.install.XXXXXX)"
trap 'rm -f "${TMP_PF}"' EXIT

if /usr/bin/grep -qxF "anchor \"${ANCHOR_NAME}\"" "${PF_CONF}"; then
  /bin/cp "${PF_CONF}" "${TMP_PF}"
else
  /usr/bin/awk -v anchor_name="${ANCHOR_NAME}" -v anchor_file="${DST_ANCHOR}" '
    BEGIN { inserted = 0 }
    $0 == "anchor \"com.apple/*\"" && !inserted {
      print "anchor \"" anchor_name "\""
      print "load anchor \"" anchor_name "\" from \"" anchor_file "\""
      inserted = 1
    }
    { print }
    END {
      if (!inserted) {
        print "anchor \"" anchor_name "\""
        print "load anchor \"" anchor_name "\" from \"" anchor_file "\""
      }
    }
  ' "${PF_CONF}" > "${TMP_PF}"
fi

if ! /sbin/pfctl -nf "${TMP_PF}"; then
  echo "错误：新的 pf.conf 语法校验失败，已中止，未修改 ${PF_CONF}"
  exit 1
fi

/bin/cp "${TMP_PF}" "${PF_CONF}"
/bin/chmod 644 "${PF_CONF}"
/usr/sbin/chown root:wheel "${PF_CONF}"

echo "[5/6] 安装并启动 LaunchDaemon..."
/usr/bin/install -o root -g wheel -m 644 "${SRC_PLIST}" "${DST_PLIST}"
/bin/launchctl bootout "system/${ANCHOR_NAME}" 2>/dev/null || true
/bin/launchctl bootstrap system "${DST_PLIST}"
/bin/sleep 1

# 确保在本次安装命令返回前规则已加载且 PF 引用计数 token 已创建（幂等）
/bin/sh "${DST_LOADER}"

echo ""
echo "[6/6] 安装完成，验证状态："
echo "=== PF 状态 ==="
/sbin/pfctl -s info | /usr/bin/head -n 6
echo "=== Anchor 生效规则 ==="
/sbin/pfctl -a "${ANCHOR_NAME}" -sr
if [[ -f "${TOKEN_FILE}" ]]; then
  echo "=== PF 引用 Token ==="
  echo "Token file: ${TOKEN_FILE} (token=$(/bin/cat "${TOKEN_FILE}"))"
fi
echo "=== 当前星云 TUN 状态（确认星云未被断开） ==="
XINGYUN_UTUN="$(/sbin/ifconfig | /usr/bin/awk '/^utun[0-9]+:/{iface=$1; sub(":","",iface)} /inet 172\.18\.0\.1/{print iface; exit}')"
if [[ -n "${XINGYUN_UTUN}" ]]; then
  /sbin/ifconfig "${XINGYUN_UTUN}" 2>/dev/null | /usr/bin/head -n 4
else
  echo "星云 TUN (172.18.0.1) 当前未启用"
fi
