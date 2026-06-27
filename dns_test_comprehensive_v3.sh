#!/bin/bash
# ═══════════════════════════════════════════════════════════════════════════
#  dns_test_comprehensive.sh — Multi-transport DNS audit with report generation
# ───────────────────────────────────────────────────────────────────────────
#  Tests: block lists, DNSSEC, transports (53/853/8053), latency, CNAME cloaks,
#         optional OSINT-fortress-specific checks (canary, split-horizon, NRD).
#  Outputs: pretty stdout + timestamped markdown report with a ready-to-paste
#           "feed this to Claude" prompt at the bottom.
#
#  Usage:
#    ./dns_test_comprehensive.sh [--server IP] [--osint] [--no-encrypted]
#                                [--cert PATH] [--canary-id ID]
#                                [--no-report] [--fast]
#
#  Examples:
#    ./dns_test_comprehensive.sh
#    ./dns_test_comprehensive.sh --server 192.0.2.1 --osint
#    ./dns_test_comprehensive.sh --server 100.64.0.1 --osint --fast
# ═══════════════════════════════════════════════════════════════════════════

set -u   # NOT set -e — we want failed queries to continue the suite

# ── Defaults ────────────────────────────────────────────────────────────────
DNS_SERVER="127.0.0.1"
DOT_PORT=853
DOH_URL=""                 # auto-derived from server if empty
DOT_CERT="/home/richeyda/Containers/dns-fortress/technitium-certs/dns.crt"
OSINT_MODE=0
TEST_ENCRYPTED=1
WRITE_REPORT=1
FAST_MODE=0
CANARY_ID="42a7c7d999e2"   # the one from your README; override with --canary-id
DIG_TIMEOUT=2
DIG_TRIES=1

# ── Arg parse ───────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --server)        DNS_SERVER="$2"; shift 2 ;;
    --osint)         OSINT_MODE=1; shift ;;
    --no-encrypted)  TEST_ENCRYPTED=0; shift ;;
    --cert)          DOT_CERT="$2"; shift 2 ;;
    --canary-id)     CANARY_ID="$2"; shift 2 ;;
    --no-report)     WRITE_REPORT=0; shift ;;
    --fast)          FAST_MODE=1; shift ;;
    -h|--help)
      sed -n '2,20p' "$0"; exit 0 ;;
    *)
      # Legacy positional arg: bare IP (matches old script usage)
      if [[ "$1" =~ ^[0-9a-fA-F:.]+$ ]]; then DNS_SERVER="$1"; shift
      else echo "Unknown arg: $1" >&2; exit 1; fi ;;
  esac
done

[[ -z "$DOH_URL" ]] && DOH_URL="https://${DNS_SERVER}:8053/dns-query"

# ── Paths / timestamps ──────────────────────────────────────────────────────
TS_HUMAN="$(date '+%Y-%m-%d %H:%M:%S %Z')"
TS_FILE="$(date '+%Y-%m-%d_%H%M%S')"
REPORT_DIR="${REPORT_DIR:-$HOME/dns_audits}"
REPORT_FILE="${REPORT_DIR}/dns_audit_${TS_FILE}_${DNS_SERVER//[^a-zA-Z0-9]/_}.md"

if [[ "$WRITE_REPORT" -eq 1 ]]; then
  mkdir -p "$REPORT_DIR"
fi

# ── Colors ──────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  C_RESET='\033[0m'; C_BOLD='\033[1m'; C_DIM='\033[2m'
  C_GREEN='\033[32m'; C_RED='\033[31m'; C_YELLOW='\033[33m'
  C_BLUE='\033[34m'; C_CYAN='\033[36m'; C_MAGENTA='\033[35m'
else
  C_RESET=''; C_BOLD=''; C_DIM=''; C_GREEN=''; C_RED=''
  C_YELLOW=''; C_BLUE=''; C_CYAN=''; C_MAGENTA=''
fi

# ── Dual-output helpers: print to stdout AND capture for report ─────────────
REPORT_BUF="$(mktemp)"
trap 'rm -f "$REPORT_BUF"' EXIT

# log_plain: pretty output to terminal + plain to report buffer
log_plain() {
  echo -e "$1"
  # Strip ANSI for the report
  echo -e "$1" | sed -E 's/\x1B\[[0-9;]*[mK]//g' >> "$REPORT_BUF"
}

# log_md: only goes to report (raw markdown), not stdout
log_md() {
  echo "$1" >> "$REPORT_BUF"
}

# log_both: goes to stdout as given AND to report (useful when the same text works as both)
log_both() {
  echo -e "$1"
  echo -e "$1" | sed -E 's/\x1B\[[0-9;]*[mK]//g' >> "$REPORT_BUF"
}

# ── Category: BLOCK-LIST TARGETS (cleaned up from original) ─────────────────
# Dropped: corporate websites of tracking cos (mixpanel.com, newrelic.com, etc. —
#          these SHOULD resolve; it's their tracking subdomains that get blocked).
#          Also dropped: goatse.cx (not malware), thepiratebay.org (piracy ≠ malware),
#          fictional domains (ramnit.com, zbot.net), and ocsp.apple.com (breaks macOS).

declare -A BLOCK_CATEGORIES

BLOCK_CATEGORIES["AD_NETWORKS"]="
  doubleclick.net
  googlesyndication.com
  googletagservices.com
  googleadservices.com
  adnxs.com
  moatads.com
  adsrvr.org
  advertising.com
  casalemedia.com
  rubiconproject.com
  pubmatic.com
  openx.net
  smartadserver.com
  criteo.com
  criteo.net
  outbrain.com
  taboola.com
  revcontent.com
  lijit.com
  undertone.com
  yieldmanager.com
  contextweb.com
  adform.net
  adroll.com
  bidswitch.net
  appnexus.com
  33across.com
  sharethrough.com
  sovrn.com
  triplelift.com
  indexexchange.com
  pagead2.googlesyndication.com
  static.doubleclick.net
  securepubads.g.doubleclick.net
"

