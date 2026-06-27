#!/bin/bash
# 🛡️ GuardDex DNS Fortress — installer
# Brings up a hardened DNS resolver: Technitium → Unbound → DNSCrypt → Tor
# with Hagezi blocklists, real healthchecks, and autoheal. Loopback+LAN only.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
say(){ printf "\033[1;36m▸ %s\033[0m\n" "$*"; }
VERSION="$(cat "$(dirname "$(readlink -f "$0")")/VERSION" 2>/dev/null || echo "0.0.0-dev")"
say "GuardDex DNS Fortress installer v${VERSION}"

say "Preflight"
for t in docker openssl; do command -v "$t" >/dev/null || { echo "missing: $t"; exit 1; }; done
docker compose version >/dev/null 2>&1 || { echo "need docker compose v2"; exit 1; }

if [[ ! -f .env ]]; then
  cp .env.example .env
  LAN=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oP 'src \K[0-9.]+' | head -1)
  [[ -n "$LAN" ]] && sed -i "s/^LAN_IP=.*/LAN_IP=${LAN}/" .env && say "Detected LAN IP: $LAN"
  if grep -q '^DNS_ADMIN_PASSWORD=change-me' .env; then
    PW=$(openssl rand -base64 18 | tr -d '/+=' | head -c 20)
    sed -i "s|^DNS_ADMIN_PASSWORD=.*|DNS_ADMIN_PASSWORD=${PW}|" .env
    say "Generated Technitium admin password (see .env)"
  fi
  TS=$(command -v tailscale >/dev/null && tailscale ip -4 2>/dev/null | head -1 || true)
  [[ -n "$TS" ]] && sed -i "s/^TAILSCALE_IP=.*/TAILSCALE_IP=${TS}/" .env && say "Detected Tailscale IP: $TS"
fi

if [[ ! -f technitium-certs/dns.pfx ]]; then
  say "Generating self-signed cert for DoT/DoH"
  mkdir -p technitium-certs
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout technitium-certs/dns.key -out technitium-certs/dns.crt \
    -subj "/CN=dns.fortress.local" >/dev/null 2>&1
  openssl pkcs12 -export -out technitium-certs/dns.pfx \
    -inkey technitium-certs/dns.key -in technitium-certs/dns.crt -passout pass: >/dev/null 2>&1
fi

say "Starting the fortress"
docker compose up -d
say "Loading blocklists (Hagezi)…"; [[ -x scripts/update-blocklists.sh ]] && bash scripts/update-blocklists.sh || true
say "Verifying"
sleep 5
bash dns_test_comprehensive_v3.sh --server 127.0.0.1 --no-report --fast || true
say "Done. Point your devices' DNS at this host's LAN IP (see .env)."
