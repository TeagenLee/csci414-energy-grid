#!/usr/bin/env bash
# Builds the SDN segment (10.10.4.0/24) on the VM host with Open vSwitch and
# plugs the containers into it. Run with sudo.
#
#   sudo ./ops/sdn_up.sh          -> bridge + all ports (meter, meter2, vfw, router)
#   sudo ./ops/sdn_up.sh vfw      -> re-plug only the vFW (after it was restarted)
#
# OVS port numbers are pinned so the controller can rely on them:
#   1 meter  2 meter2  3 vfw-in  4 vfw-out  5 router
set -euo pipefail
cd "$(dirname "$0")/.."
BR=br-sdn
CTRL=${CTRL:-tcp:127.0.0.1:6653}
DATAPATH=${OVS_DATAPATH:-system}      # system = kernel datapath (GCP VM)

# --- how to reach a container's network namespace ---------------------------
if [ "${TEST_NETNS:-0}" = 1 ]; then            # sandbox testing: plain netns
  ns_target() { echo "$1"; }
  in_ns() { local n=$1; shift; ip netns exec "$n" "$@"; }
else
  ns_target() { docker inspect -f '{{.State.Pid}}' "$1"; }
  in_ns() { local pid; pid=$(docker inspect -f '{{.State.Pid}}' "$1"); shift; nsenter -t "$pid" -n "$@"; }
fi

# attach <container> <ifname in container> <host veth> <ofport> [ip/cidr] [mac]
attach() {
  local c=$1 ifn=$2 hv=$3 ofp=$4 addr=${5:-} mac=${6:-}
  ip link del "$hv" 2>/dev/null || true
  ovs-vsctl --if-exists del-port $BR "$hv"
  ip link add "$hv" type veth peer name "tmp$ofp"
  ip link set "tmp$ofp" netns "$(ns_target "$c")"
  in_ns "$c" ip link set "tmp$ofp" name "$ifn"
  [ -n "$mac" ] && in_ns "$c" ip link set "$ifn" address "$mac"
  [ -n "$addr" ] && in_ns "$c" ip addr replace "$addr" dev "$ifn"
  in_ns "$c" ip link set "$ifn" up
  if [ "$DATAPATH" = netdev ]; then              # userspace datapath needs csum offload off
    in_ns "$c" ethtool -K "$ifn" tx off >/dev/null 2>&1 || true
    ethtool -K "$hv" tx off >/dev/null 2>&1 || true
  fi
  ovs-vsctl add-port $BR "$hv" -- set Interface "$hv" ofport_request="$ofp"
  ip link set "$hv" up
  printf "  port %s  %-8s %-6s -> %-7s %s\n" "$ofp" "$hv" "$c" "$ifn" "$addr"
}

plug_vfw() {
  attach vfw vin  vfw-in  3
  attach vfw vout vfw-out 4
}

if [ "${1:-all}" = vfw ]; then
  echo "re-plugging vFW into $BR"; plug_vfw; exit 0
fi

# kernel pieces the vFW container needs (containers cannot load modules themselves)
modprobe -a openvswitch bridge nf_tables nft_limit nft_meta_bridge 2>/dev/null || true

echo "[1/4] OVS bridge $BR (fail_mode=secure, OpenFlow13, controller $CTRL)"
ovs-vsctl --may-exist add-br $BR -- set bridge $BR datapath_type="$DATAPATH"
ovs-vsctl set bridge $BR protocols=OpenFlow13 fail_mode=secure
ovs-vsctl set-controller $BR "$CTRL"
ip link set $BR up

echo "[2/4] plugging containers into the switch"
attach meter  sdn0 veth-meter  1 10.10.4.10/24  02:00:0a:0a:04:0a
attach meter2 sdn0 veth-meter2 2 10.10.4.20/24  02:00:0a:0a:04:14
plug_vfw
attach router sdn0 veth-router 5 10.10.4.254/24 02:00:0a:0a:04:fe

echo "[3/4] routes"
in_ns meter2 ip route replace default via 10.10.4.254 dev sdn0
for c in api db; do                                       # return path to the new segment
  gw=$([ $c = api ] && echo 10.10.2.254 || echo 10.10.3.254)
  in_ns $c ip route replace 10.10.4.0/24 via $gw
done
echo "  meter2 default -> 10.10.4.254 ; api/db 10.10.4.0/24 -> router"
echo "  (meter still uses the ORIGINAL path until: ./ops/sdn_path.sh on)"

echo "[4/4] switch state"
sleep 2
ovs-vsctl show
ovs-ofctl -O OpenFlow13 show $BR | grep -E "^ [0-9]+\(" || true