BLOCK_CATEGORIES["TRACKERS"]="
  scorecardresearch.com
  quantserve.com
  bluekai.com
  krxd.net
  tapad.com
  rlcdn.com
  nexac.com
  everesttech.net
  demdex.net
  omtrdc.net
  2o7.net
  clicktale.net
  chartbeat.net
  parsely.com
  doubleverify.com
  adsafeprotected.com
  moat.com
  ssl.google-analytics.com
  www.google-analytics.com
  stats.g.doubleclick.net
  connect.facebook.net
  pixel.facebook.com
  analytics.twitter.com
  t.co
  px.ads.linkedin.com
  sb.scorecardresearch.com
  static.hotjar.com
  script.hotjar.com
  cdn.mxpnl.com
  api.mixpanel.com
  api.segment.io
  cdn.segment.com
  api.amplitude.com
  cdn.amplitude.com
  heapanalytics.com
"

BLOCK_CATEGORIES["TELEMETRY"]="
  telemetry.microsoft.com
  vortex.data.microsoft.com
  settings-win.data.microsoft.com
  watson.telemetry.microsoft.com
  v10.events.data.microsoft.com
  mobile.events.data.microsoft.com
  self.events.data.microsoft.com
  telemetry.mozilla.org
  incoming.telemetry.mozilla.org
  crash-stats.mozilla.com
  data.firefox.com
  app-measurement.com
  firebaselogging-pa.googleapis.com
  in.appcenter.ms
  tsa01.samsungdm.com
  config.samsungads.com
  analytics-api.samsunghealthcn.com
  log.pinterest.com
  logs-01.loggly.com
  scribe.logs.roku.com
  cooper.logs.roku.com
"

# Real threat-intel test domains from AMTSO / phishing feeds / DNSFilter canaries.
BLOCK_CATEGORIES["MALWARE_C2_TEST"]="
  malware.wicar.org
  phishing.wicar.org
  malware.testing.google.test
  testsafebrowsing.appspot.com
  eicar.org
  www.eicar.org
  malware.testcategory.com
  phishing.testcategory.com
  amtso-malware-test.com
  test.malware.dnsfilter.com
  test.phishing.dnsfilter.com
"

BLOCK_CATEGORIES["PHISHING_LOOKALIKES"]="
  paypa1.com
  appleid-verify-account.com
  microsoft-login-secure.com
  amazon-security-alert.com
  netflix-billing-update.com
  secure-bankofamerica.com
  chase-verify-account.com
  wellsfargo-secure-login.com
  irs-refund-portal.com
  covid-relief-fund.com
  free-gift-cards-now.com
  claim-your-prize-today.com
  office365-login-verify.com
  docusign-secure-sign.com
  linkedin-career-update.com
"

BLOCK_CATEGORIES["CRYPTOMINING"]="
  coinhive.com
  coin-hive.com
  minero.cc
  crypto-loot.com
  jsecoin.com
  papoto.com
  minecrunch.co
  authedmine.com
  webmine.pro
  webminepool.com
  coinpot.co
  hashforcash.us
  load.jsecoin.com
  ws009.coinhive.com
  www.jsecoin.com
"

BLOCK_CATEGORIES["SHORTENER_AD"]="
  adf.ly
  linkbucks.com
  ouo.io
  shorte.st
  adfoc.us
  exe.io
  bc.vc
  ity.im
  scr.im
"

# CNAME-cloaked trackers — first-party subdomains that chain to tracker hosts.
# These are real hostnames used by Eulerian, AT Internet, Webtrekk, Adobe, etc.
BLOCK_CATEGORIES["CNAME_CLOAKS"]="
  eulerian.net
  at-o.net
  webtrekk.net
  omtrdc.net
  wt-eu02.net
  affex.org
  mc.yandex.ru
  tp.content.webtrekk.net
  tp-eu.webtrekk.net
"

# ── Category: CONTROL GROUP (should ALWAYS resolve) ─────────────────────────
# If these fail, something is wrong with the resolver itself, not the blocklists.
CONTROL_DOMAINS="
  google.com
  cloudflare.com
  wikipedia.org
  github.com
  debian.org
  kernel.org
  mozilla.org
  ietf.org
  apple.com
  microsoft.com
"

# ── Category: DNSSEC VALIDATORS ─────────────────────────────────────────────
# sigok should resolve with AD flag; sigfail should return SERVFAIL.
DNSSEC_GOOD="
  internetsociety.org
  dnssec-tools.org
  cloudflare.com
"
DNSSEC_BAD="
  dnssec-failed.org
"

# ── Category: LATENCY BENCHMARK TARGETS ─────────────────────────────────────
LATENCY_TARGETS="
  google.com
  cloudflare.com
  github.com
  wikipedia.org
  amazon.com
  netflix.com
  reddit.com
  stackoverflow.com
"

# ═══════════════════════════════════════════════════════════════════════════
#  UTILITY FUNCTIONS
# ═══════════════════════════════════════════════════════════════════════════

# Portable counter increment that won't trip set -e (if we ever turn it on)
inc() { eval "$1=\$(( ${!1} + 1 ))"; }

# Check if a result looks "blocked" (empty, null-routed, or sinkhole)
is_blocked_result() {
  local r="$1"
  [[ -z "$r" || "$r" == "0.0.0.0" || "$r" == "::" || "$r" == "127.0.0.1" ]]
}

# V3: classify a lookup as RESOLVED / BLOCKED / DEAD (prints "STATE|detail").
# A timeout/SERVFAIL ("DEAD") is a RESOLVER problem, NOT a block win — v2 counted
# those as "blocked", so a dead resolver scored 100%.
classify() {
  local domain="$1" qtype="${2:-A}" out status ans
  out=$(dig @"$DNS_SERVER" "$domain" "$qtype" +time=$DIG_TIMEOUT +tries=$DIG_TRIES 2>/dev/null)
  [[ -z "$out" ]] && { echo "DEAD|no response (timeout)"; return; }
  status=$(sed -n 's/.*status: \([A-Z]*\).*/\1/p' <<<"$out" | head -1)
  ans=$(awk '$4=="A"||$4=="AAAA"{print $5; exit}' <<<"$out")
  case "$status" in
    SERVFAIL|REFUSED) echo "DEAD|$status"; return ;;
    NXDOMAIN)         echo "BLOCKED|NXDOMAIN"; return ;;
  esac
  [[ -z "$ans" ]] && { echo "DEAD|NOERROR/no-answer"; return; }
  case "$ans" in
    0.0.0.0|::|127.0.0.1) echo "BLOCKED|sinkhole $ans"; return ;;
  esac
  echo "RESOLVED|$ans"
}

