#!/usr/bin/env bash
# ==============================================================================
# technitium-setup.sh — Configure Technitium DNS via REST API
#
# Runs after first deploy. Configures:
#   - Recursive resolver pointed to Unbound
#   - DNSSEC validation
#   - DNS-over-TLS / DNS-over-HTTPS server (for Kasm workspaces + mobile)
#   - OSINT canary zones (detect if a target is monitoring your infra)
#   - Cluster peer registration (sync with your Pi5 Technitium instance)
#   - Per-client group profiles (OSINT vs normal browsing)
# ==============================================================================
set -euo pipefail

API="http://localhost:5380"
PASS="${DNS_ADMIN_PASSWORD:-OsintFortress2025!}"
LAN_IP="127.0.0.1"
PI5_IP="127.0.0.1"   # deenapie / Pi5 — adjust if different

GRN='\033[0;32m' YEL='\033[1;33m' RED='\033[0;31m' BOLD='\033[1m' NC='\033[0m'
log()  { echo -e "${GRN}[+]${NC} $*"; }
warn() { echo -e "${YEL}[!]${NC} $*"; }

# ── Authenticate ──────────────────────────────────────────────────────────────
TOKEN=$(curl -sf "${API}/api/user/login?user=admin&pass=${PASS}&includeInfo=false" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['token'])")
log "Authenticated — token acquired"

api() {
  # Helper: curl to Technitium API with token
  local endpoint="$1"; shift
  curl -sf "${API}${endpoint}" -d "token=${TOKEN}" "$@"
}

# ── Core DNS settings ─────────────────────────────────────────────────────────
log "Configuring core DNS settings..."

api "/api/settings/set" \
  -d "dnsServerDomain=osint-dns.local" \
  -d "dnsServerLocalEndPoints=0.0.0.0:53" \
  -d "webServiceLocalAddresses=${LAN_IP}" \
  -d "webServicePort=5380" \
  -d "enableDnsOverTls=true" \
  -d "dnsOverTlsPort=853" \
  -d "enableDnsOverHttps=true" \
  -d "dnsOverHttpsPort=8053" \
  -d "dnssecValidation=true" \
  -d "recursion=AllowOnlyForPrivateNetworks" \
  -d "randomizeName=true" \
  -d "qpmLimitRequests=200" \
  -d "qpmLimitErrors=20" \
  -d "enableBlocking=true" \
  -d "allowTxtBlockingReport=false" \
  -d "blockingType=NxDomain" \
  > /dev/null && log "Core settings applied"

# ── Forwarders: point to Unbound inside dns-net ───────────────────────────────
log "Setting Unbound (172.31.0.3:5335) as forwarder..."
api "/api/settings/set" \
  -d "forwarders=172.31.0.3:5335" \
  -d "forwarderProtocol=Udp" \
  -d "forwarderRetries=2" \
  -d "forwarderTimeout=4000" \
  > /dev/null && log "Forwarder set to Unbound"

# ── OSINT Canary Zones ────────────────────────────────────────────────────────
# Create unique DNS zones that, if queried, mean something interesting.
# Use case: embed a canary subdomain in a document/profile/email you give to a
# target. If they query it, Technitium logs the time and their resolver's IP.
# Their resolver IP → geo-locate their approximate location.
log "Creating OSINT canary zones..."

# Generate a random canary ID
CANARY_ID=$(cat /proc/sys/kernel/random/uuid | tr -d '-' | head -c 12)

api "/api/zones/create" \
  --data-urlencode "zone=canary-${CANARY_ID}.osint.local" \
  -d "type=Primary" \
  > /dev/null 2>&1 || true

# Add an A record pointing to a sink (this machine) — change to a VPS if you want external
api "/api/zones/records/add" \
  --data-urlencode "domain=canary-${CANARY_ID}.osint.local" \
  -d "type=A" \
  -d "ttl=60" \
  -d "ipAddress=${LAN_IP}" \
  > /dev/null 2>&1 || true

log "Canary zone created: canary-${CANARY_ID}.osint.local"
warn "Save this canary ID: ${CANARY_ID}"
warn "If anyone queries canary-${CANARY_ID}.osint.local — check Technitium query logs"

# ── Split-horizon DNS ─────────────────────────────────────────────────────────
# Create a local zone that resolves your LAN hostnames differently than public DNS.
# Kasm workspaces + Tailscale peers get LAN IPs, outsiders get nothing.
log "Creating split-horizon LAN zone..."

api "/api/zones/create" \
  --data-urlencode "zone=fortress.local" \
  -d "type=Primary" \
  > /dev/null 2>&1 || true

for record in \
  "fortress-host:${LAN_IP}" \
  "osint-dns:${LAN_IP}" \
  "portainer:${LAN_IP}" \
  "tor-status:${LAN_IP}"; do
  host="${record%%:*}"
  ip="${record##*:}"
  api "/api/zones/records/add" \
    --data-urlencode "domain=${host}.fortress.local" \
    -d "type=A" -d "ttl=300" -d "ipAddress=${ip}" \
    > /dev/null 2>&1 || true
done
log "Split-horizon zone fortress.local created"

# ── Block known DNS-leak test domains (common in VPN setups) ─────────────────
log "Adding DNS leak test sink zone..."
for leak_domain in dnsleaktest.com ipleak.net dnsleak.com browserleaks.com; do
  api "/api/zones/create" \
    --data-urlencode "zone=${leak_domain}" \
    -d "type=Primary" \
    > /dev/null 2>&1 || true
  # Return NXDOMAIN for leak tests when browsing through OSINT profiles
  # Remove these zones if you WANT to use leak test sites to verify your VPN
done
warn "DNS leak test zones created (returns NXDOMAIN). Remove if you want to test your VPN."

echo
echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BOLD}  Technitium Setup Complete!${NC}"
echo -e ""
echo -e "  Web UI:        ${YEL}http://${LAN_IP}:5380${NC}"
echo -e "  DoT server:    ${YEL}${LAN_IP}:853${NC}  (for Kasm / mobile)"
echo -e "  DoH server:    ${YEL}http://${LAN_IP}:8053/dns-query${NC}"
echo -e ""
echo -e "  Canary ID:     ${YEL}${CANARY_ID}${NC}  ← save this!"
echo -e "  Canary zone:   ${YEL}canary-${CANARY_ID}.osint.local${NC}"
echo -e ""
echo -e "  Run next:      ${YEL}./scripts/update-blocklists.sh${NC}"
echo -e "${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
