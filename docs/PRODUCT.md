# 🛡️ GuardDex DNS Fortress

### Private, protected internet for your whole home — at the door, not the device.

Every app, browser, and smart gadget in your home asks "where do I find this website?"
hundreds of times a minute. Those questions — your **DNS** — are normally sent in the
clear to your ISP, logged, profiled, and sold. And they're the same questions scammers,
ads, trackers, and malware rely on to reach you.

**GuardDex DNS Fortress answers them for you — privately, and with a bouncer at the door.**

It's a small, self-hosted guardian that sits between your home and the internet. Ads,
trackers, malvertising, phishing pages, and known-malware domains simply **never resolve** —
they're stopped before a single byte loads, on *every* device: the kids' tablets, Grandma's
phone, the smart TV, the IoT gadgets that have no protection of their own.

---

## Why it's different

- **It protects the whole home, not one device.** No app to install on every phone.
  Point your router at it once and everyone is covered — including devices you *can't*
  install anything on.
- **Your DNS becomes private.** Queries leave your network **encrypted** (DoT/DoH) and
  are mixed through **anonymizing relays** — with an optional **Tor** path — so no ISP,
  network, or data broker can log or sell where you go.
- **It actually blocks the bad stuff.** ~**95% coverage** of ads, trackers, telemetry,
  cryptominers, phishing look-alikes, and freshly-registered scam domains, powered by the
  best community blocklists — refreshed automatically.
- **It tells the truth about itself.** A built-in **verifier** audits the fortress and
  gives an honest, plain verdict — **HEALTHY / DEGRADED / BROKEN** — so you're never
  fooled into thinking you're protected when you're not.
- **It heals itself.** Real health checks plus auto-restart mean a hiccup recovers on its
  own instead of silently leaving you exposed.
- **It has a brain.** Connect it to **GuardDex** with one API key and your fortress stops
  being a static block-list — GuardDex watches every domain your home looks up, scans the
  new ones against its threat intelligence + AI scam detection, **auto-blocks** what's bad,
  and **tells you** what it caught (and on which device).

## What it stops

🚫 Ad networks & malvertising · 🚫 Cross-site & cross-device trackers · 🚫 OS/app telemetry
· 🚫 Phishing & brand look-alike domains · 🚫 Newly-registered scam domains · 🚫 Cryptominers
· 🚫 Known malware & C2 callbacks — **before they ever reach the device.**

## Backed by the GuardDex brain — live scanning, auto-block & alerts

A blocklist only knows yesterday's bad domains. **Pair your fortress with GuardDex** (one
API key) and it becomes a living shield:

1. **Monitors** every domain your network resolves — in real time.
2. **Scans** each new domain through GuardDex's multi-source threat intelligence, phishing
   brand database, IP-reputation engine, and AI scam-language detection.
3. **Auto-blocks** anything that comes back malicious — the verdict is pushed straight back
   to the fortress, so the *next* device that asks is already protected.
4. **Notifies you** (push / email / SMS) when something bad is caught — in plain language,
   including **which device** triggered it — and loops in a **Guardian** for the people who
   need a second set of eyes.

The fortress is the muscle at your door; GuardDex is the brain that keeps learning. Together
they catch threats a static list never could — and turn a silent block into a teachable moment.

## How it works (in one breath)

`Your devices → Fortress (Technitium + curated blocklists) → validating recursion (Unbound,
DNSSEC) → encrypted, anonymized upstream (DNSCrypt → optional Tor).`

Bound to your home network and Tailscale mesh only — **never an open resolver**, never
exposed to the internet. Secrets are generated on install and never leave your box.

## Verify, don't trust

Run one command and get a full audit — control checks, DNSSEC validation, encrypted-transport
reachability, per-category block coverage, latency, and a clear verdict:

```
🛡️  GuardDex DNS Fortress — Audit
  Control: 10/10   Block-list: 95%   DNSSEC: ✓   DoT/DoH: ✓
  VERDICT: HEALTHY ✓
```

## Who it's for

- **Families** who want one switch that protects the kids, the grandparents, and every
  gadget — especially the people most targeted by scams.
- **Privacy-minded folks** who don't want their every click logged and sold.
- **Tinkerers** who want a hardened, transparent, self-hosted stack they fully control.

## Two ways to run it

- **Do-it-yourself** — one-command installer, runs on any Linux box or a Raspberry Pi.
- **We set it up for you** — managed by Richey Business as part of the GuardDex family.

> *Part of GuardDex — quietly keeping non-technical and older users safe from the scams
> and surveillance built into the modern internet.*
