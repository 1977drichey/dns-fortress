#!/usr/bin/env bash
# ==============================================================================
# osint-query.sh — Multi-layer DNS query tool for OSINT investigations
#
# Queries a domain through all four DNS layers simultaneously and shows
# differences. Useful for detecting CDN manipulation, split-horizon DNS,
# geofencing, or DNS-based blocking on your target.
#
# Usage:
#   ./osint-query.sh <domain> [record_type]
#   ./osint-query.sh example.com
#   ./osint-query.sh example.com MX
#   ./osint-query.sh example.com NS
# ==============================================================================

set -euo pipefail

DOMAIN="${1:-}"
RTYPE="${2:-A}"

RED='\033[0;31m'
GRN='\033[0;32m'
YEL='\033[1;33m'
BLU='\033[0;34m'
CYN='\033[0;36m'
MAG='\033[0;35m'
BOLD='\033[1m'
NC='\033[0m'

if [[ -z "$DOMAIN" ]]; then
  echo -e "${RED}Usage: $0 <domain> [record_type]${NC}"
  exit 1
fi

echo -e "\n${BOLD}${CYN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BOLD}${CYN}  OSINT DNS Fortress — Multi-Layer Query${NC}"
echo -e "${BOLD}${CYN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "  ${BOLD}Target:${NC} ${YEL}${DOMAIN}${NC}  ${BOLD}Type:${NC} ${YEL}${RTYPE}${NC}"
echo -e "${CYN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"

query() {
  local label="$1" server="$2" port="${3:-53}" extra="${4:-}"
  local result
  result=$(dig @"$server" -p "$port" "$RTYPE" "$DOMAIN" +short +time=5 +tries=2 $extra 2>/dev/null || echo "[timeout/error]")
  printf "  ${BOLD}%-30s${NC} %s\n" "$label" "${result:-[no answer]}"
}

echo -e "${MAG}${BOLD}[ LAYER 1 ] Technitium — Root Recursion via Unbound${NC}"
echo -e "${MAG}            (your normal OSINT DNS — Unbound → Root Servers)${NC}"
query "Technitium :53 (LAN)" "127.0.0.1" "53"
echo

echo -e "${BLU}${BOLD}[ LAYER 2 ] Unbound — Direct Root Resolution${NC}"
echo -e "${BLU}            (bypasses Technitium, hits root zone directly)${NC}"
query "Unbound :5335 (internal)" "127.0.0.1" "5335"
echo

echo -e "${GRN}${BOLD}[ LAYER 3 ] DNSCrypt — Anonymized 2-hop Relay${NC}"
echo -e "${GRN}            (your IP never reaches the resolver)${NC}"
query "DNSCrypt :5300 (anonymized)" "127.0.0.1" "5300"
echo

echo -e "${YEL}${BOLD}[ COMPARISON ] Google + Cloudflare + Quad9${NC}"
echo -e "${YEL}               (to detect geo-manipulation or blocking)${NC}"
query "Google        8.8.8.8" "8.8.8.8"
query "Cloudflare    1.1.1.1" "1.1.1.1"
query "Quad9         9.9.9.9" "9.9.9.9"
echo

echo -e "${RED}${BOLD}[ INTELLIGENCE ] Additional Record Types${NC}"
echo -e "${RED}                 (PTR, MX, NS, TXT for full picture)${NC}"
for rt in NS MX TXT SOA; do
  if [[ "$rt" != "$RTYPE" ]]; then
    result=$(dig @127.0.0.1 "$rt" "$DOMAIN" +short +time=5 +tries=1 2>/dev/null | head -5 || echo "")
    if [[ -n "$result" ]]; then
      echo -e "  ${BOLD}${rt}:${NC}"
      echo "$result" | sed 's/^/      /'
    fi
  fi
done
echo

# WHOIS summary
echo -e "${CYN}${BOLD}[ WHOIS SNAPSHOT ]${NC}"
whois "$DOMAIN" 2>/dev/null | grep -iE "registrar:|registrant|creation date|expiry date|updated date|name server" | head -10 | sed 's/^/  /' || echo "  (whois lookup failed)"

echo
echo -e "${CYN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "  Tip: Run with MX/NS/TXT for mail/infra/SPF intel"
echo -e "  Tip: Differences across layers = CDN, geo-fencing, or sinkholing"
echo -e "${CYN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
