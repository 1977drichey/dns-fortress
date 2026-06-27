# 🛡️ GuardDex DNS Fortress

A hardened, **self-hostable** DNS resolver for GuardDex users — blocks ads /
trackers / malware / phishing, encrypts your DNS (DoT + DoH), and can egress over
Tor. Loopback + LAN only by default (never an open resolver).

**Stack:** Technitium (UI + blocklists) → Unbound (validating recursion) →
DNSCrypt-proxy (anonymized relays) → Tor (optional) · Hagezi blocklists ·
real healthchecks · autoheal.

## Install (Linux + Docker)
```bash
git clone <this-repo> ~/dns-fortress && cd ~/dns-fortress
./install.sh
```
`install.sh` auto-detects your LAN IP, generates a strong Technitium admin password
and a self-signed DoT/DoH cert, brings the stack up, loads the Hagezi blocklists,
and runs the verifier. Then point your devices' DNS at this host's LAN IP.

Admin UI: `http://<LAN_IP>:5380` (password in `.env`).

## Verify your fortress
```bash
./dns_test_comprehensive_v3.sh --server <LAN_IP> --osint   # full audit + report
./dns_fleet.sh 127.0.0.1 <ip2> <ip3>                       # audit several at once
```
The v3 tester gives an honest **VERDICT — HEALTHY / DEGRADED / BROKEN** (exit 0/1/2).
It distinguishes **RESOLVED / BLOCKED / DEAD**, so a non-resolving fortress is flagged
BROKEN — never falsely reported as "100% blocked." It also preflights the local
`dig` so a broken dnsutils can't masquerade as a dead resolver.

## Resilience
Every container has a **real resolution healthcheck** (not just "process up"), and an
**autoheal** sidecar restarts any container that goes unhealthy — so a dead upstream
self-recovers instead of silently blackholing all DNS.

## Security
- Binds to loopback + your LAN/Tailscale IP only — **never 0.0.0.0**.
- Secrets (`.env`, certs/keys, tokens) are gitignored and generated at install — never shipped.
- Set `TAILSCALE_IP` in `.env` to serve your tailnet; leave it `127.0.0.1` otherwise.

## Scripts
`scripts/` — deploy, blocklist updates, Tor toggle, watchdog, maintenance, Technitium setup.

## Documentation

- **[docs/SETUP.md](docs/SETUP.md)** — install & deploy (one-command or manual), Kasm/Tailscale wiring, blocklists, canary zones, clustering.
- **[docs/FIELD-GUIDE.md](docs/FIELD-GUIDE.md)** — the design manual: the 4-layer architecture, what every test phase checks, common fixes, port map, and the architecture decisions behind it (a fun read).
- **[docs/PRODUCT.md](docs/PRODUCT.md)** — the plain-English product description.
- **Verify any time:** `./dns_test_comprehensive_v3.sh --server <IP>` (HEALTHY/DEGRADED/BROKEN) · `./dns_fleet.sh <ips…>` for several at once.

_Part of the GuardDex family — protecting non-technical & older users from scams._
