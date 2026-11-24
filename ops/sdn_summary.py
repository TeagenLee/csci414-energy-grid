#!/usr/bin/env python3
"""Averages the LAST TASK experiment runs (ops/results/summary.csv + net_*.txt)."""
import csv, glob, os, re, statistics as st
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))

labels = ["sdn_exp1_baseline", "sdn_exp2_direct", "sdn_exp2_chain"]
rows = list(csv.DictReader(open("ops/results/summary.csv"))) if os.path.exists("ops/results/summary.csv") else []

def net(label):
    rtt, loss, bw = [], [], []
    path = f"ops/results/sdn/net_{label}.txt"
    if not os.path.exists(path):
        return None
    t = open(path).read()
    rtt += [float(x) for x in re.findall(r"= [\d.]+/([\d.]+)/", t)]
    loss += [float(x) for x in re.findall(r"([\d.]+)% packet loss", t)]
    bw += [float(v) * (1000 if u == "G" else 1) for v, u in
           re.findall(r"([\d.]+) ([GM])bits/sec.*receiver", t)]
    return rtt, loss, bw

def m(v):
    return f"{st.mean(v):.2f}" + (f" ±{st.stdev(v):.2f}" if len(v) > 1 else "") if v else "-"

print(f"{'condition':22s} {'runs':>4s} {'RTT avg ms':>14s} {'loss %':>8s} {'iperf3 Mbit/s':>16s} "
      f"{'readings/s':>16s} {'POST p50 ms':>14s} {'GET p50 ms':>13s} {'errors':>6s}")
for lb in labels:
    b = [r for r in rows if r["label"] == lb]
    n = net(lb) or ([], [], [])
    print(f"{lb:22s} {len(b):4d} {m(n[0]):>14s} {m(n[1]):>8s} {m(n[2]):>16s} "
          f"{m([float(r['throughput_readings_per_s']) for r in b]):>16s} "
          f"{m([float(r['post_p50_ms']) for r in b]):>14s} {m([float(r['get_p50_ms']) for r in b]):>13s} "
          f"{sum(int(r['errors']) for r in b):6d}")

watches = sorted(glob.glob("ops/results/watch_sdn_*.csv"))
if watches:
    print("\nfailure / recovery runs (client watch, 1 request every 0.5 s):")
    for w in watches:
        data = list(csv.DictReader(open(w)))
        fails = sum(1 for d in data if d["result"] == "FAIL")
        # outage = first failed request -> next successful request (wallclock)
        sec = lambda t: int(t[:2]) * 3600 + int(t[3:5]) * 60 + float(t[6:])
        outages, start = [], None
        for d in data:
            if d["result"] == "FAIL" and start is None:
                start = sec(d["wallclock"])
            elif d["result"] == "OK" and start is not None:
                outages.append(sec(d["wallclock"]) - start); start = None
        print(f"  {os.path.basename(w):34s} requests={len(data):4d} failed={fails:3d} "
              f"outages={['%.1fs' % o for o in outages] or 'none'}")
