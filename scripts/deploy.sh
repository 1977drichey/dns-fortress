#!/usr/bin/env bash
# ==============================================================================
# deploy.sh — OSINT Fortress DNS Stack — First-time deploy & setup
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_DIR="$(dirname "$SCRIPT_DIR")"
LAN_IP="127.0.0.1"
TAILSCALE_IP=$(tailscale ip -4 2>/dev/null || echo "")

GRN='\033[0;32m'
YEL='\033[1;33m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

log()  { echo -e "${GRN}[+]${NC} $*"; }
warn() { echo -e "${YEL}[!]${NC} $*"; }
err()  { echo -e "${RED}[✗]${NC} $*"; exit 1; }

echo -e "\n${BOLD}OSINT Fortress DNS Stack — Deploy${NC}\n"

# ── Check dependencies ────────────────────────────────────────────────────────
command -v docker &>/dev/null || err "Docker not found"
command -v dig    &>/dev/null || warn "dig not found — apt install dnsutils"

# ── Check port 53 ────────────────────────────────────────────────────────────
if ss -tlnpu 2>/dev/null | grep -q ':53 '; then
  warn "Something is already listening on port 53!"
  ss -tlnpu | grep ':53 '
  echo
  warn "If it's systemd-resolved, disable it first:"
  warn "  sudo systemctl stop systemd-resolved"
  warn "  sudo systemctl disable systemd-resolved"
  read -rp "Continue anyway? (y/N): " yn
  [[ "${yn,,}" == "y" ]] || exit 1
fi

# ── Download root hints ───────────────────────────────────────────────────────
log "Downloading IANA root hints..."
mkdir -p "$COMPOSE_DIR/unbound/root-zone"
curl -fsSL https://www.internic.net/domain/named.cache \
  -o "$COMPOSE_DIR/unbound/root-zone/root.hints" \
  && log "Root hints saved" \
  || warn "Could not download root hints — Unbound will use built-in copy"

# ── Create empty blocklist for dnscrypt if not present ───────────────────────
touch "$COMPOSE_DIR/dnscrypt/blocklist.txt"

# ── Tailscale binding ─────────────────────────────────────────────────────────
if [[ -n "$TAILSCALE_IP" ]]; then
  log "Tailscale IP detected: $TAILSCALE_IP"
  warn "To serve DNS to your whole Tailscale mesh, add these lines to docker-compose.yml"
  warn "under technitium → ports:"
  echo "      - \"${TAILSCALE_IP}:53:53/udp\""
  echo "      - \"${TAILSCALE_IP}:53:53/tcp\""
  echo
  warn "Then in Tailscale admin console → DNS → Add nameserver → ${TAILSCALE_IP}"
  warn "Enable 'Override local DNS' to push it to all Tailscale peers."
fi

# ── Pull images ───────────────────────────────────────────────────────────────
log "Pulling images..."
cd "$COMPOSE_DIR"
docker compose pull

# ── Start the stack ───────────────────────────────────────────────────────────
log "Starting DNS Fortress stack..."
docker compose up -d

# ── Wait for Technitium ───────────────────────────────────────────────────────
log "Waiting for Technitium to be ready..."
for i in $(seq 1 30); do
  if curl -sf "http://localhost:5380/api/user/login?token=" &>/dev/null; then
    break
  fi
  sleep 2
  echo -n "."
done
echo

# ── Health checks ─────────────────────────────────────────────────────────────
log "Running health checks..."

echo -n "  Technitium web UI... "
curl -sf "http://localhost:5380/api/user/login?token=" &>/dev/null \
  && echo -e "${GRN}OK${NC}" || echo -e "${RED}FAIL${NC}"

echo -n "  Unbound (via docker exec)... "
docker exec dns-unbound drill @127.0.0.1 -p 5335 cloudflare.com &>/dev/null \
  && echo -e "${GRN}OK${NC}" || echo -e "${RED}FAIL — check: docker logs dns-unbound${NC}"

echo -n "  Technitium DNS :53... "
dig @"$LAN_IP" -p 53 cloudflare.com +short +time=3 &>/dev/null \
  && echo -e "${GRN}OK${NC}" || echo -e "${RED}FAIL${NC}"

echo -n "  DNSCrypt :5300... "
sleep 10  # dnscrypt needs time to fetch resolver list
dig @127.0.0.1 -p 5300 cloudflare.com +short +time=10 &>/dev/null \
  && echo -e "${GRN}OK${NC}" || echo -e "${YEL}PENDING — try again in 30s${NC}"

echo -n "  Tor SOCKS :9050... "
curl -sf --socks5 127.0.0.1:9050 --max-time 15 https://check.torproject.org/api/ip 2>/dev/null \
  | python3 -c "import sys,json; d=json.load(sys.stdin); print('OK — Tor exit: '+d['IP'] if d.get('IsTor') else 'NOT TOR')" \
  || echo -e "${YEL}PENDING — Tor is bootstrapping, wait 60s${NC}"

echo
echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BOLD}  Next steps:${NC}"
echo -e "  1. Open Technitium web UI: ${YEL}http://${LAN_IP}:5380${NC}"
echo -e "     Password: ${YEL}OsintFortress2025!${NC} (change immediately)"
echo -e "  2. In Technitium → Settings → General → Enable recursion"
echo -e "  3. Add Hagezi Pro++ blocklist (see SETUP.md)"
echo -e "  4. Point your Kasm workspaces DNS to ${YEL}${LAN_IP}${NC}"
echo -e "  5. Point Tailscale custom DNS to ${YEL}${TAILSCALE_IP:-<your tailscale IP>}${NC}"
echo -e "  6. Test: ${YEL}./scripts/osint-query.sh google.com${NC}"
echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
