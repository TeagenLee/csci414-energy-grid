#!/usr/bin/env bash
# Northbound REST client for the SDN controller.
#   ./ops/sdnctl.sh status
#   ./ops/sdnctl.sh mode chain|direct
#   ./ops/sdnctl.sh failmode open|secure
#   ./ops/sdnctl.sh quarantine meter2      ./ops/sdnctl.sh release meter2
#   ./ops/sdnctl.sh flows                  (flow table straight from the switch)
set -euo pipefail
API=${SDN_API:-http://127.0.0.1:8080}
case "${1:-status}" in
  status)     curl -s "$API/sdn/status" ;;
  mode)       curl -s -X POST "$API/sdn/mode/$2" ;;
  failmode)   curl -s -X POST "$API/sdn/failmode/$2" ;;
  quarantine) curl -s -X POST "$API/sdn/quarantine/$2" ;;
  release)    curl -s -X DELETE "$API/sdn/quarantine/$2" ;;
  flows)      sudo ovs-ofctl -O OpenFlow13 dump-flows br-sdn --names 2>/dev/null || sudo ovs-ofctl -O OpenFlow13 dump-flows br-sdn ;;
  *) echo "usage: $0 status|mode X|failmode X|quarantine H|release H|flows"; exit 1 ;;
esac
