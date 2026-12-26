#!/usr/bin/env python3
"""Read isovalent/deploy/ciliumconfig-ocp422.yaml with the standard library only (RHEL bastions may lack PyYAML).

Understands what that file uses: nested mappings, scalars, inline lists [a, b], block lists of scalars, comments.

  ciliumconfig.py get   <file> <dotted.path>    print a value ('' when absent; lists comma-separated)
  ciliumconfig.py keys  <file> <dotted.path>    print the keys of a mapping, one per line
  ciliumconfig.py gates <file> [maturity.tsv]   check enterprise feature gates; exit 1 if the config cannot boot

maturity.tsv (optional, written by isovalent/deploy/inspect-clife-image.sh from YOUR operator image): "<Feature>\t<Level>".
Without it the levels below are used (taken from the Isovalent 1.19 enterprise chart, enterprise_features_validate.yaml).
"""
import re
import sys

# feature, dotted path in spec, value that enables it, default level (1.19 chart)
GATES = [
    ("L2Announcement", "l2announcements.enabled", "true", "Beta"),
    ("IngressController", "ingressController.enabled", "true", "Limited"),
    ("GatewayAPI", "gatewayAPI.enabled", "true", "Limited"),
    ("EnvoyHA", "envoy.gracefulRestart.enabled", "true", "Limited"),
    ("BFD", "enterprise.bfd.enabled", "true", "Limited"),
    ("BGPRouteImport", "enterprise.bgpControlPlane.routeImport.enabled", "true", "Beta"),
    ("EgressGatewayIPv4", "egressGateway.enabled", "true", "Limited"),
    ("EgressGatewayHA", "enterprise.egressGatewayHA.enabled", "true", "Limited"),
    ("DatapathHostFirewall", "hostFirewall.enabled", "true", "Limited"),
    ("DatapathBandwidthManager", "bandwidthManager.enabled", "true", "Beta"),
    ("LocalRedirectPolicy", "localRedirectPolicy", "true", "Limited"),
    ("HubbleTimescape", "hubble.timescape.enabled", "true", "Limited"),
    ("MutualAuthSpire", "authentication.mutual.spire.enabled", "true", "Beta"),
    ("NodeIPAMLoadBalancer", "nodeIPAM.enabled", "true", "Beta"),
    ("Multicast", "enterprise.multicast.enabled", "true", "Limited"),
    ("NonDefaultDenyPolicies", "enableNonDefaultDenyPolicies", "true", "Limited"),
    ("IPAMMultiPool", "ipam.mode", "multi-pool", "Limited"),
    ("EVPN", "enterprise.evpn.enabled", "true", "Beta"),
    ("SRv6", "enterprise.srv6.enabled", "true", "Beta"),
]
ORDER = {"Stable": 0, "Limited": 1, "Beta": 2, "Alpha": 3}


def scalar(v):
    v = v.strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        return v[1:-1]
    if v.startswith("[") and v.endswith("]"):
        return [scalar(x) for x in v[1:-1].split(",") if x.strip()]
    return v


def strip_comment(line):
    out, q = [], None
    for i, c in enumerate(line):
        if q:
            if c == q:
                q = None
        elif c in "\"'":
            q = c
        elif c == "#" and (i == 0 or line[i - 1] in " \t"):
            break
        out.append(c)
    return "".join(out).rstrip()


