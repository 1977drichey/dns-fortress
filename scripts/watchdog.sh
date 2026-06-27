#!/usr/bin/env bash
# ==============================================================================
# watchdog.sh — DNS Fortress health monitor + auto-healer
#
# Tests all four DNS layers every run. If a layer is down:
#   1. Restarts the relevant container
#   2. Waits for it to stabilize
#   3. Re-runs setup if Technitium was restarted (restores cert/zones)
#   4. Logs everything to $HOME/dns-fortress/logs/watchdog.log
#
# Designed to run via cron every 5 minutes:
#   */5 * * * * $HOME/dns-fortress/scripts/watchdog.sh
# ==============================================================================

FORTRESS_DIR="$HOME/dns-fortress"
LOGFILE="$HOME/dns-fortress/logs/watchdog.log"
MAX_LOG_LINES=5000    # rotate when log exceeds this

TS() { date '+%Y-%m-%d %H:%M:%S'; }
log()  { echo "[$(TS)] [INFO]  $*" | tee -a "$LOGFILE"; }
warn() { echo "[$(TS)] [WARN]  $*" | tee -a "$LOGFILE"; }
err()  { echo "[$(TS)] [ERROR] $*" | tee -a "$LOGFILE"; }
ok()   { echo "[$(TS)] [OK]    $*" >> "$LOGFILE"; }

# Rotate log if too large
if [[ -f "$LOGFILE" ]]; then
  lines=$(wc -l < "$LOGFILE")
  if [[ $lines -gt $MAX_LOG_LINES ]]; then
    tail -n $((MAX_LOG_LINES / 2)) "$LOGFILE" > "${LOGFILE}.tmp" && mv "${LOGFILE}.tmp" "$LOGFILE"
    log "Log rotated (was ${lines} lines)"
  fi
fi

# ── DNS layer test ─────────────────────────────────────────────────────────────
# Returns 0 (healthy) or 1 (down). Retries up to 3x before declaring down so a
# single slow/cold query can't trigger a needless restart. (Learned the hard way:
# one flaky probe → restart → broken port-publish → 784 restarts in a day. Oops.)
test_dns() {
  local server="$1" port="${2:-53}"
  local r attempt
  for attempt in 1 2 3; do
    r=$(dig @"$server" -p "$port" cloudflare.com A +short +time=3 +tries=1 2>/dev/null | grep -v "^;" | head -1)
    [[ -n "$r" && "$r" != "0.0.0.0" && "$r" != "127.0.0.1" ]] && return 0
    sleep 2
  done
  return 1
}

# ── Restart a container and wait for health ────────────────────────────────────
# Plain `docker restart` preserves config but does NOT always re-establish host
# port publishing — if the container's NetworkSettings.Ports comes back empty,
# :53 is dead on the host no matter how many times you restart. So we restart,
# then VERIFY ports actually published; if not, escalate to a compose recreate
# which rebuilds port mappings authoritatively.
restart_container() {
  local name="$1" wait="${2:-20}"
  warn "Restarting ${name}..."
  docker restart "$name" >> "$LOGFILE" 2>&1
  sleep "$wait"

  # If this is Technitium and host ports didn't come back, escalate.
  if [[ "$name" == "dns-technitium" ]]; then
    if [[ -z "$(docker port dns-technitium 2>/dev/null)" ]]; then
      err "${name} restarted but host ports are NOT published — escalating to compose recreate"
      ( cd "$FORTRESS_DIR" && docker compose up -d --force-recreate "${name#dns-}" ) >> "$LOGFILE" 2>&1
      sleep "$wait"
    fi
  fi
}

cd "$FORTRESS_DIR" || { err "Cannot cd to $FORTRESS_DIR"; exit 1; }

TECHNITIUM_RESTARTED=0
ANY_FAILURE=0

# ── Layer 1: Technitium :53 ────────────────────────────────────────────────────
if test_dns "127.0.0.1" 53; then
  ok "Technitium :53 healthy"
else
  warn "Technitium :53 DOWN"
  ANY_FAILURE=1
  restart_container "dns-technitium" 25
  if test_dns "127.0.0.1" 53; then
    log "Technitium recovered after restart"
    TECHNITIUM_RESTARTED=1
  else
    err "Technitium STILL DOWN after restart — check logs: docker logs dns-technitium"
  fi
fi

# ── Layer 2: Unbound :5335 ────────────────────────────────────────────────────
if test_dns "127.0.0.1" 5335; then
  ok "Unbound :5335 healthy"
else
  warn "Unbound :5335 DOWN"
  ANY_FAILURE=1
  restart_container "dns-unbound" 25
  # Technitium depends on Unbound — restart it too so it re-connects
  restart_container "dns-technitium" 25
  if test_dns "127.0.0.1" 5335; then
    log "Unbound recovered after restart"
    TECHNITIUM_RESTARTED=1
  else
    err "Unbound STILL DOWN after restart"
  fi
fi

# ── Layer 3: DNSCrypt :5300 ────────────────────────────────────────────────────
if test_dns "127.0.0.1" 5300; then
  ok "DNSCrypt :5300 healthy"
else
  warn "DNSCrypt :5300 DOWN"
  ANY_FAILURE=1
  restart_container "dns-dnscrypt" 15
  if test_dns "127.0.0.1" 5300; then
    log "DNSCrypt recovered after restart"
  else
    err "DNSCrypt STILL DOWN after restart"
  fi
fi

# ── Layer 4: Tor SOCKS5 :9050 ─────────────────────────────────────────────────
if nc -z 127.0.0.1 9050 2>/dev/null; then
  ok "Tor SOCKS5 :9050 healthy"
else
  warn "Tor SOCKS5 :9050 DOWN"
  ANY_FAILURE=1
  restart_container "dns-tor" 35
  if nc -z 127.0.0.1 9050 2>/dev/null; then
    log "Tor recovered after restart"
  else
    err "Tor STILL DOWN after restart (Tor bootstrap takes ~60s, may self-recover)"
  fi
fi

# ── Re-apply Technitium config if it was restarted ────────────────────────────
# Restores DoT cert, canary zones, custom blocked zones, forwarder
if [[ $TECHNITIUM_RESTARTED -eq 1 ]]; then
  log "Technitium was restarted — re-applying config..."
  if bash "${FORTRESS_DIR}/scripts/technitium-setup.sh" --keep-canary >> "$LOGFILE" 2>&1; then
    log "Technitium config restored successfully"
  else
    err "Technitium setup failed after restart — check logs"
  fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────
if [[ $ANY_FAILURE -eq 0 ]]; then
  ok "All layers healthy"
else
  warn "Watchdog cycle complete — check log for details: $LOGFILE"
fi
