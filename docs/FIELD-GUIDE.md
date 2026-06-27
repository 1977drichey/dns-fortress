# GuardDex DNS Fortress — Field Guide
### A Love Letter to the Paranoid and the Packet-Curious

> **Updated 2026-06** — tester is now `dns_test_comprehensive_v3.sh` (HEALTHY/DEGRADED/BROKEN
> verdict + exit codes); every container has a real-resolution healthcheck plus a
> `dns-autoheal` sidecar. IPs/hostnames below are placeholders — substitute your own.

> "There are only two types of DNS administrators: those who have accidentally
> blocked themselves out of the internet, and liars."

---

## What Is This Thing?

This is the Richey OSINT DNS Fortress — a four-layer, self-hosted DNS stack
running on a your fortress host at `<FORTRESS_IP>`, also reachable via Tailscale
at `<TAILSCALE_IP>`. It is overkill. It is glorious. It is exactly the right
amount of paranoia.

```
You, typing a URL
        │
        ▼
┌───────────────────────────────────────┐
│  LAYER 1: Technitium DNS  :53         │  ← The bouncer. Knows everyone,
│  Analytics · Blocklists · REST API    │    blocks the bad crowd.
└──────────────────┬────────────────────┘
                   │ forwards to
                   ▼
┌───────────────────────────────────────┐
│  LAYER 2: Unbound  :5335              │  ← The librarian. Goes straight
│  Root recursion · RFC 8806 local root │    to the source, trusts no one.
│  QNAME minimization · DNSSEC          │
└──────────────────┬────────────────────┘
                   │ optionally routes through
                   ▼
┌───────────────────────────────────────┐
│  LAYER 3: DNSCrypt-proxy  :5300       │  ← The spy. Two-hop anonymous
│  Anonymized relay chain · ODoH        │    relay — relay knows your IP,
│                                       │    resolver knows the query.
└──────────────────┬────────────────────┘   Neither knows both. Beautiful.
                   │ nuclear option:
                   ▼
┌───────────────────────────────────────┐
│  LAYER 4: Tor SOCKS  :9050            │  ← The doomsday device.
│  DNS-over-Tor · Privoxy :9080         │    Slower than a wet Tuesday,
└───────────────────────────────────────┘    but your ISP is completely blind.
```

---

## The Machines

| Host | IP | Tailscale | Role |
|------|----|-----------|------|
| your fortress host | `<FORTRESS_IP>` | `<TAILSCALE_IP>` | Primary Fortress — full 4-layer stack |
| Pi (or whatever .94 is) | `<SECONDARY_IP>` | — | Secondary — Technitium only, plain :53 |
| .45 (Technitium lite) | `<PI5_IP>` | — | Sleeping — not a fortress, just a resolver |

> **On .45:** It once got a failing grade from the *old* test script and was
> turned off in a huff — the test was wrong, the machine was innocent. It has
> since been repaired (its container had silently detached from its Docker
> network after a reboot — `docker compose down && up` reattached it) and now
> runs the real healthcheck + autoheal like the others.

---

## The Test Script

```
dns_test_comprehensive_v3.sh --server <IP> [--osint] [--fast] [--no-report]
```

Runs a full audit of any Technitium-based DNS server and ends with a single
**VERDICT — HEALTHY / DEGRADED / BROKEN** (exit code 0 / 1 / 2), so it's safe to
script or run from cron. v3 classifies every answer as **RESOLVED / BLOCKED /
DEAD** (by DNS status, not "no answer = blocked"), and a **validity guard** flags
a resolver that can't answer the control group as BROKEN — so a dead resolver
can never masquerade as "100% blocked" again (see "THE BIG ONE" below).
Run `dns_fleet.sh <ip1> <ip2> …` to audit several at once. Six phases:

### Phase 1 — Control Group + Safety Checks
Ten real domains that **must** resolve. If they don't, the resolver is broken,
not the blocklists. Also runs:

- **NXDOMAIN sanity** — queries a random garbage domain. If it resolves,
  your ISP or some upstream is hijacking NXDOMAIN responses to show you ads.
  This is illegal in some countries and infuriating in all of them.

