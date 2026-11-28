#!/usr/bin/env python3
"""Small parsing/statistics helpers for the e2e suites (stdlib only, python >= 3.6).

  cilium-config          stdin: cilium-config ConfigMap JSON  -> CFG_<key>=<value> lines (shell)
  nodes                  stdin: `get nodes -o json`           -> SCHED_NODES, NODE_IPS, ... (shell)
  podlat                 stdin: `get pods -o json`            -> latency stats lines "name p50 p90 p99 max mean n"
  stats                  stdin: numbers                       -> "n=.. p50=.. p90=.. p99=.. max=.. mean=.."
  dist  --expect N --max-dev PCT   stdin: "Hostname=x"/"ERR" lines -> distribution summary; rc=1 if bad
  codes --max-failed N   stdin: "<epoch> <http_code>" lines   -> availability summary; rc=1 if too many failures
  in-range IP START STOP / in-cidr IP CIDR / overlap CIDR START STOP
  report RUN_DIR         -> writes RUN_DIR/report.md from results.tsv + metrics.tsv
  panel-queries          stdin: Grafana /api/dashboards/uid/<uid> JSON -> "<panel>\t<promql>" with variables widened to .*
"""
import collections
import datetime as dt
import ipaddress
import json
import math
import os
import sys


def pct(vals, p):
    if not vals:
        return float("nan")
    s = sorted(vals)
    k = (len(s) - 1) * p / 100.0
    f, c = math.floor(k), math.ceil(k)
    return s[int(k)] if f == c else s[f] + (s[c] - s[f]) * (k - f)


def summary(vals, unit=""):
    if not vals:
        return "n=0"
    return "n=%d p50=%.2f%s p90=%.2f%s p99=%.2f%s max=%.2f%s mean=%.2f%s" % (
        len(vals), pct(vals, 50), unit, pct(vals, 90), unit, pct(vals, 99), unit,
        max(vals), unit, sum(vals) / len(vals), unit)


def ts(s):
    return dt.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc).timestamp()


def cmd_cilium_config():
    data = json.load(sys.stdin).get("data", {})
    for k, v in sorted(data.items()):
        key = "CFG_" + "".join(ch if ch.isalnum() else "_" for ch in k)
        v = str(v).replace("'", "")
        if "\n" in v:
            continue
        print("%s='%s'" % (key, v))


def cmd_nodes():
    items = json.load(sys.stdin)["items"]
    sched, all_nodes, ips, workers, cps = [], [], [], [], []
    for n in items:
        name = n["metadata"]["name"]
        labels = n["metadata"].get("labels", {})
        all_nodes.append(name)
        ip = next((a["address"] for a in n["status"].get("addresses", []) if a["type"] == "InternalIP"), "")
        ips.append("%s=%s" % (name, ip))
        ready = any(c["type"] == "Ready" and c["status"] == "True" for c in n["status"].get("conditions", []))
        taints = [t for t in n["spec"].get("taints", []) or [] if t.get("effect") in ("NoSchedule", "NoExecute")]
        if ready and not n["spec"].get("unschedulable") and not taints:
            sched.append(name)
        if "node-role.kubernetes.io/control-plane" in labels or "node-role.kubernetes.io/master" in labels:
            cps.append(name)
        else:
            workers.append(name)
    print("ALL_NODES='%s'" % " ".join(all_nodes))
    print("SCHED_NODES='%s'" % " ".join(sched))
    print("SCHED_COUNT=%d" % len(sched))
    print("WORKER_NODES='%s'" % " ".join(workers))
    print("CP_NODES='%s'" % " ".join(cps))
    print("NODE_IPS='%s'" % " ".join(ips))
    pod_cidrs = sorted({c for n in items for c in (n["spec"].get("podCIDRs") or [])})
    print("NODE_PODCIDRS='%s'" % " ".join(pod_cidrs))


