#!/bin/bash
#
# Healthcheck for the UnderCroft Mac.
#
# Verifies the launchd agents, the OrbStack/Docker containers and the local and
# public HTTP endpoints that make up this machine's always-on services. Prints
# one line per check and exits non-zero if anything is down.
#
# Usage:  bash .trae/skills/healthcheck/scripts/healthcheck.sh
# Exit:   0 = every service up, 1 = at least one down.
#
# Read-only: it never starts, stops or repairs anything.

set -u

REPO=$(cd "$(dirname "$0")/../../../.." && pwd)
NOW=$(date +%s)
FAILED=0
WARNED=0

pass() { printf '  ok    %s\n' "$1"; }
warn() { printf '  WARN  %s\n' "$1"; WARNED=$((WARNED + 1)); }
fail() { printf '  FAIL  %s\n' "$1"; FAILED=$((FAILED + 1)); }
section() { printf '\n%s\n' "$1"; }

human_age() {
  local s=$1
  if [ "$s" -lt 3600 ]; then printf '%dm' $((s / 60))
  elif [ "$s" -lt 86400 ]; then printf '%dh%02dm' $((s / 3600)) $(((s % 3600) / 60))
  else printf '%dd%02dh' $((s / 86400)) $(((s % 86400) / 3600))
  fi
}

# --- host -------------------------------------------------------------------
section "Host"
# kern.boottime prints e.g. "{ sec = 1798058493, usec = 854278 }".  Take the
# FIRST "sec = N" — a greedy match reaches the "sec = " inside "usec = " and
# yields the microseconds instead.
BOOT=$(sysctl -n kern.boottime | grep -o 'sec = [0-9]*' | head -n1 | grep -o '[0-9]*')
UP=$((NOW - BOOT))
printf '  up %s since %s\n' "$(human_age "$UP")" "$(date -r "$BOOT" '+%Y-%m-%d %H:%M')"

# --- launchd agents ---------------------------------------------------------
# label|want|note.  want=running -> a live PID (KeepAlive daemon);
# want=loaded -> present in launchctl (calendar timer, idle between runs).
section "launchd agents"
AGENTS=(
  "com.undercroft.hanchu-proxy|running|Hanchu battery/SoC proxy on :8788"
  "com.undercroft.photo-review|running|photo review web app on :8799"
  "com.undercroft.photo-scanner|running|photo scanner web app on :8765"
  "com.undercroft.immich-tunnel|running|Cloudflare tunnel for Immich"
  "com.undercroft.energy-sample|loaded|SoC sample at 16:00, 19:00, 23:25"
  "com.undercroft.energy-awake|loaded|caffeinate hold 19:00-23:30"
  "com.undercroft.immich-backup|loaded|Immich backup daily at 13:00"
)
for entry in "${AGENTS[@]}"; do
  IFS='|' read -r label want note <<< "$entry"
  read -r pid status <<< "$(launchctl list | awk -v L="$label" '$3 == L {print $1, $2}')"
  if [ -z "${pid:-}" ]; then
    fail "$label not loaded ($note)"
  elif [ "$want" = running ] && [ "$pid" = "-" ]; then
    fail "$label loaded but not running, last exit ${status:-?} ($note)"
  else
    pass "$label ($note)"
  fi
done

# The sampler is the one job whose silence cannot be recovered: Hanchu keeps no
# history, so an unsampled slot is lost. Check the log, not just the timer.
LOG="$REPO/tools/energy-sample/launchd.log"
if [ -f "$LOG" ]; then
  age=$((NOW - $(stat -f %m "$LOG")))
  last=$(grep -o '"captured_at":"[^"]*"' "$LOG" 2>/dev/null | tail -n1 | sed 's/.*:"//; s/"$//')
  if [ "$age" -gt 93600 ]; then
    fail "energy-sample: no sample for $(human_age "$age") (last ${last:-none})"
  else
    pass "energy-sample: last sample ${last:-unknown} ($(human_age "$age") ago)"
  fi
fi

BLOG="$HOME/Documents/Immich/backup.log"
if [ -f "$BLOG" ]; then
  age=$((NOW - $(stat -f %m "$BLOG")))
  if [ "$age" -gt 93600 ]; then
    fail "immich-backup: no backup for $(human_age "$age")"
  else
    pass "immich-backup: last run $(human_age "$age") ago"
  fi
fi

# --- Docker / OrbStack ------------------------------------------------------
section "Docker containers (OrbStack)"
if ! command -v docker >/dev/null 2>&1; then
  fail "docker CLI not found — is OrbStack installed?"
elif ! docker info >/dev/null 2>&1; then
  fail "Docker daemon not responding — is OrbStack running?"
else
  RUNNING=$(docker ps --format '{{.Names}}|{{.Status}}')
  for c in immich_server immich_postgres immich_machine_learning immich_redis; do
    line=$(printf '%s\n' "$RUNNING" | awk -F'|' -v N="$c" '$1 == N {print $2}')
    case "$line" in
      "") fail "$c not running" ;;
      *unhealthy*) fail "$c $line" ;;
      *) pass "$c ($line)" ;;
    esac
  done
fi

# --- HTTP endpoints ---------------------------------------------------------
# expect = a code, or "any" (reachable is enough — the Hanchu proxy answers 400
# without credentials, which still proves it is up).
check_http() {
  local name=$1 url=$2 expect=$3 code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "$url" 2>/dev/null)
  if [ -z "$code" ] || [ "$code" = "000" ]; then
    fail "$name — no response from $url"
  elif [ "$expect" = any ] || [ "$code" = "$expect" ]; then
    pass "$name (HTTP $code)"
  else
    fail "$name — $url returned HTTP $code, expected $expect"
  fi
}

section "Local HTTP"
check_http "Immich"            "http://127.0.0.1:2283/"       200
check_http "photo-scanner"     "http://127.0.0.1:8765/"       200
check_http "photo-review"      "http://127.0.0.1:8799/"       200
check_http "Hanchu proxy"      "http://127.0.0.1:8788/hanchu" any

section "Public endpoints"
check_http "Immich via tunnel" "https://immich.undercroftvault.com"   200
check_http "energy dashboard"  "https://energy-dashboard-708.pages.dev" 200

# --- summary ----------------------------------------------------------------
printf '\n'
if [ "$FAILED" -eq 0 ]; then
  printf 'All checks passed'
  [ "$WARNED" -gt 0 ] && printf ' with %d warning(s)' "$WARNED"
  printf '.\n'
else
  printf '%d check(s) failed' "$FAILED"
  [ "$WARNED" -gt 0 ] && printf ', %d warning(s)' "$WARNED"
  printf '.\n'
fi
exit $((FAILED > 0))