- **DNS Rebinding probe** — queries `169-254-169-254.nip.io` which normally
  returns `169.254.169.254` (a cloud metadata IP, famously abused by AWS
  instance-takeover attacks). If your resolver blocks it, you have rebinding
  protection. If not, time to enable it in Technitium.
  `Settings → DNS → Block private IP-returning public domains`

### Phase 2 — DNSSEC Validation
Tests that your resolver actually validates signatures and rejects garbage.

| Domain | Expected | Why |
|--------|----------|-----|
| `dnssec.works` | NOERROR | Properly signed — should resolve |
| `internetsociety.org` | NOERROR | Good DNSSEC |
| `dnssec-tools.org` | NOERROR | Good DNSSEC |
| `cloudflare.com` | NOERROR | Good DNSSEC |
| `fail01.dnssec.works` | SERVFAIL | Broken signatures — must be REJECTED |
| `dnssec-failed.org` | SERVFAIL | Broken signatures — must be REJECTED |

> **About the AD flag:** All tests show `AD=no` even though DNSSEC is working.
> That's expected — Technitium acts as a forwarder and strips the AD flag.
> Unbound validates signatures internally (via `auto-trust-anchor-file`), but
> by the time the answer reaches Technitium and then your client, the AD flag
> is gone. This is fine. What matters is that `*-failed.org` returns SERVFAIL.
>
> If you query Unbound directly (`dig @127.0.0.1 -p 5335`), you'll see AD=yes.

> **Why we replaced `sigok/sigfail.verteiltesysteme.net`:** Those servers are
> run by a German university and are about as reliable as German public transit
> during a union strike. Flaky, inconsistent, and occasionally just gone.
> `dnssec.works` is purpose-built for this and actually works.

### Phase 3 — Transport Reachability

Tests all three DNS protocols:

| Transport | Port | Notes |
|-----------|------|-------|
| Plain DNS | 53 | UDP/TCP — bound to all addresses |
| DNS-over-TLS (DoT) | 853 | Only on LAN + Tailscale IPs, NOT loopback |
| DNS-over-HTTPS (DoH) | 8053 | Only on LAN + Tailscale IPs, NOT loopback |

> **Why encrypted transports aren't on 127.0.0.1:**
> The `docker-compose.yml` intentionally doesn't bind 853/8053 to loopback.
> When you run the test as `./dns_test_comprehensive.sh` (default 127.0.0.1),
> the script auto-detects the LAN IP from `ip route` and tests encrypted
> transports against that. You'll see a note in the output:
> `(encrypted transports tested via <FORTRESS_IP> — not bound on 127.0.0.1)`
>
> If a remote machine (like .94) shows DoT/DoH as "port closed," it means
> those ports aren't exposed in its docker-compose or aren't enabled in its
> Technitium config. Fix: add the port bindings and enable DoT/DoH in
> Technitium → Settings → DNS → DNS-over-TLS / DNS-over-HTTPS.

**TLS Cert:** Self-signed, `CN=dns.fortress.local`, valid 10 years from creation.
The script shows days remaining after a successful DoT/DoH connection.
kdig uses opportunistic TLS (`+tls` without `+tls-ca`) which skips cert
verification — correct behavior for a self-signed cert on your own resolver.

### Phase 4 — Blocklist Coverage

Eight categories, ~149 domains total. Tests whether known-bad domains are
returning `0.0.0.0` (blocked) or a real IP (leaked through).

| Category | What it covers |
|----------|---------------|
| AD_NETWORKS | Major programmatic ad exchanges |
| TRACKERS | Cross-site tracking pixels and analytics SDKs |
| TELEMETRY | OS/app phoning home to corporate overlords |
| MALWARE_C2_TEST | Known malware test domains (AMTSO/WICAR/DNSFilter canaries) |
| PHISHING_LOOKALIKES | Typosquat domains for banks, Apple, Microsoft, etc. |
| CRYPTOMINING | Browser-based miners (mostly dead, all still blocked) |
| SHORTENER_AD | Monetized URL shorteners that serve ads/malware |
| CNAME_CLOAKS | Trackers hiding behind first-party CNAMEs |