def cmd_podlat():
    """Per-pod latencies from pod conditions (1 s resolution, the API's granularity)."""
    items = json.load(sys.stdin)["items"]
    m = collections.defaultdict(list)
    for p in items:
        created = ts(p["metadata"]["creationTimestamp"])
        cond = {c["type"]: ts(c["lastTransitionTime"]) for c in p.get("status", {}).get("conditions", [])
                if c.get("status") == "True" and c.get("lastTransitionTime")}
        if "PodScheduled" in cond:
            m["create_to_scheduled_s"].append(cond["PodScheduled"] - created)
        if "PodReadyToStartContainers" in cond and "PodScheduled" in cond:
            # sandbox + CNI ADD done: the CNI's share of pod startup
            m["scheduled_to_network_ready_s"].append(cond["PodReadyToStartContainers"] - cond["PodScheduled"])
        if "Ready" in cond:
            m["create_to_ready_s"].append(cond["Ready"] - created)
        # container start time survives pod completion (Jobs), unlike the Ready condition
        for cs in p.get("status", {}).get("containerStatuses", []) or []:
            st = cs.get("state", {})
            started = (st.get("running") or st.get("terminated") or {}).get("startedAt")
            if started and "PodScheduled" in cond:
                m["scheduled_to_container_start_s"].append(ts(started) - cond["PodScheduled"])
                break
    for name in ("create_to_scheduled_s", "scheduled_to_network_ready_s", "scheduled_to_container_start_s", "create_to_ready_s"):
        print("%s %s" % (name, summary(m[name], "s")))


def cmd_stats():
    vals = [float(x) for x in sys.stdin.read().split() if x.strip()]
    print(summary(vals))


def cmd_dist(argv):
    expect = int(argv[argv.index("--expect") + 1]) if "--expect" in argv else 0
    max_dev = float(argv[argv.index("--max-dev") + 1]) if "--max-dev" in argv else 50.0
    counts, errors = collections.Counter(), 0
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        if line.startswith("Hostname="):
            counts[line.split("=", 1)[1]] += 1
        else:
            errors += 1
    total = sum(counts.values())
    if not counts:
        print("no successful responses, errors=%d" % errors)
        sys.exit(1)
    mean = total / len(counts)
    worst = max(abs(c - mean) / mean * 100 for c in counts.values())
    per = " ".join("%s:%d" % (k, v) for k, v in sorted(counts.items()))
    ok = errors == 0 and (expect == 0 or len(counts) == expect) and worst <= max_dev
    print("backends=%d/%s requests=%d errors=%d max_dev=%.0f%% [%s]" % (
        len(counts), expect or "?", total + errors, errors, worst, per))
    sys.exit(0 if ok else 1)


def cmd_codes(argv):
    max_failed = int(argv[argv.index("--max-failed") + 1]) if "--max-failed" in argv else 0
    rows = []
    for line in sys.stdin:
        parts = line.split()
        if len(parts) == 2 and parts[0].isdigit():
            rows.append((int(parts[0]), parts[1]))
    if not rows:
        print("no samples")
        sys.exit(1)
    bad = [t for t, c in rows if not c.startswith(("2", "3"))]
    window = (max(bad) - min(bad) + 1) if bad else 0
    print("samples=%d ok=%d failed=%d failure_window=%ds codes=%s" % (
        len(rows), len(rows) - len(bad), len(bad), window,
        dict(collections.Counter(c for _, c in rows))))
    sys.exit(0 if len(bad) <= max_failed else 1)


def cmd_ip(argv):
    op = argv[0]
    if op == "in-range":
        ip, a, b = (ipaddress.ip_address(x) for x in argv[1:4])
        sys.exit(0 if a <= ip <= b else 1)
    if op == "in-cidr":
        sys.exit(0 if ipaddress.ip_address(argv[1]) in ipaddress.ip_network(argv[2], strict=False) else 1)
    if op == "overlap":  # overlap CIDR START STOP -> rc 0 if the range touches the CIDR
        net = ipaddress.ip_network(argv[1], strict=False)
        a, b = ipaddress.ip_address(argv[2]), ipaddress.ip_address(argv[3])
        sys.exit(0 if not (b < net.network_address or a > net.broadcast_address) else 1)