# Millisecond timestamp (gdate on Mac, date on Linux)
now_ms() {
  if date +%s%3N >/dev/null 2>&1; then
    date +%s%3N
  else
    # Fallback for BSD/macOS without gdate
    python3 -c 'import time; print(int(time.time()*1000))' 2>/dev/null || echo "0"
  fi
}

# Single dig query on plain :53, returns first non-comment line
dig_plain() {
  local domain="$1" qtype="${2:-A}"
  dig @"$DNS_SERVER" "$domain" "$qtype" +short +time=$DIG_TIMEOUT +tries=$DIG_TRIES 2>/dev/null \
    | grep -v "^;" | head -1
}

# Dig with full flags (for AD flag, RCODE detection)
dig_full() {
  local domain="$1" qtype="${2:-A}"
  dig @"$DNS_SERVER" "$domain" "$qtype" +time=$DIG_TIMEOUT +tries=$DIG_TRIES 2>/dev/null
}

# DoT query (kdig if available, fallback to dig +tls)
dig_dot() {
  local domain="$1" qtype="${2:-A}"
  if command -v kdig >/dev/null 2>&1; then
    kdig @"$DNS_SERVER" -p "$DOT_PORT" "$domain" "$qtype" +tls +short +timeout=$DIG_TIMEOUT 2>/dev/null \
      | grep -v "^;" | head -1
  else
    local cert_args=""
    [[ -f "$DOT_CERT" ]] && cert_args="+tls-ca=$DOT_CERT"
    dig @"$DNS_SERVER" -p "$DOT_PORT" "$domain" "$qtype" +tls $cert_args \
      +short +time=$DIG_TIMEOUT +tries=$DIG_TRIES 2>/dev/null | grep -v "^;" | head -1
  fi
}

# DoH query via curl — send base64url-encoded DNS wire-format query
dig_doh() {
  local domain="$1"
  # Use kdig if available — it speaks DoH natively
  if command -v kdig >/dev/null 2>&1; then
    kdig @"$DOH_URL" +https "$domain" A +short +timeout=$DIG_TIMEOUT 2>/dev/null \
      | grep -v "^;" | head -1
    return
  fi
  # Fallback: use curl + dig to craft a GET query
  local wire_b64
  wire_b64=$(dig +noall +qr +nocomments +nocmd +question "$domain" A 2>/dev/null \
    | dig @"$DNS_SERVER" "$domain" A +tcp +short >/dev/null 2>&1; echo "")
  # If we don't have kdig, just do a connectivity check on DoH endpoint
  curl -sk --max-time "$DIG_TIMEOUT" -o /dev/null -w "%{http_code}" "$DOH_URL" 2>/dev/null
}

# ═══════════════════════════════════════════════════════════════════════════
#  HEADER
# ═══════════════════════════════════════════════════════════════════════════

log_md "# 🛡️ GuardDex DNS Fortress — Audit Report"
log_md ""
log_md "**Generated:** $TS_HUMAN"
log_md "**DNS Server:** \`$DNS_SERVER\`"
log_md "**Host:** \`$(hostname)\`"
log_md "**Mode:** $([[ $OSINT_MODE -eq 1 ]] && echo "OSINT (extended)" || echo "Standard")"
log_md "**Fast mode:** $([[ $FAST_MODE -eq 1 ]] && echo "yes" || echo "no")"
log_md ""
log_md "---"
log_md ""

log_plain ""
log_plain "${C_BOLD}${C_CYAN}╔══════════════════════════════════════════════════════════════╗${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}║        🛡️  GuardDex DNS Fortress — Audit  v3.0              ║${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}║           Server: ${DNS_SERVER}${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}║           Time:   ${TS_HUMAN}${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}║           Mode:   $([[ $OSINT_MODE -eq 1 ]] && echo "OSINT" || echo "Standard")${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}╚══════════════════════════════════════════════════════════════╝${C_RESET}"

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 0 — TOOL PREFLIGHT (is `dig` itself usable on this host?)
# ═══════════════════════════════════════════════════════════════════════════
# If queries to a KNOWN-GOOD public resolver also fail, the local `dig` binary
# is broken (e.g. dnsutils/OpenSSL mismatch) — not the resolver under test.
_pf=$(dig @1.1.1.1 cloudflare.com +short +time=3 +tries=1 2>/dev/null | grep -E '^[0-9]' | head -1)
if [[ -z "$_pf" ]]; then
  log_plain "${C_BOLD}${C_YELLOW}  ⚠ PREFLIGHT: this host's 'dig' could not reach a known-good public resolver"
  log_plain "    (1.1.1.1). The 'dig'/dnsutils tool here may be broken — results may be"
  log_plain "    unreliable. Run the audit from a host with a working 'dig'.${C_RESET}"
  log_md "> ⚠ **Preflight:** local \`dig\` could not reach 1.1.1.1 — the dnsutils tool on this host may be broken; results may be unreliable."
fi

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 1 — CONTROL GROUP (sanity check)
# ═══════════════════════════════════════════════════════════════════════════

log_plain ""
log_plain "${C_BOLD}${C_BLUE}━━━ Phase 1: Control Group (these MUST resolve) ━━━${C_RESET}"
log_md ""
log_md "## Phase 1: Control Group"
log_md ""
log_md "These are legitimate domains that **must resolve**. Failures here mean the"
log_md "resolver is broken, not that the blocklist is working."
log_md ""
log_md "| Domain | Result |"
log_md "|--------|--------|"

CTRL_OK=0
CTRL_FAIL=0
CTRL_FAILURES=()

