#!/usr/bin/env bash
# ==============================================================================
# toggle-tor-mode.sh — Enable/disable DNS-over-Tor in dnscrypt-proxy
#
# When ON:  All dnscrypt queries route through Tor.
#           Your IP → Tor circuit → Relay → Resolver
#           Even the relay can't see your real IP.
#           Use when investigating sensitive targets.
#
# When OFF: Normal anonymized relay chain (2-hop, no Tor).
#           Faster, more reliable, still very private.
# ==============================================================================

TOML="$HOME/dns-fortress/dnscrypt/dnscrypt-proxy.toml"
GRN='\033[0;32m' RED='\033[0;31m' YEL='\033[1;33m' BOLD='\033[1m' NC='\033[0m'

current=$(grep -c "^proxy = " "$TOML" 2>/dev/null || true)

if [[ "$current" -gt 0 ]]; then
  # Tor mode is ON — turn it off
  sed -i 's|^proxy = |# proxy = |' "$TOML"
  echo -e "${GRN}${BOLD}[Tor Mode OFF]${NC} — Back to fast anonymized relay chain"
  echo -e "  DNSCrypt: your machine → ${GRN}Relay → Resolver${NC}"
else
  # Check if Tor is running first
  if ! docker ps --format '{{.Names}}' | grep -q dns-tor; then
    echo -e "${RED}Tor container not running!${NC} Start the stack first."
    exit 1
  fi
  # Turn it on
  sed -i 's|^# proxy = "socks5://172.31.0.5:9050"|proxy = "socks5://172.31.0.5:9050"|' "$TOML"
  echo -e "${YEL}${BOLD}[Tor Mode ON]${NC} — All dnscrypt queries routing through Tor"
  echo -e "  DNSCrypt: your machine → ${YEL}Tor Circuit → Relay → Resolver${NC}"
  echo -e "  ${YEL}Note: Adds 200-800ms latency. Tor exit IP:${NC}"
  curl -s --socks5 127.0.0.1:9050 --max-time 15 https://check.torproject.org/api/ip 2>/dev/null \
    | python3 -c "import sys,json; d=json.load(sys.stdin); print('  Tor exit node: '+d.get('IP','unknown'))" \
    || echo "  (Tor still bootstrapping)"
fi

# Restart dnscrypt to pick up new config
echo -e "\n  Restarting dnscrypt container..."
docker restart dns-dnscrypt 2>/dev/null && echo -e "  ${GRN}Done${NC}" || echo -e "  ${RED}Failed — is the stack running?${NC}"