> **On the "not blocked" list the script spits out at the end:**
> Don't just paste these directly into your blocklist. Some of them
> (`t.co`, `connect.facebook.net`, `testsafebrowsing.appspot.com`) are
> intentionally not blocked by major lists because blocking them breaks
> real functionality. The script lists them as leaks because they *could*
> be blocked — use judgment.

**Blocklists loaded (Technitium):**
- Hagezi Ultimate — the kitchen sink. Aggressive.
- Hagezi TIF (Threat Intelligence Feeds) — active malware/C2 domains
- Hagezi Fake — scam/impersonation sites
- Hagezi NRD-14d — newly registered domains (prime phishing real estate)
- Hagezi Native Multi — OS-level telemetry for Apple/Google/Samsung/etc.
- OISD Big — well-curated, low false-positive general purpose list
- StevenBlack Hosts — the OG. Still solid.
- Hagezi Anti-Piracy — because apparently we're doing that too

### Phase 5 — Latency Benchmark

Cold query (no cache) vs warm query (cached) per domain.

- **Cold p50 ~18ms** is excellent — Unbound's local root zone means no round
  trip to actual root servers.
- **Cold p95 should be <50ms** — if you see >200ms cold, check Unbound's
  `cache-min-ttl`, `prefetch yes`, and `msg-cache-size`.
- **Warm queries should be <25ms** — if they're not, your cache isn't caching.

### Phase 6 — OSINT Mode (`--osint`)

Only relevant when run from the fortress host itself. Tests:
- **Canary zone** — a custom DNS zone in Technitium; if it resolves, your
  split-horizon and local zone config is working
- **Split-horizon** — `fortress-host.fortress.local` should resolve to `<FORTRESS_IP>`
- **Unbound direct** — `dig @127.0.0.1 -p 5335` bypasses Technitium entirely
- **DNSCrypt direct** — `dig @127.0.0.1 -p 5300` tests the anonymized relay

---

## Common Fixes

### "dnssec.works shows FAIL on my secondary server"
Cold recursion timeout. The domain is slow to resolve on first query if the
cache is cold. Run `dig @<server> dnssec.works +time=10` manually — if it
resolves with NOERROR, it's a timing issue, not a real DNSSEC failure.
The script uses a 6-second timeout for DNSSEC queries to accommodate this.

### "DoT/DoH shows port closed"
Either the ports aren't published in docker-compose, or Technitium hasn't been
configured to listen on those protocols. Check:
1. `docker-compose.yml` — are `853:853/tcp` and `8053:8053/tcp` in the `ports:` section?
2. Technitium Web UI → Settings → DNS → "DNS-over-TLS" and "DNS-over-HTTPS" — enabled?
3. If you changed docker-compose, did you `docker compose up -d` after?

### "My blocklist coverage dropped since last week"
Technitium's blocklists have a refresh schedule. If a list URL is temporarily
down during a scheduled update, that list's entries disappear from the in-memory
block set until the next successful refresh. Go to:
`Technitium Web UI → Settings → Blocked → [each list] → Update Now`

### "100% blocked / 0 leaked but Control group is 0/10" — THE BIG ONE
This is the most dangerous false-positive in the whole audit, so read carefully.

A resolver that answers *nothing* looks **identical** to a resolver that blocks
*everything*, because the test scores "no answer" as "blocked." So a totally
dead resolver produces a triumphant `100% blocked / 0 leaked` — followed by
`Control group: 0/10 failed`. **The control group is the lie detector. Always
read it first.** If control is 0/10, the blocklist score is meaningless; your
resolver is down, not heroic.

**The classic cause (happened 2026-06-07):** Technitium container shows
"healthy" but `:53` refuses connections. The tell:
```bash
docker port dns-technitium          # → prints NOTHING (ports not published)
docker inspect dns-technitium --format '{{json .NetworkSettings.Ports}}'  # → {}
```
Host port publishing silently dropped. Root cause: **the router reboots nightly
at 00:00**, the LAN IP (`<FORTRESS_IP>`) flaps, and Docker's bindings to that
*specific* IP break — and never re-establish on their own.

