# GuardDex DNS Fortress — Setup Guide

**Self-hosted on any Linux box or Raspberry Pi.** IPs below are placeholders.

## Architecture

```
Kasm Workspaces / LAN Clients / Tailscale Mesh
                    ↓ :53
        ┌─────────────────────────┐
        │   Technitium DNS        │  :5380 web UI, :853 DoT, :8053 DoH
        │   Query analytics       │  REST API, TOTP 2FA, canary zones
        └──────────┬──────────────┘
                   ↓ 172.31.0.3:5335
        ┌─────────────────────────┐
        │   Unbound               │  True root recursion
        │   RFC 8806 root zone    │  Local copy of root zone — never
        └──────────┬──────────────┘  needs to query root servers after sync
                   ↓ (sensitive queries only)
        ┌─────────────────────────┐
        │   DNSCrypt-proxy        │  :5300  Anonymized 2-hop relay
        │   + ODoH                │  Your IP never reaches the resolver
        └──────────┬──────────────┘
                   ↓ (nuclear option — toggle-tor-mode.sh)
        ┌─────────────────────────┐
        │   Tor SOCKS proxy       │  :9050  Even the relay can't see you
        └─────────────────────────┘  Privoxy status → :9080
```

## Deploy

**Easiest:** one command does everything (auto-detects your LAN IP, generates the
admin password + a self-signed DoT/DoH cert, brings the stack up, loads the
Hagezi blocklists, and runs the verifier):

```bash
git clone <this-repo> ~/dns-fortress && cd ~/dns-fortress
./install.sh
```

**Manual / step-by-step:**
```bash
cd ~/dns-fortress
chmod +x scripts/*.sh
./scripts/deploy.sh                # bring up the stack
./scripts/technitium-setup.sh      # configure Technitium via API
./scripts/update-blocklists.sh     # load Hagezi/OISD/StevenBlack lists
./dns_test_comprehensive_v3.sh --server 127.0.0.1   # verify (HEALTHY?)
```

## Kasm Workspaces — Per-Workspace DNS

In Kasm Admin → Workspaces → Edit → **Docker Run Config (JSON)**:

```json
{
  "dns": ["<FORTRESS_IP>"],
  "dns_opt": ["ndots:1"]
}
```

For OSINT workspaces with a VPN sidecar — override DNS AND routing:
```json
{
  "dns": ["<FORTRESS_IP>"],
  "dns_opt": ["ndots:1"],
  "cap_add": ["NET_ADMIN"]
}
```

## Tailscale Mesh — Push DNS to All Devices

1. Go to Tailscale admin console → DNS
2. Add nameserver: `<TAILSCALE_IP>`
3. Enable "Override local DNS"

This pushes your OSINT Fortress DNS to every device on your Tailscale mesh —
Mac, phones, VMs, the Pi5, everything.

## Query Tools

```bash
# Multi-layer OSINT query — shows all 4 layers + WHOIS
./scripts/osint-query.sh example.com
./scripts/osint-query.sh example.com MX

# Toggle DNS-over-Tor (nuclear option)
./scripts/toggle-tor-mode.sh

# Manual layer queries
dig @<FORTRESS_IP> example.com          # Technitium (normal)
dig @127.0.0.1 -p 5335 example.com       # Unbound direct (root servers)
dig @127.0.0.1 -p 5300 example.com       # DNSCrypt (anonymized relay)
```

## Blocklists

| List | Purpose |
|------|---------|
| Hagezi Pro++ | Aggressive ads/trackers (481K domains) |
| Hagezi TIF | Threat intel — malware/C2/phishing feeds |
| Hagezi Fake | Scam and phishing domains |
| Hagezi NRD-14d | Newly registered domains — high OSINT signal |
| Hagezi Native Multi | OS telemetry (Windows, Android, Apple) |
| OISD Big | Comprehensive alternative list |

**NOT included intentionally:**
- Hagezi DoH/VPN/TOR Bypass — we need to resolve this infrastructure for OSINT

## Canary Zones

`technitium-setup.sh` creates a DNS canary zone: `canary-<id>.osint.local`

**How to use:**
1. Get your canary ID from the setup output
2. Embed `http://canary-<id>.osint.local/` in a document, email, or web profile
3. If the target opens it, their DNS resolver queries your Technitium
4. Check Technitium query logs → you see the resolver IP + timestamp
5. Resolver IP → approximate geolocation of target

For external canaries (queryable from the internet), point the zone to a public
VPS IP. You can run a second Technitium instance on a VPS exit node
(<VPS_IP>) and cluster them for centralized log viewing.

## Pi5 Clustering

Your Pi5 (your Pi — <PI5_IP>) already runs Technitium.
To add this instance to the cluster (v14 feature):

In Pi5 Technitium UI → Settings → DNS-over-HTTPS → copy the DoH token.
In this Technitium UI → Settings → Cluster → Add Peer → enter Pi5 address.

Both query logs then appear in a single unified dashboard.

## Upgrade

```bash
cd ~/dns-fortress
docker compose pull && docker compose up -d
```