def cmd_panel_queries():
    """Every panel target expression, with Grafana variables replaced so it can run as a plain instant query."""
    import re
    dash = json.load(sys.stdin).get("dashboard", {})

    def widen(expr):
        expr = re.sub(r'\$\{__(rate_interval|interval|range)(_ms|_s)?\}|\$__(rate_interval|interval|range)(_ms|_s)?\b', '5m', expr)
        # exact matchers on a variable become regex matchers on anything
        expr = re.sub(r'(\w+)\s*=\s*"(\$\{?\w+(:\w+)?\}?|\[\[\w+\]\])"', r'\1=~".*"', expr)
        expr = re.sub(r'\$\{\w+(:\w+)?\}|\[\[\w+\]\]|\$\w+', '.*', expr)
        return " ".join(expr.split())

    def walk(panels):
        for p in panels or []:
            pid = "%s:%s" % (p.get("id"), (p.get("title") or "").replace("\t", " "))
            for t in p.get("targets", []) or []:
                e = t.get("expr")
                if e and not t.get("hide"):
                    print("%s\t%s" % (pid, widen(e)))
            walk(p.get("panels"))
    walk(dash.get("panels"))


def cmd_report(run_dir):
    def read(name):
        path = os.path.join(run_dir, name)
        if not os.path.exists(path):
            return []
        with open(path) as fh:
            rows = [l.rstrip("\n").split("\t") for l in fh if l.strip()]
        return rows[1:]

    results, metrics = read("results.tsv"), read("metrics.tsv")
    counts = collections.Counter(r[2] for r in results if len(r) > 2)
    out = ["# Cilium E2E report — run %s" % os.path.basename(run_dir.rstrip("/")), ""]
    disc = os.path.join(run_dir, "discovered.env")
    if os.path.exists(disc):
        keep = ("IS_OCP", "HAS_CILIUM", "CILIUM_VERSION", "K8S_SERVER", "SCHED_NODES", "CFG_kube_proxy_replacement",
                "CFG_routing_mode", "CFG_tunnel_protocol", "CFG_enable_l2_announcements", "CFG_enable_bgp_control_plane",
                "CFG_enable_gateway_api", "CFG_enable_ingress_controller")
        with open(disc) as fh:
            env = dict(l.strip().split("=", 1) for l in fh if "=" in l)
        out += ["| Cluster | |", "|---|---|"] + ["| %s | %s |" % (k, env[k].strip("'")) for k in keep if k in env] + [""]
    out += ["**%d PASS · %d FAIL · %d WARN · %d SKIP · %d INFO**" % tuple(
        counts.get(s, 0) for s in ("PASS", "FAIL", "WARN", "SKIP", "INFO")), ""]
    fails = [r for r in results if len(r) > 2 and r[2] in ("FAIL", "WARN")]
    if fails:
        out += ["## Failures and warnings", "", "| Suite | ID | Status | Check | Detail |", "|---|---|---|---|---|"]
        out += ["| %s | %s | %s | %s | %s |" % (r[0], r[1], r[2], r[3], (r[4] if len(r) > 4 else "").replace("|", "/"))
                for r in fails] + [""]
    out += ["## All checks", ""]
    for suite in dict.fromkeys(r[0] for r in results):
        out += ["### %s" % suite, "", "| ID | Status | Check | Detail |", "|---|---|---|---|"]
        out += ["| %s | %s | %s | %s |" % (r[1], r[2], r[3], (r[4] if len(r) > 4 else "").replace("|", "/"))
                for r in results if r[0] == suite] + [""]
    if metrics:
        out += ["## Metrics", "", "| Suite | ID | Metric | Value | Unit |", "|---|---|---|---|---|"]
        out += ["| %s |" % " | ".join(x.replace("|", "/") for x in (r + [""] * 5)[:5]) for r in metrics] + [""]
    with open(os.path.join(run_dir, "report.md"), "w") as fh:
        fh.write("\n".join(out))
    print(os.path.join(run_dir, "report.md"))


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    cmd, argv = sys.argv[1], sys.argv[2:]
    if cmd == "cilium-config":
        cmd_cilium_config()
    elif cmd == "nodes":
        cmd_nodes()
    elif cmd == "podlat":
        cmd_podlat()
    elif cmd == "stats":
        cmd_stats()
    elif cmd == "dist":
        cmd_dist(argv)
    elif cmd == "codes":
        cmd_codes(argv)
    elif cmd in ("in-range", "in-cidr", "overlap"):
        cmd_ip([cmd] + argv)
    elif cmd == "report":
        cmd_report(argv[0])
    elif cmd == "panel-queries":
        cmd_panel_queries()
    else:
        print(__doc__)
        sys.exit(2)


if __name__ == "__main__":
    main()
