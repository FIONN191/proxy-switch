#!/bin/bash
set -euo pipefail

ANCHOR_NAME="com.local.anthropic-killswitch"
TOKEN_FILE="/var/run/anthropic-pf-killswitch.token"
PF_CONF="/etc/pf.conf"
ANCHOR_FILE="/etc/pf.anchors/${ANCHOR_NAME}"

echo "=== 1. 安装文件检查 ==="
for f in "${ANCHOR_FILE}" "/usr/local/libexec/anthropic-pf-load.sh" "/Library/LaunchDaemons/${ANCHOR_NAME}.plist"; do
  if [[ -e "${f}" ]]; then
    ls -la "${f}"
  else
    echo "未安装: ${f}"
  fi
done

echo ""
echo "=== 2. /etc/pf.conf 中的 anchor 引用 ==="
/usr/bin/grep -n "${ANCHOR_NAME}" "${PF_CONF}" || echo "未在 ${PF_CONF} 中找到 ${ANCHOR_NAME}"

echo ""
echo "=== 3. PF 状态与实时拦截计数器（需 root 才能读取） ==="
if [[ "${EUID}" -eq 0 ]]; then
  /sbin/pfctl -s info | /usr/bin/head -n 6
  echo "--- Anchor 规则与统计 ---"
  /sbin/pfctl -a "${ANCHOR_NAME}" -v -sr || true
  if [[ -f "${TOKEN_FILE}" ]]; then
    echo "Token file: ${TOKEN_FILE} (token=$(/bin/cat "${TOKEN_FILE}"))"
  else
    echo "Token file 不存在: ${TOKEN_FILE}"
  fi
else
  echo "提示：普通用户无权读取 /dev/pf，请用 sudo 运行以查看 PF 状态与拦截计数："
  echo "  sudo bash \"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/status.sh\""
fi

echo ""
echo "=== 4. LaunchDaemon 注册状态 ==="
/bin/launchctl print "system/${ANCHOR_NAME}" 2>/dev/null | /usr/bin/head -n 20 || echo "LaunchDaemon 未加载"

echo ""
echo "=== 5. 星云加速器 TUN 接口状态 ==="
XINGYUN_UTUN="$(/sbin/ifconfig | /usr/bin/awk '/^utun[0-9]+:/{iface=$1; sub(":","",iface)} /inet 172\.18\.0\.1/{print iface; exit}')"
if [[ -n "${XINGYUN_UTUN}" ]]; then
  /sbin/ifconfig "${XINGYUN_UTUN}" 2>/dev/null | /usr/bin/head -n 4
else
  echo "星云 TUN (172.18.0.1) 当前未启用"
fi

echo ""
echo "=== 6. 当前指向 Anthropic 官方 IP 段的活跃 TCP 连接 ==="
MATCHES="$(/usr/sbin/netstat -anv -p tcp | /usr/bin/grep -E '160\.79\.10[4-9]\.|160\.79\.11[01]\.|153\.61\.22[4-7]\.' || true)"
if [[ -z "${MATCHES}" ]]; then
  echo "当前无连向 160.79.104.0/21 或 153.61.224.0/22 的活跃 TCP 连接"
else
  printf '%s\n' "${MATCHES}"
  if printf '%s\n' "${MATCHES}" | /usr/bin/grep -q '192\.168\.1\.'; then
    echo "[警告] 检测到经由物理网卡直连 Anthropic 的连接！"
  else
    echo "[正常] 现有 Anthropic 连接均经由隧道接口（非物理网卡直连）"
  fi
fi
