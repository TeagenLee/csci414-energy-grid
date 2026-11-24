#!/usr/bin/env bash
# Removes the SDN segment and puts the meter back on its original path. Run with sudo.
cd "$(dirname "$0")/.."
docker exec meter sh -c 'for n in 10.10.2.0/24 10.10.3.0/24; do ip route replace $n via 10.10.1.254 dev eth0; done' 2>/dev/null
ovs-vsctl --if-exists del-br br-sdn
for v in veth-meter veth-meter2 vfw-in vfw-out veth-router; do ip link del $v 2>/dev/null; done
echo "SDN segment removed; meter on original path"