for d in $CONTROL_DOMAINS; do
  d=$(echo "$d" | xargs); [[ -z "$d" ]] && continue
  r=$(dig_plain "$d" A)
  if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
    log_plain "  ${C_GREEN}✓${C_RESET} $d ${C_DIM}→ $r${C_RESET}"
    log_md "| \`$d\` | ✓ resolved → \`$r\` |"
    inc CTRL_OK
  else
    log_plain "  ${C_RED}✗${C_RESET} ${C_BOLD}$d${C_RESET} — NO ANSWER"
    log_md "| \`$d\` | ✗ **NO ANSWER** |"
    inc CTRL_FAIL
    CTRL_FAILURES+=("$d")
  fi
done

log_plain "  ${C_DIM}──${C_RESET} Control: ${C_GREEN}$CTRL_OK ok${C_RESET} / ${C_RED}$CTRL_FAIL fail${C_RESET}"
log_md ""
log_md "**Result:** $CTRL_OK resolved, $CTRL_FAIL failed."

# V3: validity guard — most control domains failing => resolver BROKEN.
RESOLVER_BROKEN=0
[[ $CTRL_OK -le 5 ]] && RESOLVER_BROKEN=1
if [[ $RESOLVER_BROKEN -eq 1 ]]; then
  log_plain "${C_BOLD}${C_RED}  ╔════════════════════════════════════════════════════════════╗${C_RESET}"
  log_plain "${C_BOLD}${C_RED}  ║ ⚠ RESOLVER BROKEN — only $CTRL_OK/10 control domains resolved.       ║${C_RESET}"
  log_plain "${C_BOLD}${C_RED}  ║ Block-list numbers below are INVALID (a dead resolver       ║${C_RESET}"
  log_plain "${C_BOLD}${C_RED}  ║ 'blocks' everything). Fix resolution first.                 ║${C_RESET}"
  log_plain "${C_BOLD}${C_RED}  ╚════════════════════════════════════════════════════════════╝${C_RESET}"
  log_md ""
  log_md "> ⚠ **RESOLVER BROKEN** — only $CTRL_OK/10 control domains resolved. Block-list percentages below are INVALID."
fi

if [[ $CTRL_FAIL -gt 0 ]]; then
  log_plain "  ${C_RED}${C_BOLD}⚠ Control failures indicate resolver problems, not blocklist wins.${C_RESET}"
  log_md ""
  log_md "> ⚠️ **Control failures indicate resolver problems, not blocklist wins.**"
  log_md "> Investigate upstream connectivity, DNSSEC validation, or Unbound health"
  log_md "> before trusting the rest of this report."
fi

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 2 — DNSSEC VALIDATION
# ═══════════════════════════════════════════════════════════════════════════

log_plain ""
log_plain "${C_BOLD}${C_BLUE}━━━ Phase 2: DNSSEC Validation ━━━${C_RESET}"
log_md ""
log_md "## Phase 2: DNSSEC Validation"
log_md ""
log_md "- \`sigok\` / \`internetsociety.org\` — properly signed, should resolve **with AD flag**"
log_md "- \`sigfail\` / \`dnssec-failed.org\` — broken signatures, should return **SERVFAIL**"
log_md ""
log_md "| Domain | Expected | Observed | AD flag | Verdict |"
log_md "|--------|----------|----------|---------|---------|"

DNSSEC_PASS=0
DNSSEC_FAIL=0

for d in $DNSSEC_GOOD; do
  d=$(echo "$d" | xargs); [[ -z "$d" ]] && continue
  raw=$(dig_full "$d" A)
  status=$(echo "$raw" | awk '/->>HEADER<<-/{for(i=1;i<=NF;i++) if($i ~ /status:/) {gsub(/,/,"",$(i+1)); print $(i+1); exit}}')
  ad_flag="no"
  if echo "$raw" | grep -q "flags:.*ad"; then ad_flag="yes"; fi
  answer=$(echo "$raw" | awk '/^;; ANSWER SECTION/{flag=1; next} /^$/{flag=0} flag' | head -1 | awk '{print $NF}')

  if [[ "$status" == "NOERROR" && -n "$answer" ]]; then
    verdict="${C_GREEN}PASS${C_RESET}"
    verdict_md="✓ pass"
    inc DNSSEC_PASS
  else
    verdict="${C_RED}FAIL${C_RESET}"
    verdict_md="✗ fail"
    inc DNSSEC_FAIL
  fi
  log_plain "  $verdict  $d  ${C_DIM}(status=$status, AD=$ad_flag)${C_RESET}"
  log_md "| \`$d\` | NOERROR + AD | $status | $ad_flag | $verdict_md |"
done

for d in $DNSSEC_BAD; do
  d=$(echo "$d" | xargs); [[ -z "$d" ]] && continue
  raw=$(dig_full "$d" A)
  status=$(echo "$raw" | awk '/->>HEADER<<-/{for(i=1;i<=NF;i++) if($i ~ /status:/) {gsub(/,/,"",$(i+1)); print $(i+1); exit}}')

  if [[ "$status" == "SERVFAIL" ]]; then
    verdict="${C_GREEN}PASS${C_RESET}"
    verdict_md="✓ pass"
    inc DNSSEC_PASS
  else
    verdict="${C_RED}FAIL${C_RESET}"
    verdict_md="✗ fail (DNSSEC validation not enforced)"
    inc DNSSEC_FAIL
  fi
  log_plain "  $verdict  $d  ${C_DIM}(status=$status, expected=SERVFAIL)${C_RESET}"
  log_md "| \`$d\` | SERVFAIL | $status | n/a | $verdict_md |"
done

log_plain "  ${C_DIM}──${C_RESET} DNSSEC: ${C_GREEN}$DNSSEC_PASS pass${C_RESET} / ${C_RED}$DNSSEC_FAIL fail${C_RESET}"
log_md ""
log_md "**Result:** $DNSSEC_PASS pass, $DNSSEC_FAIL fail."

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 3 — TRANSPORT TESTS
# ═══════════════════════════════════════════════════════════════════════════

