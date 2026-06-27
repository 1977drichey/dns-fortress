#!/bin/bash
# 🛡️ GuardDex DNS Fortress — fleet audit. Runs the v3 tester against each
# resolver and prints one verdict line per box. Exit 2 if any are BROKEN, 1 if degraded.
# NOTE: run from a host whose `dig` works (the tester preflights for that).
SCRIPT="${SCRIPT:-$(cd "$(dirname "$0")" && pwd)/dns_test_comprehensive_v3.sh}"
SERVERS=("$@"); [[ ${#SERVERS[@]} -eq 0 ]] && SERVERS=(127.0.0.1)
worst=0
printf "%-16s  %-9s  %s\n" "RESOLVER" "VERDICT" "DETAIL"
printf "%-16s  %-9s  %s\n" "--------" "-------" "------"
for s in "${SERVERS[@]}"; do
  out=$(bash "$SCRIPT" --server "$s" --no-report --fast 2>/dev/null)
  v=$(echo "$out" | grep -aoE "VERDICT: [A-Z]+" | head -1 | awk '{print $2}')
  d=$(echo "$out" | grep -aE "coverage:" | head -1 | sed 's/\x1b\[[0-9;]*m//g' | xargs)
  case "$v" in BROKEN) worst=2 ;; DEGRADED) [[ $worst -lt 1 ]] && worst=1 ;; esac
  printf "%-16s  %-9s  %s\n" "$s" "${v:-?}" "$d"
done
exit $worst
