#!/usr/bin/env bash
# ==============================================================================
# maintenance.sh — Weekly DNS Fortress maintenance
#
# Run via cron weekly (Sunday 2:30am — after backup, before home-sync):
#   30 2 * * 0 $HOME/dns-fortress/scripts/maintenance.sh
#
# Tasks:
#   - Update Technitium blocklists (all 8 lists)
#   - Refresh root hints (Unbound forward reference)
#   - Pull latest container images + rolling restart if updated
#   - Prune Docker build cache + unused images (frees 10-18GB build cache)
#   - Flush Unbound cache (stale entries)
#   - Flush Linux swap (if > 60% used)
#   - Validate all layers still work after updates
# ==============================================================================

FORTRESS_DIR="$HOME/dns-fortress"
LOGFILE="$HOME/dns-fortress/logs/maintenance.log"
ROOT_HINTS_FILE="${FORTRESS_DIR}/unbound/root-zone/root.hints"
ROOT_HINTS_URL="https://www.internic.net/domain/named.root"

TS() { date '+%Y-%m-%d %H:%M:%S'; }
log()  { echo "[$(TS)] [INFO]  $*" | tee -a "$LOGFILE"; }
warn() { echo "[$(TS)] [WARN]  $*" | tee -a "$LOGFILE"; }
err()  { echo "[$(TS)] [ERROR] $*" | tee -a "$LOGFILE"; }
ok()   { echo "[$(TS)] [OK]    $*" | tee -a "$LOGFILE"; }

# ── DNS health check ──────────────────────────────────────────────────────────
test_dns() {
  local server="$1" port="${2:-53}"
  local r
  r=$(dig @"$server" -p "$port" cloudflare.com A +short +time=5 +tries=2 2>/dev/null | grep -v "^;" | head -1)
  [[ -n "$r" && "$r" != "0.0.0.0" ]]
}

cd "$FORTRESS_DIR" || { err "Cannot cd to $FORTRESS_DIR"; exit 1; }

log "══════════════════════════════════════════"
log "DNS Fortress weekly maintenance starting"
log "══════════════════════════════════════════"

# ── 1. Update blocklists ──────────────────────────────────────────────────────
log "Updating blocklists..."
if bash "${FORTRESS_DIR}/scripts/update-blocklists.sh" >> "$LOGFILE" 2>&1; then
  ok "Blocklists updated"
else
  warn "Blocklist update had issues — Technitium running?"
fi

# ── 2. Refresh root hints ─────────────────────────────────────────────────────
# Root hints are used if Unbound ever falls back to recursive mode
log "Refreshing root hints from internic.net..."
NEW_HINTS=$(mktemp)
if curl -sf --max-time 30 "$ROOT_HINTS_URL" -o "$NEW_HINTS" 2>/dev/null; then
  # Validate it looks like root hints (contains root NS records)
  if grep -q "A.ROOT-SERVERS.NET" "$NEW_HINTS" 2>/dev/null; then
    mv "$NEW_HINTS" "$ROOT_HINTS_FILE"
    ok "Root hints updated ($(wc -l < "$ROOT_HINTS_FILE") lines)"
    # Reload Unbound so it picks up new hints
    docker exec dns-unbound /opt/unbound/sbin/unbound-control reload >> "$LOGFILE" 2>&1 || true
  else
    warn "Root hints download looks corrupt — keeping existing"
    rm -f "$NEW_HINTS"
  fi
else
  warn "Root hints download failed — keeping existing"
  rm -f "$NEW_HINTS"
fi

