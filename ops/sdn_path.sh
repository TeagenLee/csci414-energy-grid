#!/usr/bin/env bash
# Chooses which path the meter container uses to reach the API/DB segments.
#   ./ops/sdn_path.sh off   -> ORIGINAL final-exam path (eth0, docker bridge, 10.10.1.254)
#   ./ops/sdn_path.sh on    -> NEW SDN path (sdn0, OVS br-sdn, 10.10.4.254)
#   ./ops/sdn_path.sh show
set -euo pipefail
case "${1:-show}" in
  on)  for n in 10.10.2.0/24 10.10.3.0/24; do docker exec meter ip route replace $n via 10.10.4.254 dev sdn0; done
       echo "meter now routes through the SDN switch" ;;
  off) for n in 10.10.2.0/24 10.10.3.0/24; do docker exec meter ip route replace $n via 10.10.1.254 dev eth0; done
       echo "meter back on the original path" ;;
  show) ;;
  *) echo "usage: $0 on|off|show"; exit 1 ;;
esac
docker exec meter ip route
echo "--- route used to reach the API:"; docker exec meter ip route get 10.10.2.10