**Why `docker restart` won't fix it:** `docker restart` preserves the container
config but does NOT reliably re-publish host ports. You can restart 784 times
(ask me how I know) and `:53` stays dead. Only a **compose recreate** rebuilds
the port mappings:
```bash
cd ~/dns-fortress
docker compose up -d --force-recreate technitium
```

**What now prevents it from recurring:**
- `scripts/post-reboot-recreate.sh` runs via cron at **00:04** (4 min after the
  router reboot), waits for the LAN IP to return, then recreates Technitium so
  ports republish cleanly.
- `scripts/watchdog.sh` was hardened: it now (a) retries a health probe 3× before
  declaring "down" (one cold query no longer triggers a restart), and (b) after
  restarting Technitium it checks `docker port` and *escalates to a compose
  recreate* if ports didn't come back. It's the 5-minute backstop.
- The four `dns-*` containers are now labeled `watchtower.enable=false` so
  watchtower can't auto-recreate the stack at 4am and reintroduce the problem.
  Fortress image updates happen only via the controlled weekly `maintenance.sh`.
- **Real healthchecks + autoheal (the durable fix, 2026-06).** Every container's
  healthcheck now performs an *actual resolution* (`nslookup`/`drill`/`dnscrypt-proxy
  -resolve cloudflare.com`) instead of a process-is-up check — so a container that
  has lost its upstream or its network is honestly marked *unhealthy* instead of a
  smug green "healthy". A `dns-autoheal` sidecar then restarts anything that goes
  unhealthy. Net effect: the silent-death failure mode self-heals, with no cron
  and no router-reboot choreography required.

> **Moral of the story:** The watchdog was never the bad guy. It faithfully did
> exactly what it was told — it just had a squirt gun when the fire needed a
> hydrant. Good boy. 🐕

### "Control group domain fails transiently"
Usually a cache miss + slow upstream on a cold query during a busy moment.
Re-run the test. If it's consistent, check Unbound's health:
```bash
docker exec dns-unbound /opt/unbound/sbin/unbound-control status
docker exec dns-unbound /opt/unbound/sbin/unbound-control stats_noreset | grep num.queries
```

### "NXDOMAIN sanity fails — garbage domain resolves"
Your upstream ISP is NXDOMAIN-hijacking. Some ISPs redirect failed lookups to
their "helpful" search page. Since this stack does full root recursion via
Unbound, this shouldn't happen — but if Unbound falls back to a forwarding
mode, it might inherit the upstream's behavior. Check Unbound config:
`forward-zone:` entries should not exist unless intentional.

### "Rebinding probe says 'not protected'"
Enable DNS rebinding protection in Technitium:
`Settings → DNS → Block domains resolving to private IP addresses: ON`

---

## Port Reference

| Port | Protocol | Bound to | Purpose |
|------|----------|----------|---------|
| 53 | UDP+TCP | 127.0.0.1, <FORTRESS_IP>, <TAILSCALE_IP> | Plain DNS |
| 853 | TCP | <FORTRESS_IP>, <TAILSCALE_IP> | DNS-over-TLS |
| 8053 | TCP | <FORTRESS_IP>, <TAILSCALE_IP> | DNS-over-HTTPS |
| 5335 | UDP+TCP | 127.0.0.1 | Unbound (direct, internal only) |
| 5300 | UDP+TCP | 127.0.0.1 | DNSCrypt-proxy (direct, OSINT use) |
| 9050 | TCP | 127.0.0.1 | Tor SOCKS5 |
| 5380 | TCP | 127.0.0.1, <FORTRESS_IP>, <TAILSCALE_IP> | Technitium Web UI |
| 9080 | TCP | <FORTRESS_IP> | Privoxy (Tor status) |

---

## Useful Commands

