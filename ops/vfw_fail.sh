#!/usr/bin/env bash
# LAST TASK - Experiment 3b: vFW (VNF) FAILURE + RECOVERY (run with sudo).
#   sudo ./ops/vfw_fail.sh open     controller reroutes around the dead vFW (availability first)
#   sudo ./ops/vfw_fail.sh secure   controller blocks traffic until the vFW is back (security first)
set -uo pipefail
cd "$(dirname "$0")/.."
FM=${1:-open}
OUT=ops/results/sdn; mkdir -p $OUT
LOG=$OUT/exp3b_vfw_fail_${FM}.txt; : > $LOG
ts() { date '+%H:%M:%S.%3N'; }
say() { echo "$(ts) $*" | tee -a $LOG; }
m2() { docker exec meter2 curl -s -o /dev/null -w "%{http_code}" --max-time 2 --cacert /certs/api.crt https://10.10.2.10:8443/health || true; }

./ops/sdn_path.sh on >/dev/null
./ops/sdnctl.sh mode chain >/dev/null
./ops/sdnctl.sh failmode "$FM" >/dev/null
say "BEFORE: $(./ops/sdnctl.sh status | grep effective_path)   meter2 test -> HTTP $(m2)"

say "client watch started (meter, 1 request / 0.5 s, 45 s)"
docker exec meter python meter_sim.py watch --label "sdn_vfw_fail_${FM}" --duration 45 \
  > "$OUT/watch_vfw_fail_${FM}.log" 2>&1 &
W=$!
sleep 8

say ">>> FAILURE: docker kill vfw (VNF crash)"
docker kill vfw >/dev/null
sleep 2
say "controller view: $(./ops/sdnctl.sh status | grep effective_path)"
say "meter2 (unregistered) test while vFW is down -> HTTP $(m2)"
./ops/sdnctl.sh flows > "$OUT/flows_exp3b_${FM}_during.txt"
sleep 10

say ">>> RECOVERY: docker start vfw + re-plug into br-sdn"
docker start vfw >/dev/null
./ops/sdn_up.sh vfw >/dev/null
sleep 2
say "controller view: $(./ops/sdnctl.sh status | grep effective_path)"
say "meter2 test after recovery -> HTTP $(m2)"

wait $W
say "controller event log:"
./ops/sdnctl.sh status | python3 -c "import json,sys; [print('   ',e) for e in json.load(sys.stdin)['recent_events']]" | tee -a $LOG
say "client view:"; grep -E "OUTAGE|RECOVERED|done" "$OUT/watch_vfw_fail_${FM}.log" | tee -a $LOG
./ops/sdnctl.sh failmode open >/dev/null
