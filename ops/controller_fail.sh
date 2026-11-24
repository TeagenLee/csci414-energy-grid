#!/usr/bin/env bash
# LAST TASK - Experiment 3c: SDN CONTROLLER FAILURE (run with sudo).
# OVS runs fail_mode=secure: installed flows keep forwarding, but no new policy can be pushed.
set -uo pipefail
cd "$(dirname "$0")/.."
OUT=ops/results/sdn; mkdir -p $OUT
LOG=$OUT/exp3c_controller_fail.txt; : > $LOG
ts() { date '+%H:%M:%S.%3N'; }
say() { echo "$(ts) $*" | tee -a $LOG; }

./ops/sdn_path.sh on >/dev/null
./ops/sdnctl.sh mode chain >/dev/null
docker exec meter python meter_sim.py watch --label "sdn_controller_fail" --duration 40 \
  > "$OUT/watch_controller_fail.log" 2>&1 &
W=$!
sleep 8
say ">>> FAILURE: docker kill sdn-controller (controller crash)"
docker kill sdn-controller >/dev/null
sleep 6
say "switch -> controller: $(ovs-vsctl get controller br-sdn is_connected) (false = disconnected)"
say "flows still on the switch: $(ovs-ofctl -O OpenFlow13 dump-flows br-sdn | grep -c cookie)"
say "REST call while controller is down: $(curl -s -m 2 -X POST http://127.0.0.1:8080/sdn/mode/direct >/dev/null && echo accepted || echo FAILED - no new policy possible)"
sleep 8
say ">>> RECOVERY: docker start sdn-controller"
docker start sdn-controller >/dev/null
until curl -sf -m1 http://127.0.0.1:8080/sdn/status >/dev/null; do sleep 0.5; done
sleep 3
say "switch -> controller: $(ovs-vsctl get controller br-sdn is_connected)"
wait $W
say "client view:"; grep -E "OUTAGE|RECOVERED|done" "$OUT/watch_controller_fail.log" | tee -a $LOG
