"""Energy Grid SDN controller (os-ken / Ryu style app, OpenFlow 1.3).

Controls the OVS switch br-sdn that connects the meter segment (10.10.4.0/24)
to the router. All forwarding is programmed by this app; the switch runs in
fail_mode=secure so it does nothing on its own.

Switch ports (fixed with ofport_request in ops/sdn_up.sh):
  1 = meter   (10.10.4.10, registered smart meter)
  2 = meter2  (10.10.4.20, unregistered device)
  3 = vfw-in  (virtual firewall, meter side)
  4 = vfw-out (virtual firewall, router side)
  5 = router  (10.10.4.254, gateway to API/DB segments)

Paths:
  chain  : meter -> vFW -> router   (service function chaining through the NFV)
  direct : meter -> router          (SDN only, vFW bypassed)

Northbound REST API (port 8080, override with SDN_REST_PORT):
  GET    /sdn/status
  POST   /sdn/mode/<chain|direct>
  POST   /sdn/failmode/<open|secure>      what to do if the vFW dies
  POST   /sdn/quarantine/<meter|meter2>   drop all traffic from a host
  DELETE /sdn/quarantine/<meter|meter2>
"""
import json
import os
import re
import time
from datetime import datetime

from os_ken.base import app_manager
from os_ken.controller import ofp_event
from os_ken.controller.handler import CONFIG_DISPATCHER, MAIN_DISPATCHER, set_ev_cls
from os_ken.lib import hub
from os_ken.lib.packet import ethernet, packet
from os_ken.ofproto import ofproto_v1_3

REST_PORT = int(os.getenv("SDN_REST_PORT", "8080"))

P_METER, P_METER2, P_VFW_IN, P_VFW_OUT, P_ROUTER = 1, 2, 3, 4, 5
HOSTS = {
    "meter":  {"port": P_METER,  "mac": "02:00:0a:0a:04:0a", "ip": "10.10.4.10"},
    "meter2": {"port": P_METER2, "mac": "02:00:0a:0a:04:14", "ip": "10.10.4.20"},
}
BCAST = "ff:ff:ff:ff:ff:ff"
COOKIE = 0x6D1D   # marks flows owned by this app


def now():
    return datetime.now().strftime("%H:%M:%S.%f")[:-3]


class GridSDN(app_manager.OSKenApp):
    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.dp = None
        self.mode = "chain"
        self.failmode = "open"
        self.quarantined = set()
        self.live_ports = set()
        self.event_log = []
        self.seen_unknown = set()
        rest = GridRest(self)
        self.wsgi = hub.WSGIServer(("0.0.0.0", REST_PORT), rest)
        hub.spawn(self.wsgi.serve_forever)
        self.logger.info(f"northbound REST API listening on :{REST_PORT}")

    # ------------------------------------------------------------ helpers
    def log_event(self, msg):
        line = f"{now()} {msg}"
        self.event_log.append(line)
        self.event_log = self.event_log[-50:]
        self.logger.info(line)

    @property
    def vfw_up(self):
        return P_VFW_IN in self.live_ports and P_VFW_OUT in self.live_ports

    def effective_path(self):
        if self.mode == "direct":
            return "direct"
        if self.vfw_up:
            return "chain"
        return "bypass (vFW down, fail-open)" if self.failmode == "open" else "blocked (vFW down, fail-secure)"

    def add_flow(self, prio, match, actions):
        p, ofp = self.dp.ofproto_parser, self.dp.ofproto
        inst = [p.OFPInstructionActions(ofp.OFPIT_APPLY_ACTIONS, actions)] if actions else []
        self.dp.send_msg(p.OFPFlowMod(datapath=self.dp, cookie=COOKIE, priority=prio,
                                      match=match, instructions=inst))

    def out(self, *ports):
        p = self.dp.ofproto_parser
        return [p.OFPActionOutput(x) for x in ports]

    # ------------------------------------------------------------ policy
    def install_policy(self, reason):
        if self.dp is None:
            return
        p, ofp = self.dp.ofproto_parser, self.dp.ofproto
        # wipe every flow, then rebuild from the current intent
        self.dp.send_msg(p.OFPFlowMod(datapath=self.dp, command=ofp.OFPFC_DELETE,
                                      table_id=ofp.OFPTT_ALL, out_port=ofp.OFPP_ANY,
                                      out_group=ofp.OFPG_ANY, match=p.OFPMatch()))

        # table-miss -> controller (reactive: we log unknown traffic, never forward it)
        self.add_flow(0, p.OFPMatch(), [p.OFPActionOutput(ofp.OFPP_CONTROLLER, 128)])

        # quarantine beats everything (priority 300, no actions = drop)
        for h in self.quarantined:
            self.add_flow(300, p.OFPMatch(in_port=HOSTS[h]["port"]), [])

        path = self.effective_path()
        meter_ports = [HOSTS[h]["port"] for h in HOSTS]

        if path == "chain":
            # meters -> vFW in ; vFW out -> router ; router -> vFW out ; vFW in -> meters
            for mp in meter_ports:
                self.add_flow(100, p.OFPMatch(in_port=mp), self.out(P_VFW_IN))
            self.add_flow(100, p.OFPMatch(in_port=P_VFW_OUT), self.out(P_ROUTER))
            self.add_flow(100, p.OFPMatch(in_port=P_ROUTER), self.out(P_VFW_OUT))
            back = P_VFW_IN
        elif path.startswith("blocked"):
            for mp in meter_ports:
                self.add_flow(200, p.OFPMatch(in_port=mp), [])
            back = None
        else:  # direct or bypass
            for mp in meter_ports:
                self.add_flow(100, p.OFPMatch(in_port=mp), self.out(P_ROUTER))
            back = P_ROUTER

        if back is not None:
            for h in HOSTS.values():
                self.add_flow(110, p.OFPMatch(in_port=back, eth_dst=h["mac"]), self.out(h["port"]))
            self.add_flow(110, p.OFPMatch(in_port=back, eth_dst=BCAST), self.out(*meter_ports))

        self.log_event(f"POLICY INSTALLED path={path} quarantined={sorted(self.quarantined) or 'none'} ({reason})")

    # ------------------------------------------------------------ OpenFlow events
    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def on_features(self, ev):
        self.dp = ev.msg.datapath
        self.log_event(f"switch connected dpid={self.dp.id:016x}")
        p = self.dp.ofproto_parser
        self.dp.send_msg(p.OFPPortDescStatsRequest(self.dp, 0))

    @set_ev_cls(ofp_event.EventOFPPortDescStatsReply, MAIN_DISPATCHER)
    def on_port_desc(self, ev):
        ofp = self.dp.ofproto
        self.live_ports = {pt.port_no for pt in ev.msg.body
                           if pt.port_no < ofp.OFPP_MAX and not (pt.state & ofp.OFPPS_LINK_DOWN)}
        self.log_event(f"ports up: {sorted(self.live_ports)}  vFW {'UP' if self.vfw_up else 'DOWN'}")
        self.install_policy("switch connect")

    @set_ev_cls(ofp_event.EventOFPPortStatus, MAIN_DISPATCHER)
    def on_port_status(self, ev):
        msg, ofp = ev.msg, ev.msg.datapath.ofproto
        pno, was_up = msg.desc.port_no, self.vfw_up
        gone = msg.reason == ofp.OFPPR_DELETE or (msg.desc.state & ofp.OFPPS_LINK_DOWN)
        if gone:
            self.live_ports.discard(pno)
        else:
            self.live_ports.add(pno)
        self.log_event(f"port {pno} {'DOWN' if gone else 'UP'}")
        if was_up != self.vfw_up:
            self.log_event(f"vFW {'RECOVERED' if self.vfw_up else 'FAILURE DETECTED'} -> recomputing path")
            self.install_policy("vFW state change")

    @set_ev_cls(ofp_event.EventOFPPacketIn, MAIN_DISPATCHER)
    def on_packet_in(self, ev):
        msg = ev.msg
        eth = packet.Packet(msg.data).get_protocol(ethernet.ethernet)
        key = (msg.match["in_port"], eth.src if eth else "?")
        if key not in self.seen_unknown:            # log each unknown sender once
            self.seen_unknown.add(key)
            self.log_event(f"PACKET-IN (no rule) in_port={key[0]} src={key[1]} "
                           f"dst={eth.dst if eth else '?'} type=0x{eth.ethertype:04x} -> dropped")


