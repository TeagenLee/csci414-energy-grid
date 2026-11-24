# LAST TASK: SDN + NFV extension of the Energy Grid Telemetry Platform

CSCI 414/514, Dr. Cavalcanti. Extends our Option 9 final (same app, same data, same 3 segments,
same router firewall, same TLS API, same benchmark client). Nothing was rebuilt.

## What was added

| Piece | What it is | Where |
|---|---|---|
| SDN data plane | Open vSwitch bridge `br-sdn` on the VM host, new segment 10.10.4.0/24, `fail_mode=secure`, OpenFlow 1.3 | `ops/sdn_up.sh` |
| SDN control plane | `sdn-controller` container: os-ken (maintained fork of Ryu) app that programs every flow on `br-sdn` | `sdn/controller/grid_sdn.py` |
| Northbound API | REST on :8080 (`/sdn/status`, `/sdn/mode`, `/sdn/failmode`, `/sdn/quarantine`) | `ops/sdnctl.sh` |
| NFV | `vfw` container: transparent L2 virtual firewall (Linux bridge + nftables `bridge` table) | `nfv/vfw/` |
| Second device | `meter2` container (10.10.4.20), an unregistered device used for policy tests | `docker-compose.yml` |

## Architecture (updated)

```
                         sdn-controller (os-ken, host network)
                          | OpenFlow 1.3 tcp:6653      ^ REST :8080 (sdnctl.sh)
                          v                            |
 meter  10.10.4.10 --p1--+                             operator
 meter2 10.10.4.20 --p2--+  br-sdn (Open vSwitch)
                         +--p3 vin [ vfw: br0 + nftables ] vout p4--+
                         +--p5-- router sdn0 10.10.4.254           |
                                     |  (p4 -> p5 in chain mode) --+
 ORIGINAL PATH (still there):
 meter eth0 10.10.1.10 -- meters_net -- router 10.10.1.254

 router 10.10.2.254 -- api_net -- api 10.10.2.10:8443 (FastAPI, TLS)
 router 10.10.3.254 -- db_net  -- db  10.10.3.10:27017 (MongoDB)
```

Controller paths:

* **chain** (normal): meter -> p1 -> p3 vFW -> p4 -> p5 router -> API. Service function chaining.
* **direct**: meter -> p1 -> p5 router. SDN only, vFW bypassed.
* **quarantine X**: priority 300 drop rule on X's switch port, beats every other rule.
* **vFW failure**: the controller gets an OpenFlow PortStatus when p3/p4 disappear.
  `failmode open` reroutes to direct (availability), `failmode secure` drops meter traffic (security).
* Table-miss sends packets to the controller (Packet-In); they are logged once and dropped.

Defense in depth: the vFW allows only the registered meter (10.10.4.10) to reach the API.
The router firewall still allows the whole meter segment to the API and still blocks every meter from the DB.

## Setup (GCP VM, Ubuntu 24.04, project in ~/energy-grid)

```bash
sudo apt-get update && sudo apt-get install -y openvswitch-switch
cd ~/energy-grid
docker compose up -d --build --force-recreate
./ops/firewall.sh on
./ops/healthcheck.sh
sudo ./ops/sdn_up.sh
./ops/sdnctl.sh status
```

## Reproducing the experiments

```bash
sudo ./ops/sdn_experiments.sh          # Exp 1 baseline + Exp 2 SDN direct / SDN+NFV chain, 3 runs each
sudo ./ops/sdn_policy_demo.sh          # Exp 3a policy change through the REST API
sudo ./ops/vfw_fail.sh open            # Exp 3b vFW crash, fail-open
sudo ./ops/vfw_fail.sh secure          # Exp 3b vFW crash, fail-secure
sudo ./ops/controller_fail.sh          # Exp 3c controller crash
python3 ops/sdn_summary.py             # table of all results
```

All output lands in `ops/results/sdn/` plus `ops/results/summary.csv` (labels starting `sdn_`).

Workload is identical to the final: ping x20, iperf3 10 s, bench = 5 meters x 20 batches x 50 readings.

## Tear down

```bash
sudo ./ops/sdn_down.sh      # removes br-sdn, meter back on the original path
docker compose down         # (keeps the MongoDB volume)
```