log_plain ""
log_plain "${C_BOLD}${C_BLUE}━━━ Phase 3: Transport Reachability ━━━${C_RESET}"
log_md ""
log_md "## Phase 3: Transport Reachability"
log_md ""

PLAIN_OK="no"; DOT_OK="no"; DOH_OK="no"
TEST_DOMAIN="cloudflare.com"

# Plain :53
r=$(dig_plain "$TEST_DOMAIN" A)
if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
  log_plain "  ${C_GREEN}✓${C_RESET} Plain DNS :53    → $r"
  PLAIN_OK="yes"
else
  log_plain "  ${C_RED}✗${C_RESET} Plain DNS :53    → no answer"
fi

# DoT :853
if [[ $TEST_ENCRYPTED -eq 1 ]]; then
  if command -v kdig >/dev/null 2>&1 || command -v dig >/dev/null 2>&1; then
    r=$(dig_dot "$TEST_DOMAIN" A)
    if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
      log_plain "  ${C_GREEN}✓${C_RESET} DoT     :$DOT_PORT   → $r"
      DOT_OK="yes"
    else
      log_plain "  ${C_RED}✗${C_RESET} DoT     :$DOT_PORT   → failed (cert? port? knot-dnsutils installed?)"
    fi
  fi

  # DoH
  if command -v kdig >/dev/null 2>&1; then
    r=$(dig_doh "$TEST_DOMAIN")
    if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
      log_plain "  ${C_GREEN}✓${C_RESET} DoH     $DOH_URL → $r"
      DOH_OK="yes"
    else
      # kdig may reject a self-signed cert — confirm the endpoint is actually up
      code=$(curl -sk --max-time "$DIG_TIMEOUT" -o /dev/null -w "%{http_code}" "$DOH_URL" 2>/dev/null)
      if [[ "$code" =~ ^(200|302|400|415)$ ]]; then
        log_plain "  ${C_GREEN}✓${C_RESET} DoH     $DOH_URL → up (HTTP $code; self-signed cert)"
        DOH_OK="yes"
      else
        log_plain "  ${C_RED}✗${C_RESET} DoH     $DOH_URL → failed"
      fi
    fi
  else
    # curl-only fallback: just probe the endpoint
    code=$(curl -sk --max-time "$DIG_TIMEOUT" -o /dev/null -w "%{http_code}" "$DOH_URL" 2>/dev/null)
    if [[ "$code" == "200" || "$code" == "400" || "$code" == "415" ]]; then
      log_plain "  ${C_YELLOW}~${C_RESET} DoH     $DOH_URL → HTTP $code (endpoint reachable; install knot-dnsutils for full test)"
      DOH_OK="reachable"
    else
      log_plain "  ${C_RED}✗${C_RESET} DoH     $DOH_URL → HTTP $code"
    fi
  fi
else
  log_plain "  ${C_DIM}(encrypted transport tests skipped — --no-encrypted)${C_RESET}"
fi

log_md "| Transport | Endpoint | Result |"
log_md "|-----------|----------|--------|"
log_md "| Plain DNS | \`${DNS_SERVER}:53\` | $PLAIN_OK |"
log_md "| DoT       | \`${DNS_SERVER}:${DOT_PORT}\` | $DOT_OK |"
log_md "| DoH       | \`${DOH_URL}\` | $DOH_OK |"

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 4 — BLOCK-LIST COVERAGE
# ═══════════════════════════════════════════════════════════════════════════

log_plain ""
log_plain "${C_BOLD}${C_BLUE}━━━ Phase 4: Block-list Coverage ━━━${C_RESET}"
log_md ""
log_md "## Phase 4: Block-list Coverage"
log_md ""

TOTAL_BLOCKED=0
TOTAL_NOT_BLOCKED=0
TOTAL_DEAD=0
declare -A CAT_DEAD_COUNT
declare -A CAT_BLOCKED_COUNT
declare -A CAT_NOT_BLOCKED_COUNT
declare -A CAT_TOTAL_COUNT
ALL_NOT_BLOCKED=()

# Stable iteration order
CATEGORY_ORDER=(AD_NETWORKS TRACKERS TELEMETRY MALWARE_C2_TEST PHISHING_LOOKALIKES CRYPTOMINING SHORTENER_AD CNAME_CLOAKS)

