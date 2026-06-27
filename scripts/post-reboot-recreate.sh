#!/usr/bin/env bash
# ==============================================================================
# post-reboot-recreate.sh — Republish Technitium's host ports after a reboot
#
# Why this exists:
#   Technitium publishes ports to SPECIFIC host IPs — the LAN IP
#   (127.0.0.1) and the Tailscale IP (${TAILSCALE_IP:-127.0.0.1}). When one of those
#   interfaces isn't up at the moment Docker (re)starts the container, the
#   bind to that IP fails and the port never gets published — Technitium ends
#   up alive inside the container but dead on the host. `docker restart` does
#   not fix it; only a compose recreate republishes ports.
#
#   Two situations trigger this:
#     1. The nightly router reboot at 00:00 — the LAN IP flaps mid-run.
#     2. A cold boot of the host — Docker waits for network-online, but
#        tailscale0 comes up LATER, so the Tailscale bind can lose the race.
#
# Run from cron BOTH ways:
#     @reboot            (heals a cold boot as soon as the IPs are up)
#     4 0 * * *          (heals the nightly router reboot)
#
# Safety: we only recreate once EVERY bound IP is present. If a bound IP never
# shows (e.g. Tailscale deliberately down), we DON'T recreate — a recreate
# would just fail the bind and take Technitium fully offline. We log and bail,
# and the 5-minute watchdog becomes the backstop.
# ==============================================================================

FORTRESS_DIR="$HOME/dns-fortress"
LOGFILE="$HOME/dns-fortress/logs/watchdog.log"
LAN_IP="127.0.0.1"
TS_IP="${TAILSCALE_IP:-127.0.0.1}"      # Tailscale — Technitium also binds this

TS() { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(TS)] [REBOOT] $*" | tee -a "$LOGFILE"; }

cd "$FORTRESS_DIR" || { log "ERROR: cannot cd to $FORTRESS_DIR"; exit 1; }

has_ip() { ip -4 addr show 2>/dev/null | grep -qw "$1"; }

# ── 1. Wait for the Docker daemon (cold boot: cron @reboot can beat dockerd) ──
for i in $(seq 1 30); do
  docker info >/dev/null 2>&1 && break
  [[ $i -eq 30 ]] && { log "ERROR: Docker daemon not ready after 150s — bailing"; exit 1; }
  sleep 5
done

# ── 2. Wait for BOTH bound IPs (LAN required; Tailscale required because the ──
#       compose hard-binds it). Up to ~3 min; DHCP + tailscaled can be slow.
LAN_OK=0; TS_OK=0
for i in $(seq 1 18); do
  has_ip "$LAN_IP" && LAN_OK=1
  has_ip "$TS_IP"  && TS_OK=1
  [[ $LAN_OK -eq 1 && $TS_OK -eq 1 ]] && { log "LAN ($LAN_IP) + Tailscale ($TS_IP) up after $((i*10))s"; break; }
  sleep 10
done

# ── 3. Only recreate when every bound IP exists — otherwise the bind fails ────
#       and we'd take Technitium fully offline. Bail safely instead.
if [[ $LAN_OK -ne 1 ]]; then
  log "ERROR: LAN IP $LAN_IP never appeared — not recreating (watchdog will retry)"; exit 1
fi
if [[ $TS_OK -ne 1 ]]; then
  log "WARN: Tailscale IP $TS_IP absent — NOT recreating (would fail the Tailscale bind and"
  log "      kill Technitium). Bring Tailscale up, or drop the 100.x port lines from compose."
  exit 1
fi

log "Recreating Technitium to republish ports..."
docker compose up -d --force-recreate technitium >> "$LOGFILE" 2>&1
sleep 12

# ── 4. Verify ports actually came back ────────────────────────────────────────
if [[ -n "$(docker port dns-technitium 2>/dev/null)" ]]; then
  r=$(dig @"$LAN_IP" cloudflare.com A +short +time=3 +tries=1 2>/dev/null | grep -v '^;' | head -1)
  if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
    log "OK: Technitium recreated, :53 resolving on $LAN_IP ($r)"
  else
    log "WARN: ports published but :53 not resolving yet — watchdog will recheck in <5 min"
  fi
else
  log "ERROR: ports STILL not published after recreate — watchdog will escalate"
fi
