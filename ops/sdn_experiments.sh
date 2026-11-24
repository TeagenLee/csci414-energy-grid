#!/usr/bin/env bash
# LAST TASK - Experiments 1 and 2 (run with sudo).
# Identical workload as the final exam (ping + iperf3 + bench) under:
#   sdn_exp1_baseline    original final-exam path (no SDN, no NFV)
#   sdn_exp2_direct      SDN switch only (vFW bypassed by controller policy)
#   sdn_exp2_chain       SDN + NFV: switch steers traffic through the vFW
# Each condition is repeated REPS times (default 3).
set -euo pipefail
cd "$(dirname "$0")/.."
REPS=${REPS:-3}
OUT=ops/results/sdn; mkdir -p $OUT
BENCH="python meter_sim.py bench --meters 5 --batches 20 --batch-size 50"

measure() {   # $1 = label
  for r in $(seq 1 "$REPS"); do
    echo "---- $1 run $r/$REPS ----"
    { echo "### $1 run $r  $(date '+%F %T')"
      docker exec meter ip route get 10.10.2.10 | head -1
      docker exec meter ping -c 20 -i 0.2 10.10.2.10 | tail -2
      docker exec meter iperf3 -c 10.10.2.10 -t 10 | tail -4
    } 2>&1 | tee -a "$OUT/net_$1.txt"
    docker exec meter $BENCH --label "$1" | grep -E "throughput|post_p50|get_p50|errors"
    sleep 2
  done
}

./ops/impair.sh clear >/dev/null

echo "################ EXPERIMENT 1: BASELINE (original path)  $(date '+%T')"
./ops/sdn_path.sh off >/dev/null
measure sdn_exp1_baseline

echo "################ EXPERIMENT 2a: SDN ONLY (direct)  $(date '+%T')"
./ops/sdn_path.sh on >/dev/null
./ops/sdnctl.sh mode direct >/dev/null
./ops/sdnctl.sh flows > "$OUT/flows_exp2_direct.txt"
measure sdn_exp2_direct
./ops/sdnctl.sh flows > "$OUT/flows_exp2_direct_after.txt"

echo "################ EXPERIMENT 2b: SDN + NFV (chain through vFW)  $(date '+%T')"
./ops/sdnctl.sh mode chain >/dev/null
docker exec vfw nft reset counters >/dev/null 2>&1 || true
./ops/sdnctl.sh flows > "$OUT/flows_exp2_chain.txt"
measure sdn_exp2_chain
./ops/sdnctl.sh flows > "$OUT/flows_exp2_chain_after.txt"
docker exec vfw nft list ruleset > "$OUT/vfw_counters_exp2_chain.txt"

echo; echo "################ SUMMARY"
python3 ops/sdn_summary.py | tee "$OUT/summary_exp1_exp2.txt"