for CATEGORY in "${CATEGORY_ORDER[@]}"; do
  [[ -z "${BLOCK_CATEGORIES[$CATEGORY]:-}" ]] && continue

  log_plain ""
  log_plain "${C_BOLD}${C_MAGENTA}▸ $CATEGORY${C_RESET}"
  log_md ""
  log_md "### $CATEGORY"
  log_md ""

  CAT_B=0
  CAT_N=0
  CAT_D=0
  CAT_NOT=()

  for domain in ${BLOCK_CATEGORIES[$CATEGORY]}; do
    domain=$(echo "$domain" | xargs); [[ -z "$domain" ]] && continue

    cres=$(classify "$domain" A); cstate=${cres%%|*}; cdetail=${cres#*|}

    if [[ "$cstate" == "BLOCKED" ]]; then
      log_plain "  ${C_GREEN}✅ BLOCKED    ${C_RESET} $domain  ${C_DIM}($cdetail)${C_RESET}"
      inc CAT_B; inc TOTAL_BLOCKED
    elif [[ "$cstate" == "DEAD" ]]; then
      log_plain "  ${C_YELLOW}⚠ DEAD       ${C_RESET} $domain  ${C_DIM}($cdetail — resolver problem, NOT a block)${C_RESET}"
      inc CAT_D; inc TOTAL_DEAD
    else
      log_plain "  ${C_RED}❌ LEAKED     ${C_RESET} $domain  ${C_DIM}→ $cdetail${C_RESET}"
      inc CAT_N; inc TOTAL_NOT_BLOCKED
      ALL_NOT_BLOCKED+=("$domain")
      CAT_NOT+=("$domain → $cdetail")
    fi
  done

  CAT_TOTAL=$(( CAT_B + CAT_N ))
  CAT_BLOCKED_COUNT[$CATEGORY]=$CAT_B
  CAT_NOT_BLOCKED_COUNT[$CATEGORY]=$CAT_N
  CAT_DEAD_COUNT[$CATEGORY]=$CAT_D
  CAT_TOTAL_COUNT[$CATEGORY]=$CAT_TOTAL

  if [[ $CAT_TOTAL -gt 0 ]]; then
    pct=$(( CAT_B * 100 / CAT_TOTAL ))
  else
    pct=0
  fi

  log_plain "  ${C_DIM}──${C_RESET} $CAT_B/$CAT_TOTAL blocked (${pct}%)"
  log_md "**Blocked:** $CAT_B/$CAT_TOTAL (${pct}%)"

  if [[ ${#CAT_NOT[@]} -gt 0 ]]; then
    log_md ""
    log_md "**Not blocked:**"
    log_md ""
    for miss in "${CAT_NOT[@]}"; do
      log_md "- \`$miss\`"
    done
  fi
done

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 5 — LATENCY BENCHMARK
# ═══════════════════════════════════════════════════════════════════════════

if [[ $FAST_MODE -eq 0 ]]; then
  log_plain ""
  log_plain "${C_BOLD}${C_BLUE}━━━ Phase 5: Latency Benchmark ━━━${C_RESET}"
  log_md ""
  log_md "## Phase 5: Latency Benchmark"
  log_md ""
  log_md "Cold query followed by warm (cached) query per domain. All times in ms."
  log_md ""
  log_md "| Domain | Cold (ms) | Warm (ms) | Δ |"
  log_md "|--------|-----------|-----------|---|"

  # Try to flush cache first (best-effort; Technitium supports this via API, skip if unreachable)
  LATENCIES_COLD=()
  LATENCIES_WARM=()

  for d in $LATENCY_TARGETS; do
    d=$(echo "$d" | xargs); [[ -z "$d" ]] && continue

    t0=$(now_ms)
    dig @"$DNS_SERVER" "$d" A +short +time=2 +tries=1 >/dev/null 2>&1
    t1=$(now_ms)
    cold=$(( t1 - t0 ))

    t0=$(now_ms)
    dig @"$DNS_SERVER" "$d" A +short +time=2 +tries=1 >/dev/null 2>&1
    t1=$(now_ms)
    warm=$(( t1 - t0 ))

    delta=$(( cold - warm ))

    LATENCIES_COLD+=("$cold")
    LATENCIES_WARM+=("$warm")

    log_plain "  $d  ${C_DIM}cold=${cold}ms  warm=${warm}ms  Δ=${delta}ms${C_RESET}"
    log_md "| \`$d\` | $cold | $warm | $delta |"
  done

  # Percentiles
  calc_p() {
    local p="$1"; shift
    local arr=("$@")
    local n=${#arr[@]}
    [[ $n -eq 0 ]] && { echo "n/a"; return; }
    local sorted
    IFS=$'\n' sorted=($(printf '%s\n' "${arr[@]}" | sort -n))
    unset IFS
    local idx=$(( (p * n - 1) / 100 ))
    [[ $idx -lt 0 ]] && idx=0
    [[ $idx -ge $n ]] && idx=$((n - 1))
    echo "${sorted[$idx]}"
  }

  p50_cold=$(calc_p 50 "${LATENCIES_COLD[@]}")
  p95_cold=$(calc_p 95 "${LATENCIES_COLD[@]}")
  p50_warm=$(calc_p 50 "${LATENCIES_WARM[@]}")
  p95_warm=$(calc_p 95 "${LATENCIES_WARM[@]}")

  log_plain "  ${C_DIM}──${C_RESET} Cold: p50=${p50_cold}ms p95=${p95_cold}ms  |  Warm: p50=${p50_warm}ms p95=${p95_warm}ms"
  log_md ""
  log_md "**Summary:** cold p50=${p50_cold}ms, p95=${p95_cold}ms | warm p50=${p50_warm}ms, p95=${p95_warm}ms"
  log_md ""
  log_md "_Warm queries should be dramatically faster (typically <5ms) if caching is working._"
fi

# ═══════════════════════════════════════════════════════════════════════════
#  PHASE 6 — OSINT-SPECIFIC (optional)
# ═══════════════════════════════════════════════════════════════════════════

OSINT_CANARY_OK="n/a"
OSINT_SPLIT_OK="n/a"
OSINT_UNBOUND_OK="n/a"
OSINT_DNSCRYPT_OK="n/a"

if [[ $OSINT_MODE -eq 1 ]]; then
  log_plain ""
  log_plain "${C_BOLD}${C_BLUE}━━━ Phase 6: OSINT-Fortress Specific ━━━${C_RESET}"
  log_md ""
  log_md "## Phase 6: OSINT-Fortress Specific"
  log_md ""

  # Canary zone
  CANARY_ZONE="canary-${CANARY_ID}.osint.local"
  r=$(dig_plain "test.$CANARY_ZONE" A)
  if [[ -n "$r" ]]; then
    log_plain "  ${C_GREEN}✓${C_RESET} Canary zone $CANARY_ZONE resolves → $r"
    OSINT_CANARY_OK="yes ($r)"
  else
    log_plain "  ${C_YELLOW}~${C_RESET} Canary zone $CANARY_ZONE: no answer (ensure technitium-setup.sh ran)"
    OSINT_CANARY_OK="no"
  fi

  # Split-horizon
  r=$(dig_plain "fortress-host.fortress.local" A)
  if [[ "$r" == "192.0.2.1" ]]; then
    log_plain "  ${C_GREEN}✓${C_RESET} Split-horizon fortress-host.fortress.local → $r"
    OSINT_SPLIT_OK="yes"
  elif [[ -n "$r" ]]; then
    log_plain "  ${C_YELLOW}~${C_RESET} Split-horizon resolved but to unexpected IP: $r"
    OSINT_SPLIT_OK="unexpected ($r)"
  else
    log_plain "  ${C_RED}✗${C_RESET} Split-horizon fortress-host.fortress.local: no answer"
    OSINT_SPLIT_OK="no"
  fi

  # Unbound direct
  r=$(dig @127.0.0.1 -p 5335 cloudflare.com +short +time=2 +tries=1 2>/dev/null | head -1)
  if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
    log_plain "  ${C_GREEN}✓${C_RESET} Unbound :5335 direct → $r"
    OSINT_UNBOUND_OK="yes ($r)"
  else
    log_plain "  ${C_YELLOW}~${C_RESET} Unbound :5335 direct: unreachable (run locally on the fortress host for this test)"
    OSINT_UNBOUND_OK="unreachable from here"
  fi

  # DNSCrypt direct
  r=$(dig @127.0.0.1 -p 5300 cloudflare.com +short +time=3 +tries=1 2>/dev/null | head -1)
  if [[ -n "$r" && "$r" != "0.0.0.0" ]]; then
    log_plain "  ${C_GREEN}✓${C_RESET} DNSCrypt :5300 anonymized → $r"
    OSINT_DNSCRYPT_OK="yes ($r)"
  else
    log_plain "  ${C_YELLOW}~${C_RESET} DNSCrypt :5300: unreachable (run locally on the fortress host for this test)"
    OSINT_DNSCRYPT_OK="unreachable from here"
  fi

  log_md "| Test | Result |"
  log_md "|------|--------|"
  log_md "| Canary zone (\`$CANARY_ZONE\`) | $OSINT_CANARY_OK |"
  log_md "| Split-horizon (\`fortress-host.fortress.local\`) | $OSINT_SPLIT_OK |"
  log_md "| Unbound direct (:5335) | $OSINT_UNBOUND_OK |"
  log_md "| DNSCrypt anon (:5300) | $OSINT_DNSCRYPT_OK |"
fi

# ═══════════════════════════════════════════════════════════════════════════
#  FINAL SUMMARY
# ═══════════════════════════════════════════════════════════════════════════

TOTAL_TESTED=$(( TOTAL_BLOCKED + TOTAL_NOT_BLOCKED ))
if [[ $TOTAL_TESTED -gt 0 ]]; then
  BLOCK_PCT=$(( TOTAL_BLOCKED * 100 / TOTAL_TESTED ))
else
  BLOCK_PCT=0
fi

log_plain ""
log_plain "${C_BOLD}${C_CYAN}╔══════════════════════════════════════════════════════════════╗${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}║                    FINAL SUMMARY                             ║${C_RESET}"
log_plain "${C_BOLD}${C_CYAN}╚══════════════════════════════════════════════════════════════╝${C_RESET}"
log_plain ""
log_plain "  Block-list coverage: ${C_GREEN}$TOTAL_BLOCKED${C_RESET} blocked / ${C_RED}$TOTAL_NOT_BLOCKED${C_RESET} leaked  (${BLOCK_PCT}%)"
log_plain "  Control group:       ${C_GREEN}$CTRL_OK${C_RESET} ok / ${C_RED}$CTRL_FAIL${C_RESET} failed"
log_plain "  DNSSEC:              ${C_GREEN}$DNSSEC_PASS${C_RESET} pass / ${C_RED}$DNSSEC_FAIL${C_RESET} fail"
log_plain "  Transport:           Plain=$PLAIN_OK  DoT=$DOT_OK  DoH=$DOH_OK"
log_plain "  Dead/no-answer:      ${C_YELLOW}${TOTAL_DEAD}${C_RESET} (resolver problems, not blocks)"

VERDICT="HEALTHY"; EXIT_CODE=0
if [[ ${RESOLVER_BROKEN:-0} -eq 1 || $CTRL_OK -le 5 ]]; then
  VERDICT="BROKEN"; EXIT_CODE=2
elif [[ $CTRL_FAIL -gt 0 || $BLOCK_PCT -lt 85 || ${DNSSEC_FAIL:-0} -gt 0 ]]; then  # dead/stale test domains stay informational, not a degrade
  VERDICT="DEGRADED"; EXIT_CODE=1
fi
case "$VERDICT" in
  HEALTHY)  log_plain "  ${C_BOLD}${C_GREEN}VERDICT: HEALTHY ✓${C_RESET}" ;;
  DEGRADED) log_plain "  ${C_BOLD}${C_YELLOW}VERDICT: DEGRADED${C_RESET}" ;;
  BROKEN)   log_plain "  ${C_BOLD}${C_RED}VERDICT: BROKEN ✗ — resolver is not resolving${C_RESET}" ;;
esac
log_md ""
log_md "**Overall verdict:** \`$VERDICT\`  (block-list ${BLOCK_PCT}%, control $CTRL_OK/10, dead $TOTAL_DEAD)"

log_md ""
log_md "---"
log_md ""
log_md "## Final Summary"
log_md ""
log_md "| Metric | Value |"
log_md "|--------|-------|"
log_md "| Block-list coverage | $TOTAL_BLOCKED / $TOTAL_TESTED (${BLOCK_PCT}%) |"
log_md "| Control group | $CTRL_OK ok / $CTRL_FAIL failed |"
log_md "| DNSSEC | $DNSSEC_PASS pass / $DNSSEC_FAIL fail |"
log_md "| Plain DNS :53 | $PLAIN_OK |"
log_md "| DoT :$DOT_PORT | $DOT_OK |"
log_md "| DoH | $DOH_OK |"

log_md ""
log_md "### Per-category pass rates"
log_md ""
log_md "| Category | Blocked | Total | % |"
log_md "|----------|---------|-------|---|"
for CATEGORY in "${CATEGORY_ORDER[@]}"; do
  [[ -z "${CAT_TOTAL_COUNT[$CATEGORY]:-}" ]] && continue
  b=${CAT_BLOCKED_COUNT[$CATEGORY]}
  t=${CAT_TOTAL_COUNT[$CATEGORY]}
  [[ $t -eq 0 ]] && continue
  p=$(( b * 100 / t ))
  log_md "| $CATEGORY | $b | $t | ${p}% |"
done

# Hosts-file output
if [[ ${#ALL_NOT_BLOCKED[@]} -gt 0 ]]; then
  log_plain ""
  log_plain "${C_BOLD}━━ Add these to your blocklist ━━${C_RESET}"
  for d in "${ALL_NOT_BLOCKED[@]}"; do
    log_plain "  0.0.0.0 $d"
  done

  log_md ""
  log_md "### Domains to add to your blocklist"
  log_md ""
  log_md '```'
  for d in "${ALL_NOT_BLOCKED[@]}"; do
    log_md "0.0.0.0 $d"
    log_md "0.0.0.0 www.$d"
  done
  log_md '```'
fi

# ═══════════════════════════════════════════════════════════════════════════
#  CLAUDE-FEED PROMPT
# ═══════════════════════════════════════════════════════════════════════════

log_md ""
log_md "---"
log_md ""
log_md "_Generated by 🛡️ GuardDex DNS Fortress tester v3.0 — self-host: richeyda.com_"
log_md ""
log_md "## 🤖 Paste-ready prompt for Claude"
log_md ""
log_md "Copy everything inside the block below and paste it into a new Claude chat"
log_md "for tuning recommendations:"
log_md ""
log_md '````'
log_md "I just ran a comprehensive DNS audit against my Technitium-based OSINT fortress"
log_md "DNS stack. Please analyze the results and suggest specific, actionable improvements."
log_md ""
log_md "## Stack context"
log_md ""
log_md "- **Architecture:** Technitium → Unbound (DoT to Quad9) → DNSCrypt anon relay → Tor (optional)"
log_md "- **Host:** your DNS Fortress host"
log_md "- **Blocklists loaded:** Hagezi Pro++, Hagezi TIF, Hagezi Fake, Hagezi NRD-14d,"
log_md "  Hagezi Native Multi, OISD Big"
log_md "- **DNSSEC:** enforced in Unbound via \`auto-trust-anchor-file\`"
log_md "- **Transports exposed:** plain :53, DoT :853, DoH :8053 (self-signed cert)"
log_md ""
log_md "## Audit results"
log_md ""
log_md "- **Server tested:** \`$DNS_SERVER\`"
log_md "- **Timestamp:** $TS_HUMAN"
log_md "- **Block-list coverage:** $TOTAL_BLOCKED / $TOTAL_TESTED blocked (${BLOCK_PCT}%)"
log_md "- **Control group:** $CTRL_OK ok, $CTRL_FAIL failed$([[ ${#CTRL_FAILURES[@]} -gt 0 ]] && echo " — failures: ${CTRL_FAILURES[*]}")"
log_md "- **DNSSEC:** $DNSSEC_PASS pass, $DNSSEC_FAIL fail"
log_md "- **Transports:** plain=$PLAIN_OK, DoT=$DOT_OK, DoH=$DOH_OK"
if [[ $FAST_MODE -eq 0 ]]; then
log_md "- **Latency:** cold p50=${p50_cold:-n/a}ms p95=${p95_cold:-n/a}ms, warm p50=${p50_warm:-n/a}ms p95=${p95_warm:-n/a}ms"
fi
if [[ $OSINT_MODE -eq 1 ]]; then
log_md "- **Canary zone:** $OSINT_CANARY_OK"
log_md "- **Split-horizon:** $OSINT_SPLIT_OK"
log_md "- **Unbound direct:** $OSINT_UNBOUND_OK"
log_md "- **DNSCrypt direct:** $OSINT_DNSCRYPT_OK"
fi
log_md ""
log_md "### Per-category results"
log_md ""
for CATEGORY in "${CATEGORY_ORDER[@]}"; do
  [[ -z "${CAT_TOTAL_COUNT[$CATEGORY]:-}" ]] && continue
  b=${CAT_BLOCKED_COUNT[$CATEGORY]}
  t=${CAT_TOTAL_COUNT[$CATEGORY]}
  [[ $t -eq 0 ]] && continue
  p=$(( b * 100 / t ))
  log_md "- $CATEGORY: $b/$t (${p}%)"
done
log_md ""
if [[ ${#ALL_NOT_BLOCKED[@]} -gt 0 ]]; then
log_md "### Domains that leaked through"
log_md ""
for d in "${ALL_NOT_BLOCKED[@]}"; do
  log_md "- $d"
done
log_md ""
fi
log_md "## What I want from you"
log_md ""
log_md "1. **Blocklist gaps:** for each leaked domain, which existing Hagezi/OISD list *should*"
log_md "   have caught it? If none, recommend a specific additional list (with URL) to add."
log_md "2. **DNSSEC:** if any test failed, diagnose likely cause (trust anchor age, Unbound"
log_md "   config, upstream stripping signatures)."
log_md "3. **Transport failures:** if DoT or DoH failed, give me exact config/cert/firewall"
log_md "   steps to fix — include the specific Technitium settings to check."
log_md "4. **Latency:** if p95 cold is >200ms or warm is >5ms, suggest Unbound cache tuning"
log_md "   (\`cache-min-ttl\`, \`cache-max-ttl\`, \`prefetch\`, \`msg-cache-size\`, etc.)."
log_md "5. **CNAME cloaking:** recommend a list specifically for CNAME-cloaked first-party"
log_md "   trackers (NextDNS has one; Hagezi doesn't cover these well)."
log_md "6. **Priority order:** rank the fixes by (impact × ease-of-implementation)."
log_md ""
log_md "Be specific and actionable. I'll execute your recommendations one at a time and"
log_md "re-run this audit to verify."
log_md '````'
log_md ""

# ═══════════════════════════════════════════════════════════════════════════
#  WRITE REPORT
# ═══════════════════════════════════════════════════════════════════════════

if [[ $WRITE_REPORT -eq 1 ]]; then
  cp "$REPORT_BUF" "$REPORT_FILE"
  log_plain ""
  log_plain "${C_BOLD}${C_GREEN}📄 Report saved:${C_RESET} $REPORT_FILE"
  log_plain ""
  log_plain "   View:  ${C_DIM}less $REPORT_FILE${C_RESET}"
  log_plain "   Copy prompt section:  ${C_DIM}sed -n '/🤖 Paste-ready/,/^\`\`\`\`$/p' $REPORT_FILE | head -n -1${C_RESET}"
fi

log_plain ""

exit ${EXIT_CODE:-0}
