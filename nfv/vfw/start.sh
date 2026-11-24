#!/bin/sh
# vFW entrypoint: wait for the SDN switch ports (vin/vout) to be plugged in by
# ops/sdn_up.sh, bridge them, load the firewall rules, then stay running.
echo "vFW: waiting for interfaces vin + vout..."
while ! ip link show vin >/dev/null 2>&1 || ! ip link show vout >/dev/null 2>&1; do sleep 0.5; done
ip link add br0 type bridge 2>/dev/null || true
ip link set vin master br0
ip link set vout master br0
ip link set vin up; ip link set vout up; ip link set br0 up
nft -f ${VFW_RULES:-/vfw/vfw.nft}
echo "vFW: bridge br0 = vin + vout, rules loaded $(date '+%F %T')"
nft list ruleset
exec sleep infinity