class GridRest:
    """Tiny northbound REST API (plain WSGI, served by the os-ken eventlet hub)."""

    def __init__(self, app):
        self.app = app

    def body(self, **extra):
        a = self.app
        return {"mode": a.mode, "failmode": a.failmode, "vfw_up": a.vfw_up,
                "effective_path": a.effective_path(), "quarantined": sorted(a.quarantined),
                "switch_connected": a.dp is not None, "live_ports": sorted(a.live_ports),
                "recent_events": a.event_log[-12:], **extra}

    def handle(self, method, path):
        a = self.app
        if method == "GET" and path == "/sdn/status":
            return 200, self.body()
        m = re.fullmatch(r"/sdn/mode/(\w+)", path)
        if m and method == "POST":
            if m[1] not in ("chain", "direct"):
                return 400, self.body(error="mode must be chain or direct")
            t0 = time.perf_counter()
            a.mode = m[1]
            a.install_policy(f"REST mode={m[1]}")
            return 200, self.body(api_ms=round((time.perf_counter() - t0) * 1000, 2))
        m = re.fullmatch(r"/sdn/failmode/(\w+)", path)
        if m and method == "POST":
            if m[1] not in ("open", "secure"):
                return 400, self.body(error="failmode must be open or secure")
            a.failmode = m[1]
            a.install_policy(f"REST failmode={m[1]}")
            return 200, self.body()
        m = re.fullmatch(r"/sdn/quarantine/(\w+)", path)
        if m and method in ("POST", "DELETE"):
            if m[1] not in HOSTS:
                return 404, self.body(error=f"unknown host {m[1]}")
            (a.quarantined.add if method == "POST" else a.quarantined.discard)(m[1])
            a.install_policy(f"REST quarantine {method} {m[1]}")
            return 200, self.body()
        return 404, {"error": f"no route for {method} {path}",
                     "routes": ["GET /sdn/status", "POST /sdn/mode/<chain|direct>",
                                "POST /sdn/failmode/<open|secure>",
                                "POST|DELETE /sdn/quarantine/<meter|meter2>"]}

    def __call__(self, environ, start_response):
        code, data = self.handle(environ["REQUEST_METHOD"], environ["PATH_INFO"].rstrip("/"))
        text = {200: "200 OK", 400: "400 Bad Request", 404: "404 Not Found"}[code]
        start_response(text, [("Content-Type", "application/json")])
        return [(json.dumps(data, indent=2) + "\n").encode()]
