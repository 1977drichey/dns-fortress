#!/usr/bin/env bash
# ==============================================================================
# update-blocklists.sh — Push Hagezi blocklists to Technitium via REST API
# Technitium v14 uses /api/settings/set with blockListUrls array
#
# Blocklist strategy for OSINT:
#   Pro++      — Aggressive ads/trackers (481K+ domains), very stable
#   TIF        — Threat intelligence: malware, C2, phishing feeds
#   Fake       — Scam and phishing domains
#   NRD-14d    — Newly Registered Domains (14 days) — OSINT gold:
#                new throwaway domains = phishing infra, C2, fraud
#   Native     — OS-level telemetry (Windows, Android, Apple, Samsung)
#   OISD Big   — Comprehensive alternative/backup list
#
# Deliberately NOT included:
#   DoH/VPN/TOR Bypass — we NEED to resolve Tor/VPN/DoH infrastructure for OSINT
# ==============================================================================

API="http://localhost:5380"
GRN='\033[0;32m' YEL='\033[1;33m' RED='\033[0;31m' BOLD='\033[1m' NC='\033[0m'

log()  { echo -e "${GRN}[+]${NC} $*"; }
warn() { echo -e "${YEL}[!]${NC} $*"; }
err()  { echo -e "${RED}[✗]${NC} $*"; }

# ── Get API token ─────────────────────────────────────────────────────────────
PASS="${DNS_ADMIN_PASSWORD:-OsintFortress2025!}"
TOKEN=$(curl -sf "${API}/api/user/login?user=admin&pass=${PASS}&includeInfo=false" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['token'])" 2>/dev/null)

if [[ -z "$TOKEN" ]]; then
  err "Could not authenticate with Technitium. Is the stack running?"
  err "  docker ps --filter name=dns-technitium"
  exit 1
fi
log "Authenticated with Technitium"

# ── Build URL list ─────────────────────────────────────────────────────────────
LISTS=(
  "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/pro.plus.txt"
  "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/tif.txt"
  "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/fake.txt"
  "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/nrd-14day.txt"
  "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/native.multi.txt"
  "https://big.oisd.nl"
)

# ── Push all lists in one API call (Technitium v14 format) ────────────────────
log "Pushing ${#LISTS[@]} blocklists to Technitium..."

ENCODED=$(python3 -c "
import urllib.parse
lists = $(python3 -c "import json; print(json.dumps($(printf "'%s' " "${LISTS[@]}" | python3 -c "import sys; print('[' + ','.join(repr(x) for x in sys.stdin.read().split()) + ']')" 2>/dev/null))" 2>/dev/null || printf '["%s"' "${LISTS[0]}"; for l in "${LISTS[@]:1}"; do printf ',"%s"' "$l"; done; printf ']')
print('&'.join(f'blockListUrls={urllib.parse.quote(u)}' for u in lists))
" 2>/dev/null)

# Fallback: build manually
if [[ -z "$ENCODED" ]]; then
  ENCODED=""
  for url in "${LISTS[@]}"; do
    ENCODED+="&blockListUrls=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$url")"
  done
  ENCODED="${ENCODED:1}"
fi

RESULT=$(curl -sf "${API}/api/settings/set?token=${TOKEN}" \
  --data "$ENCODED" \
  --data "enableBlocking=true" \
  --data "blockingType=NxDomain" | python3 -c "import sys,json; print(json.load(sys.stdin).get('status','?'))" 2>/dev/null)

[[ "$RESULT" == "ok" ]] && log "Blocklist URLs registered" || warn "Registration result: ${RESULT:-unknown}"

# ── Trigger download ──────────────────────────────────────────────────────────
log "Triggering Technitium blocklist download (runs in background)..."
curl -sf -X POST "${API}/api/settings/forceUpdateBlockLists" -d "token=${TOKEN}" > /dev/null 2>&1 \
  && log "Download triggered — check http://127.0.0.1:5380 → Settings → Blocking for progress" \
  || warn "Manual trigger failed — open Technitium UI → Settings → DNS Blocking → Update Now"

echo
echo -e "${BOLD}Done. Lists registered:${NC}"
for url in "${LISTS[@]}"; do echo "  - $url"; done
echo
echo -e "${YEL}Note:${NC} Large lists (NRD-14d, Pro++) take 2-5 minutes to download."
echo -e "      After download, test: ${YEL}dig @127.0.0.1 doubleclick.net +short${NC}"
echo -e "      Blocked domains return NXDOMAIN (empty response)."
