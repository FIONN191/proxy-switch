#!/bin/bash
set -euo pipefail

# Read-only 1-second switch check between 星云加速器 (Claude) and Clash Verge / FlClash (other IPs).
# Requires NO sudo and modifies nothing.

echo "============================================================"
echo "  星云加速器 <-> Clash 切换前/后 1 秒绿灯自检（纯只读）"
echo "============================================================"

# 1. Proxy clients currently running
echo ""
echo "[1] 当前运行中的代理 / VPN 进程："
XINGYUN_GUI="$(pgrep -f '/Applications/星云加速器.app/' 2>/dev/null || true)"
ASTRAL_TUN="$(pgrep -x 'astral-tun' 2>/dev/null || true)"
CLASH_VERGE="$(pgrep -f '/Applications/Clash Verge.app/|verge-mihomo' 2>/dev/null || true)"
FLCLASH="$(pgrep -f '/Applications/FlClash.app/|FlClashCore' 2>/dev/null || true)"
CLASHMAC="$(pgrep -f '/Applications/ClashMac.app/' 2>/dev/null || true)"

[[ -n "${XINGYUN_GUI}" || -n "${ASTRAL_TUN}" ]] && echo "  - 星云加速器: 运行中 (gui=${XINGYUN_GUI:-无}, astral-tun=${ASTRAL_TUN:-无})" || echo "  - 星云加速器: 未运行"
[[ -n "${CLASH_VERGE}" ]] && echo "  - Clash Verge: 运行中 (pid=${CLASH_VERGE//$'\n'/,})" || echo "  - Clash Verge: 未运行"
[[ -n "${FLCLASH}" ]] && echo "  - FlClash: 运行中 (pid=${FLCLASH//$'\n'/,})" || echo "  - FlClash: 未运行"
[[ -n "${CLASHMAC}" ]] && echo "  - ClashMac: 运行中 (pid=${CLASHMAC//$'\n'/,})" || echo "  - ClashMac: 未运行"

ANY_CLASH=0
[[ -n "${CLASH_VERGE}${FLCLASH}${CLASHMAC}" ]] && ANY_CLASH=1
ANY_XINGYUN=0
[[ -n "${ASTRAL_TUN}" ]] && ANY_XINGYUN=1

if [[ "${ANY_XINGYUN}" -eq 1 && "${ANY_CLASH}" -eq 1 ]]; then
  echo "  [红灯] 警告：星云 astral-tun 与 Clash 客户端正在同时运行，可能抢路由/DNS！"
fi

# 2. macOS system proxy status
echo ""
echo "[2] macOS 系统代理（scutil --proxy）："
PROXY_OUT="$(/usr/sbin/scutil --proxy)"
HTTP_EN="$(printf '%s\n' "${PROXY_OUT}" | /usr/bin/awk '/HTTPEnable/{print $3; exit}')"
HTTPS_EN="$(printf '%s\n' "${PROXY_OUT}" | /usr/bin/awk '/HTTPSEnable/{print $3; exit}')"
SOCKS_EN="$(printf '%s\n' "${PROXY_OUT}" | /usr/bin/awk '/SOCKSEnable/{print $3; exit}')"
PAC_EN="$(printf '%s\n' "${PROXY_OUT}" | /usr/bin/awk '/ProxyAutoConfigEnable/{print $3; exit}')"
echo "  HTTPEnable=${HTTP_EN:-0} HTTPSEnable=${HTTPS_EN:-0} SOCKSEnable=${SOCKS_EN:-0} PAC=${PAC_EN:-0}"
SYS_PROXY_ON=0
if [[ "${HTTP_EN:-0}" == "1" || "${HTTPS_EN:-0}" == "1" || "${SOCKS_EN:-0}" == "1" || "${PAC_EN:-0}" == "1" ]]; then
  SYS_PROXY_ON=1
  if [[ "${ANY_XINGYUN}" -eq 1 ]]; then
    echo "  [红灯] 警告：星云运行时检测到系统代理开启，可能绕过星云 TUN！"
  fi
fi

# 3. 星云 TUN (utun* -> 172.18.0.1) & DNS
echo ""
echo "[3] 星云 TUN 与系统 DNS："
XINGYUN_UTUN="$(/sbin/ifconfig | /usr/bin/awk '/^utun[0-9]+:/{iface=$1; sub(":","",iface)} /inet 172\.18\.0\.1/{print iface; exit}')"
XINGYUN_TUN_OK=0
if [[ -n "${XINGYUN_UTUN}" ]]; then
  XINGYUN_TUN_OK=1
  echo "  - ${XINGYUN_UTUN}: UP (172.18.0.1)"
else
  echo "  - 星云 TUN (172.18.0.1): 未就绪或不存在"
fi
DNS_SERVERS="$(/usr/sbin/scutil --dns | /usr/bin/awk '/nameserver\[/{print $3}' | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')"
echo "  - 当前 DNS: ${DNS_SERVERS:-未知}"
DNS_OK=0
if printf '%s' "${DNS_SERVERS}" | /usr/bin/grep -q '172\.18\.0\.2'; then
  DNS_OK=1
fi

# 4. Claude / Token Monitor processes
echo ""
echo "[4] Claude 与后台轮询进程："
CLAUDE_CLI_PIDS="$(pgrep -x 'claude' 2>/dev/null || true)"
CLAUDE_APP_PIDS="$(pgrep -f '/Applications/Claude.app/' 2>/dev/null || true)"
TM_PIDS="$(pgrep -f '/Applications/Token Monitor.app/' 2>/dev/null || true)"
[[ -n "${CLAUDE_CLI_PIDS}" ]] && echo "  - claude CLI: 运行中 (pid=${CLAUDE_CLI_PIDS//$'\n'/,})" || echo "  - claude CLI: 未运行"
[[ -n "${CLAUDE_APP_PIDS}" ]] && echo "  - Claude Desktop: 运行中 (pid=${CLAUDE_APP_PIDS//$'\n'/,})" || echo "  - Claude Desktop: 未运行"
[[ -n "${TM_PIDS}" ]] && echo "  - Token Monitor: 运行中 (pid=${TM_PIDS//$'\n'/,})  <-- 后台每5分钟轮询 Anthropic" || echo "  - Token Monitor: 未运行"

