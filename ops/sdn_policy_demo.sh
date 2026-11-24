#!/usr/bin/env bash
# LAST TASK - Experiment 3a: POLICY CHANGE through the controller's REST API (run with sudo).
# Shows who can reach the API in each policy, with flow tables + vFW counters as evidence.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=ops/results/sdn; mkdir -p $OUT
LOG=$OUT/exp3a_policy.txt; : > $LOG
say() { echo "$*" | tee -a $LOG; }
try() {   # $1 = container
  local r
  r=$(docker exec "$1" curl -s -o /dev/null -w "%{http_code} %{time_total}s" --max-time 3 \
        --cacert /certs/api.crt https://10.10.2.10:8443/health || true)
  case "$r" in 200*) say "    $1 -> API : ALLOWED  (HTTP $r)";; *) say "    $1 -> API : BLOCKED  (no response in 3s)";; esac
}
step() { say; say "=== $1   $(date '+%T')"; }

./ops/sdn_path.sh on >/dev/null

step "A) SDN direct (vFW bypassed) - both devices reach the API"
./ops/sdnctl.sh mode direct | grep -E '"effective_path"|api_ms' | tee -a $LOG
try meter; try meter2

step "B) SDN chain through vFW - vFW drops the unregistered meter2"
docker exec vfw nft reset counters >/dev/null
./ops/sdnctl.sh mode chain | grep -E '"effective_path"|api_ms' | tee -a $LOG
try meter; try meter2
say "  vFW counters:"; docker exec vfw nft list ruleset | grep -E "counter packets [1-9]" | sed 's/^\s*/    /' | tee -a $LOG

step "C) SDN quarantine meter2 at the switch (direct mode, no vFW)"
./ops/sdnctl.sh mode direct >/dev/null
./ops/sdnctl.sh quarantine meter2 | grep -E '"effective_path"|"quarantined"' -A1 | tee -a $LOG
try meter; try meter2
say "  quarantine flow on the switch:"; ./ops/sdnctl.sh flows | grep "priority=300" | tee -a $LOG

step "D) release quarantine, back to chain (normal operating policy)"
./ops/sdnctl.sh release meter2 >/dev/null
./ops/sdnctl.sh mode chain | grep '"effective_path"' | tee -a $LOG
try meter; try meter2
./ops/sdnctl.sh flows > $OUT/flows_exp3a_final.txt
say; say "saved: $LOG"