```bash
# Audit this server  (verdict: HEALTHY / DEGRADED / BROKEN, exit 0/1/2)
./dns_test_comprehensive_v3.sh --server 127.0.0.1

# Audit a remote fortress
./dns_test_comprehensive_v3.sh --server <SECONDARY_IP>

# Audit several at once — one verdict line each, exit = worst
./dns_fleet.sh 127.0.0.1 <SECONDARY_IP> <PI5_IP>

# OSINT deep tests · Fast mode (skip latency benchmark)
./dns_test_comprehensive_v3.sh --server 127.0.0.1 --osint
./dns_test_comprehensive_v3.sh --server 127.0.0.1 --fast

# Check Unbound is healthy
docker exec dns-unbound /opt/unbound/sbin/unbound-control status

# Query Unbound directly (bypass Technitium)
dig @127.0.0.1 -p 5335 example.com +dnssec

# Query through DNSCrypt anonymized relay
dig @127.0.0.1 -p 5300 example.com

# Test DoT with kdig (opportunistic — no cert verify for self-signed)
kdig @<FORTRESS_IP> -p 853 example.com A +tls +short

# Test DoH with kdig
kdig @<FORTRESS_IP> -p 8053 example.com A +https +short

# Check TLS cert expiry on DoT
echo | openssl s_client -connect <FORTRESS_IP>:853 2>/dev/null | openssl x509 -noout -dates -subject

# Force-refresh all blocklists via Technitium API
# (get your API token from Settings → API Keys first)
curl -s "http://<FORTRESS_IP>:5380/api/apps/listInstalledApps?token=YOUR_TOKEN"

# View past audit reports
ls -lt ~/dns_audits/ | head -10
less ~/dns_audits/dns_audit_<TAB>
```

---

## Architecture Decisions & Why

**Why Technitium over Pi-hole / AdGuard Home?**
Technitium has a REST API, per-client profiles, clustering support, a canary
zone feature, and query analytics that would make an OSINT operator weep with
joy. Pi-hole is great but it's basically a web UI bolted onto dnsmasq. AdGuard
Home is fine but doesn't have the OSINT-specific features.

**Why Unbound for recursion instead of forwarding to 1.1.1.1?**
Because then Cloudflare knows every domain you look up. Unbound queries root
servers directly. With RFC 8806 (local root zone), after the initial zone
download, it never needs to contact root servers again — it's completely
self-contained. QNAME minimization means each upstream only gets the labels
they need to answer (`com.` NS, then `example.com.` NS, then the full query).

**Why DNSCrypt-proxy as an optional layer?**
For OSINT work where you don't want *any* upstream to associate queries with
your IP. The two-hop relay chain means: relay knows your IP but not your query,
resolver knows your query but not your IP. Together they can't de-anonymize you.

**Why Tor as the nuclear option?**
Sometimes you want to query a DNS resolver and have absolutely zero chance of
IP attribution. It's slow. It's dramatic. It's perfect for that one 3am OSINT
rabbit hole where you don't want anyone to know you looked.

---

## Certificate Info

The TLS cert at `technitium-certs/dns.crt` is self-signed:
- **CN:** `dns.fortress.local`
- **O:** GuardDex DNS Fortress
- **Valid:** 10 years from creation (Apr 2026 → Apr 2036)
- **Used by:** DoT (:853) and DoH (:8053)

Clients connecting via DoT/DoH will get a certificate warning unless they:
1. Import `dns.crt` as a trusted CA (recommended for your own devices)
2. Use a client that does opportunistic encryption without cert validation
3. Just click through the warning like the rest of us

---

## Lightweight (single-layer) nodes

Not every node needs all four layers. A small box — a Pi, a NUC — can run
**Technitium only**, forwarding to an encrypted upstream (e.g. Quad9 DoT
`9.9.9.9:853`) instead of a local Unbound/DNSCrypt chain. It still blocks ads
and trackers and still speaks DoT/DoH; it just trades the deepest anonymity
layers for simplicity.

Gotchas learned the hard way:
1. After a host reboot a container can silently **detach from its Docker network**
   (`docker inspect <name> --format '{{json .NetworkSettings.Networks}}'` → `{}`),
   which looks like "no internet" from inside. Fix: `docker compose down && up`.
2. Technitium binds the **LAN/Tailscale IP, not 127.0.0.1** — test it with
   `dig @<LAN_IP>`, not loopback, or you'll get "connection refused" and think
   it's dead when it's fine.
3. The real healthcheck + `dns-autoheal` (shipped in this repo's compose) now
   catch both of the above automatically.

---

*"DNS: the protocol that proves most of the internet runs on vibes and caching."*
