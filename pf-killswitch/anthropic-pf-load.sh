#!/bin/sh
set -eu

ANCHOR_NAME="com.local.anthropic-killswitch"
ANCHOR_FILE="/etc/pf.anchors/${ANCHOR_NAME}"
PF_CONF="/etc/pf.conf"
TOKEN_FILE="/var/run/anthropic-pf-killswitch.token"
PFCTL="/sbin/pfctl"

test -s "${ANCHOR_FILE}" || exit 0

# Self-healing guard: if a macOS update resets /etc/pf.conf, re-insert our anchor safely.
if ! /usr/bin/grep -qxF "anchor \"${ANCHOR_NAME}\"" "${PF_CONF}" 2>/dev/null; then
  TMP_PF="$(/usr/bin/mktemp /tmp/pf.conf.anthropic.XXXXXX)"
  trap 'rm -f "${TMP_PF}"' EXIT

  /usr/bin/awk -v anchor_name="${ANCHOR_NAME}" -v anchor_file="${ANCHOR_FILE}" '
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

  "${PFCTL}" -nf "${TMP_PF}"
  /bin/cp "${TMP_PF}" "${PF_CONF}"
  /bin/chmod 644 "${PF_CONF}"
  /usr/sbin/chown root:wheel "${PF_CONF}"
fi

# Reload PF rules WITHOUT flushing states (-F states) so active utun4 connections stay intact.
"${PFCTL}" -f "${PF_CONF}" >/dev/null 2>&1 || "${PFCTL}" -f "${PF_CONF}"

# Ensure PF is enabled and record our reference token for clean rollback.
PF_ENABLED=0
if "${PFCTL}" -s info 2>/dev/null | /usr/bin/grep -q "Status: Enabled"; then
  PF_ENABLED=1
fi

if [ ! -s "${TOKEN_FILE}" ] || [ "${PF_ENABLED}" -eq 0 ]; then
  ENABLE_OUT="$("${PFCTL}" -E 2>&1 || true)"
  TOKEN="$(printf '%s\n' "${ENABLE_OUT}" | /usr/bin/awk -F': ' '/Token/ {print $2; exit}' | /usr/bin/tr -d '[:space:]')"
  if [ -n "${TOKEN}" ]; then
    /usr/bin/umask 077
    printf '%s\n' "${TOKEN}" > "${TOKEN_FILE}"
    /bin/chmod 600 "${TOKEN_FILE}"
  fi
fi