def parse(path):
    """Return a nested dict of the YAML document (first document if several)."""
    root = {}
    stack = [(-1, root)]          # (indent of the owning key, container)
    owner = {}                    # id(container) -> (parent mapping, key)
    last_key = {}                 # id(mapping) -> last key written
    for raw in open(path, encoding="utf-8"):
        if raw.strip() == "---":
            if root:
                break
            continue
        line = strip_comment(raw.rstrip("\n"))
        if not line.strip():
            continue
        ind = len(line) - len(line.lstrip(" "))
        body = line.strip()
        is_item = body == "-" or body.startswith("- ")
        # a list item at the same indent as its key belongs to that key: don't pop the key's container
        while len(stack) > 1 and (ind < stack[-1][0] or (ind == stack[-1][0] and not is_item)):
            stack.pop()
        top = stack[-1][1]
        if is_item:
            item = scalar(body[1:])
            if isinstance(top, list):
                top.append(item)
            elif isinstance(top, dict) and not top and id(top) in owner:
                par, key = owner.pop(id(top))      # empty block created by "key:" -> becomes a list
                lst = [item]
                par[key] = lst
                stack[-1] = (stack[-1][0], lst)
            elif isinstance(top, dict) and last_key.get(id(top)) is not None:
                key = last_key[id(top)]
                if not isinstance(top.get(key), list):
                    top[key] = []
                top[key].append(item)
            continue
        if ":" not in body or isinstance(top, list):
            continue
        k, _, v = body.partition(":")
        k = scalar(k)
        last_key[id(top)] = k
        if v.strip() == "":
            child = {}
            top[k] = child
            owner[id(child)] = (top, k)
            stack.append((ind, child))
        else:
            top[k] = scalar(v)
    return root


def lookup(doc, path):
    cur = doc
    for p in path.split("."):
        if isinstance(cur, dict) and p in cur:
            cur = cur[p]
        else:
            return None
    return cur


def fmt(v):
    if v is None:
        return ""
    if isinstance(v, list):
        return ",".join(str(x) for x in v)
    if isinstance(v, dict):
        return "<map>"
    return str(v)


def gates(path, maturity_file=None):
    doc = parse(path)
    spec = doc.get("spec", doc) if isinstance(doc, dict) else {}
    levels = {f: lvl for f, _, _, lvl in GATES}
    if maturity_file:
        for line in open(maturity_file, encoding="utf-8"):
            parts = line.strip().split("\t")
            if len(parts) >= 2:
                levels[parts[0]] = parts[1]
    fg = lookup(spec, "enterprise.featureGate") or {}
    approved = fg.get("approved") if isinstance(fg, dict) else []
    approved = approved if isinstance(approved, list) else ([approved] if approved else [])
    approved = [a for a in approved if a not in ("", "[]")]
    strict = fmt(fg.get("strict") if isinstance(fg, dict) else None) != "false"
    minimum = fmt(fg.get("minimumMaturity") if isinstance(fg, dict) else None) or "Stable"
    min_order = ORDER.get(minimum, 0)
    blocked = []
    for feat, key, on, _ in GATES:
        if fmt(lookup(spec, key)) == on:
            lvl = levels.get(feat, "Stable")
            state = "ok"
            if ORDER.get(lvl, 0) > min_order:
                state = "approved" if feat in approved else "NOT APPROVED"
                if feat not in approved:
                    blocked.append(feat)
            print(f"  {feat:26s} {lvl:8s} {key}={on:6s} {state}")
    if not blocked:
        print("feature gates: ok" + (f" (approved: {', '.join(approved)})" if approved else ""))
        return 0
    msg = (f"feature gates: {', '.join(blocked)} enabled but not in spec.enterprise.featureGate.approved "
           f"(minimum maturity {minimum}).")
    if strict:
        print(msg + "\n  With strict: true the agent/operator would not start. Get Isovalent support to approve them and"
              "\n  list them under approved, or disable those features (see the comments in the CiliumConfig).")
        return 1
    print(msg + "\n  strict: false -> the chart only warns. This configuration is unsupported until Isovalent approves it.")
    return 0


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 2
    cmd, path = argv[1], argv[2]
    if cmd == "get" and len(argv) == 4:
        print(fmt(lookup(parse(path), argv[3])))
        return 0
    if cmd == "keys" and len(argv) == 4:
        v = lookup(parse(path), argv[3])
        for k in (v.keys() if isinstance(v, dict) else []):
            print(k)
        return 0
    if cmd == "gates":
        return gates(path, argv[3] if len(argv) > 3 else None)
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