# 5. Active TCP sockets to Anthropic official IP ranges
echo ""
echo "[5] Anthropic 官方 IP 段活跃 TCP 连接（160.79.104.0/21, 153.61.224.0/22）："
ANTH_SOCKETS="$(/usr/sbin/netstat -anv -p tcp | /usr/bin/grep -E '160\.79\.10[4-9]\.|160\.79\.11[01]\.|153\.61\.22[4-7]\.' || true)"
EN0_LEAK=0
if [[ -z "${ANTH_SOCKETS}" ]]; then
  echo "  - 无活跃连接"
else
  printf '%s\n' "${ANTH_SOCKETS}" | /usr/bin/sed 's/^/  /'
  if printf '%s\n' "${ANTH_SOCKETS}" | /usr/bin/grep -q '192\.168\.1\.'; then
    EN0_LEAK=1
    echo "  [红灯] 警告：发现经由物理网卡直连 Anthropic 的残留 socket！"
  fi
fi

# 6. Protection layer status
echo ""
echo "[6] 防护层配置检查："
[[ -s /etc/pf.anchors/com.local.anthropic-killswitch ]] && echo "  - macOS pf 物理网卡兜底: 已安装 (/etc/pf.anchors/com.local.anthropic-killswitch)" || echo "  - macOS pf 物理网卡兜底: 尚未安装到 /etc/pf.anchors/ (请运行 sudo bash install.sh)"

CV_PROFILES="${HOME}/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/profiles"
CV_SCRIPT="${CV_PROFILES}/Script.js"
if [[ -f "${CV_SCRIPT}" ]] && /usr/bin/grep -q 'anthropic\.com,REJECT' "${CV_SCRIPT}"; then
  echo "  - Clash Verge 全局 Script.js: 已配置 Anthropic REJECT"
else
  echo "  - Clash Verge 全局 Script.js: 未配置"
fi
CV_RULE_MATCH=0
if [[ -d "${CV_PROFILES}" ]]; then
  for f in "${CV_PROFILES}"/*.yaml; do
    [[ -f "${f}" ]] || continue
    [[ "${f}" == *.bak.* ]] && continue
    if /usr/bin/grep -q 'anthropic\.com,REJECT' "${f}"; then
      CV_RULE_MATCH=1
      break
    fi
  done
fi
if [[ "${CV_RULE_MATCH}" -eq 1 ]]; then
  echo "  - Clash Verge 规则增强配置 (*.yaml): 已配置 Anthropic REJECT"
else
  echo "  - Clash Verge 规则增强配置 (*.yaml): 未配置"
fi

FL_DB="${HOME}/Library/Application Support/com.follow.clash/database.sqlite"
if [[ -f "${FL_DB}" ]] && command -v sqlite3 >/dev/null 2>&1; then
  FL_CNT="$(sqlite3 "file:${FL_DB}?mode=ro" "SELECT COUNT(*) FROM rules WHERE profile_id IS NULL AND rule_target='REJECT' AND (content LIKE '%anthropic%' OR content LIKE '%claude%' OR content LIKE '%clau.de%' OR content LIKE '160.79%' OR content LIKE '153.61%' OR content LIKE '2607:6bc0%');" 2>/dev/null || echo 0)"
  echo "  - FlClash 全局 rules 表: 已配置 ${FL_CNT} 条 Anthropic/Claude REJECT"
fi

# 7. Actionable verdicts
echo ""
echo "============================================================"
echo "  切换判断结论"
echo "============================================================"
if [[ "${ANY_XINGYUN}" -eq 1 && "${XINGYUN_TUN_OK}" -eq 1 && "${DNS_OK}" -eq 1 && "${ANY_CLASH}" -eq 0 && "${SYS_PROXY_ON}" -eq 0 && "${EN0_LEAK}" -eq 0 ]]; then
  echo "  ▶ 切回星云后开 Claude：【绿灯安全】可以正常使用 Claude（建议若刚从断线恢复，仍重启一下旧的 claude/Desktop）。"
else
  echo "  ▶ 切回星云后开 Claude：【暂不可开 Claude】请先处理以上异常（退 Clash、关系统代理、等星云 TUN+172.18.0.2 就绪、清掉直连残留）。"
fi

NEED_QUIT=()
[[ -n "${CLAUDE_CLI_PIDS}" ]] && NEED_QUIT+=("claude CLI")
[[ -n "${CLAUDE_APP_PIDS}" ]] && NEED_QUIT+=("Claude Desktop")
[[ -n "${TM_PIDS}" ]] && NEED_QUIT+=("Token Monitor")
[[ -n "${XINGYUN_GUI}${ASTRAL_TUN}" ]] && NEED_QUIT+=("星云加速器")

if [[ "${#NEED_QUIT[@]}" -eq 0 ]]; then
  echo "  ▶ 现在切去 Clash 用其他 IP：【绿灯安全】可以直接打开 Clash Verge / FlClash。"
else
  echo "  ▶ 现在切去 Clash 前，请先彻底退出：${NEED_QUIT[*]}（并关掉 Chrome 里的 claude.ai 标签页）。"
fi
echo "============================================================"