# ── 3. Pull latest container images ──────────────────────────────────────────
log "Checking for container image updates..."
UPDATED_IMAGES=()
for service in technitium unbound dnscrypt tor; do
  image=$(docker compose config --format json 2>/dev/null | python3 -c "
import sys,json
cfg=json.load(sys.stdin)
svc=cfg.get('services',{}).get('$service',{})
print(svc.get('image',''))
" 2>/dev/null)
  [[ -z "$image" ]] && continue

  old_digest=$(docker inspect "$image" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
  docker pull "$image" >> "$LOGFILE" 2>&1
  new_digest=$(docker inspect "$image" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")

  if [[ "$old_digest" != "$new_digest" && -n "$new_digest" ]]; then
    log "Image updated: $image"
    UPDATED_IMAGES+=("$service")
  fi
done

# Rolling restart only for updated images
if [[ ${#UPDATED_IMAGES[@]} -gt 0 ]]; then
  log "Rolling restart for updated images: ${UPDATED_IMAGES[*]}"
  docker compose up -d >> "$LOGFILE" 2>&1
  sleep 30
  # Re-apply Technitium config if it was in the updated set
  if printf '%s\n' "${UPDATED_IMAGES[@]}" | grep -q "technitium"; then
    log "Technitium image updated — re-applying config..."
    bash "${FORTRESS_DIR}/scripts/technitium-setup.sh" --keep-canary >> "$LOGFILE" 2>&1
  fi
  ok "Rolling restart complete"
else
  ok "All images up to date — no restart needed"
fi

# ── 4. Flush Unbound cache ────────────────────────────────────────────────────
log "Flushing Unbound cache..."
if docker exec dns-unbound /opt/unbound/sbin/unbound-control flush_zone . >> "$LOGFILE" 2>&1 && \
   docker exec dns-unbound /opt/unbound/sbin/unbound-control flush_infra all >> "$LOGFILE" 2>&1; then
  ok "Unbound cache flushed"
else
  warn "Unbound cache flush failed (container restarted?)"
fi

# ── 5. Docker build cache prune ───────────────────────────────────────────────
log "Pruning Docker build cache..."
BEFORE=$(docker system df 2>/dev/null | grep "Build Cache" | awk '{print $4}')
docker builder prune -f >> "$LOGFILE" 2>&1
AFTER=$(docker system df 2>/dev/null | grep "Build Cache" | awk '{print $4}')
ok "Build cache: ${BEFORE} → ${AFTER}"

# Also remove dangling images (untagged leftover layers)
DANGLING=$(docker images -f "dangling=true" -q 2>/dev/null | wc -l)
if [[ $DANGLING -gt 0 ]]; then
  docker image prune -f >> "$LOGFILE" 2>&1
  ok "Pruned $DANGLING dangling images"
fi

# ── 6. Flush swap if > 60% used ───────────────────────────────────────────────
SWAP_TOTAL=$(free | awk '/Swap:/ {print $2}')
SWAP_USED=$(free | awk '/Swap:/ {print $3}')
if [[ $SWAP_TOTAL -gt 0 ]]; then
  SWAP_PCT=$(( SWAP_USED * 100 / SWAP_TOTAL ))
  if [[ $SWAP_PCT -gt 60 ]]; then
    log "Swap at ${SWAP_PCT}% — flushing..."
    # swapoff/swapon flushes pages back to RAM and clears swap
    if swapoff -a && swapon -a 2>/dev/null; then
      ok "Swap flushed (was ${SWAP_PCT}%)"
    else
      warn "Swap flush requires root — skipping (run: sudo swapoff -a && sudo swapon -a)"
    fi
  else
    ok "Swap at ${SWAP_PCT}% — no flush needed"
  fi
fi

# ── 7. Final health validation ────────────────────────────────────────────────
log "Validating all layers post-maintenance..."
FAIL=0
test_dns "127.0.0.1" 53  && ok "Technitium :53 ✓"      || { err "Technitium :53 FAIL"; FAIL=1; }
test_dns "127.0.0.1" 5335     && ok "Unbound :5335 ✓"       || { err "Unbound :5335 FAIL"; FAIL=1; }
test_dns "127.0.0.1" 5300     && ok "DNSCrypt :5300 ✓"      || { err "DNSCrypt :5300 FAIL"; FAIL=1; }
nc -z 127.0.0.1 9050 2>/dev/null && ok "Tor :9050 ✓"        || { warn "Tor :9050 not ready yet (may still be bootstrapping)"; }

# Quick DoT sanity check with kdig
if command -v kdig >/dev/null 2>&1; then
  r=$(kdig @127.0.0.1 -p 853 +tls cloudflare.com A +short 2>/dev/null | head -1)
  [[ -n "$r" ]] && ok "DoT :853 ✓ ($r)" || err "DoT :853 FAIL"
fi

if [[ $FAIL -eq 0 ]]; then
  log "Maintenance complete — all layers healthy"
else
  err "Maintenance complete — some layers failed, check log: $LOGFILE"
  # Kick the watchdog to auto-heal
  bash "${FORTRESS_DIR}/scripts/watchdog.sh"
fi

log "══════════════════════════════════════════"

# Trim log to last 2000 lines
if [[ -f "$LOGFILE" ]]; then
  tail -n 2000 "$LOGFILE" > "${LOGFILE}.tmp" && mv "${LOGFILE}.tmp" "$LOGFILE"
fi
