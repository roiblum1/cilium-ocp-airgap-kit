# AGENTS.md: run the Cilium E2E verification

You are an agent on the **bastion of a disconnected OpenShift 5.0 (or 4.22) cluster** that runs **open-source Cilium 1.20.6** as its CNI. It was installed with this kit; see `README.md`.

Your job is to **verify the cluster end to end with `e2e/run.sh` and give the humans an accurate report**. You run tests, collect evidence and explain the results. You do not redesign the cluster.

## Rules

1. **Only `e2e/run.sh` and `e2e/tools/collect-debug.sh` change the cluster.** What they create:
   - namespaces `cil-e2e-*` and `cilium-test-*`
   - cluster objects labelled `e2e.cilium.io/managed=true`: LB pools, the L2 policy, BGP configs, a CCNP
   - node labels `e2e.cilium.io/l2` and `e2e.cilium.io/bgp`

   `./e2e/run.sh teardown` removes all of it.
2. **Stop and ask a human before you:**
   - change Cilium's configuration (`cilium-config`, Helm values, `deploy/day2-apply-cilium.sh --apply`)
   - run `monitoring/install.sh` (ServiceMonitors, Grafana, a ClusterRoleBinding)
   - change CNO / `network.operator` / `network.config`
   - edit or delete anything you did not create
   - drain, reboot or cordon nodes
   - set `ALLOW_DISRUPTIVE=1`
   - touch switches, ACI or firewalls
3. **Never weaken a test to make it pass.** Don't change thresholds, expected values, timeouts or skip logic. If you think a check is wrong, report it as a *suspected test bug* with the evidence, and leave it as is.
4. **Don't guess network values.** Fields marked `ASK` in `e2e/config.env.example` (pools, ASNs, peer IPs, bare-metal node names, registry) come from a human. If one is missing, the suite that needs it reports SKIP, which is fine.
5. Run **one suite at a time** and read its results before starting the next. Use one `RUN_ID` for the whole session so everything lands in one report.

## 0. Prerequisites (check before anything else)

```bash
oc whoami && oc auth can-i '*' '*' -A          # must print "yes" (cluster-admin)
bash --version | head -1                         # >= 4.4 (RHEL 9: 5.1)
python3 --version; curl --version | head -1; openssl version
./packages/unpack.sh      # verifies sha256 and unpacks helm, cilium CLI, hubble (committed in the repo)
```
If they live elsewhere: `export PKG=/path/to/packages`, or point at the binary with `export CILIUM_CLI=/path/to/cilium`.

## 1. Configure

```bash
cp e2e/config.env.example e2e/config.env
```
Fill it in. Things you can discover yourself:

| Variable | How to find it |
|---|---|
| `REGISTRY` | `oc -n cilium get ds cilium -o jsonpath='{.spec.template.spec.containers[0].image}'`, then take everything before `/cilium/cilium`. **Confirm with a human.** |
| `L2_NODES` | The VM workers: `oc get nodes -l node-role.kubernetes.io/worker -o wide`. Leave it empty to use all workers. |
| `BGP_NODES` | Bare-metal node names. Usually they are the ones added later with `oc adm node-image`. Confirm with a human. |
| `EXT_SH` | Keep `bash -c` if the bastion can reach the VIPs (L2: same VM segment or routed; BGP: routed through the fabric). |
| `EXT_TARGET_FQDN`, `CT_EXTERNAL_*` | An internal DNS name/IP that pods may reach (e.g. the registry). This enables the FQDN and "world" tests. |

**Ask a human** for: `L2_POOL_START/STOP` (free IPs on the VM network, outside DHCP), and `BGP_PEERS`, `BGP_LOCAL_ASN`, `BGP_POOL_CIDR`, `BGP_PASSWORD` (from the network team).

## 2. Run, in this order

```bash
export RUN_ID=$(date +%Y%m%d)-e2e
./e2e/run.sh preflight        # must have 0 FAIL before you continue
./e2e/run.sh health           # 0 FAIL, otherwise stop: collect debug, report
./e2e/run.sh monitoring       # metrics → Prometheus → Grafana dashboards (M04+ need monitoring/install.sh, see monitoring/README.md)
./e2e/run.sh churn
./e2e/run.sh sts
./e2e/run.sh services
./e2e/run.sh netpol
./e2e/run.sh routes
./e2e/run.sh lb-l2            # needs L2_POOL_*
./e2e/run.sh lb-bgp           # only after the network team confirms docs/aci-bgp-and-l2.md is configured
./e2e/run.sh gateway          # Cilium Ingress + Gateway API
./e2e/run.sh perf             # optional, loads the nodes for a few minutes
./e2e/run.sh report           # rebuilds e2e/results/$RUN_ID/report.md
```
`./e2e/run.sh all` runs preflight → gateway in one go, but suite by suite is easier to reason about. Rough durations on a 9-node lab with the defaults: preflight 3 min, health 15–30 min (the connectivity test), churn 10 min, the other suites 2–6 min each.

Exit code: 0 = no FAIL, 1 = at least one FAIL, 2 = could not run (config/tooling).

## 3. Reading the results

`e2e/results/$RUN_ID/` contains:
- `report.md`: cluster facts, FAIL/WARN table, every check, every metric. **Hand this to the human.**
- `results.tsv` / `metrics.tsv`: the same data, machine-readable.
- `logs/<suite>.log`: full console output, including the YAML apply errors.
- `artifacts/`: raw request samples, pod JSON, agent metrics, connectivity-test log and JUnit, perf output.

| Status | Meaning |
|---|---|
| PASS | The behaviour was verified. |
| FAIL | The behaviour is wrong *or the test could not run its setup*. Read the detail; it says which. |
| WARN | It works but something is suspicious, or it matches a known limitation (section 5). |
| SKIP | Not applicable or not configured. The detail says what to set. |
| INFO | A measured fact, not a verdict. |

## 4. When something FAILs

1. Read the detail and `logs/<suite>.log` around that ID.
2. Re-run **only that suite once**, with `KEEP_NS=1 ./e2e/run.sh <suite>`, to rule out a flake. The namespaces stay so you can inspect them.
3. Collect evidence: `./e2e/tools/collect-debug.sh $RUN_ID` (adds a `cilium sysdump` when the CLI is present).
4. Look at it with the commands below and put your findings in the report. **Do not change cluster configuration to make it pass.**

| Suite | First things to look at |
|---|---|
| health | `oc -n cilium exec ds/cilium -c cilium-agent -- cilium-dbg status --verbose` (Cluster health → UDP 8472/TCP 4240 between segments), `oc get co network`, `artifacts/connectivity-test.log` |
| monitoring | Observe → Targets in the console (job cilium-agent / hubble-metrics …), `oc -n cilium get servicemonitors,svc,endpoints`, `artifacts/dash-*-results.tsv` (panel → series count), Grafana pod log |
| churn | `artifacts/churn-*-pods.json`, `cilium-dbg status -o jsonpath='{.ipam}'`, agent logs `grep level=error`, `cilium_api_limiter_*` in `artifacts/churn-metrics-*.txt` |
| sts / services | `oc -n cil-e2e-<x> get pods,svc,endpointslices -o wide`, `cilium-dbg service list` on the client's node |
| netpol | `oc -n cilium exec <agent on server node> -c cilium-agent -- hubble observe --namespace cil-e2e-np-server --last 100`, `cilium-dbg endpoint list`, `cilium-dbg policy get` |
| lb-l2 | `oc -n cilium get leases | grep l2announce`, `oc get ciliumloadbalancerippools -o yaml` (conflicts), ARP from the bastion (`arping -I <if> <vip>`), fabric settings in `docs/aci-bgp-and-l2.md` §4 |
| lb-bgp | `oc get ciliumbgpnodeconfigs -o yaml`, `cilium-dbg bgp peers`, `cilium-dbg bgp routes advertised ipv4 unicast`, `docs/aci-bgp-and-l2.md` §6 |
| gateway | `oc -n cilium logs deploy/cilium-operator | grep -i -E 'gateway|ingress'`, `oc -n cilium logs ds/cilium-envoy`, `oc get ingress,gateway,httproute -A -o yaml` (status conditions) |

## 5. Known limitations: expected results, don't "fix" them

1. **Cilium Gateway API does not run on OpenShift 4.22** (`G00` SKIP, preflight `P06` WARN). Cilium 1.20 requires Gateway API CRDs **≥ v1.6.1** (TLSRoute v1, ReferenceGrant v1). OpenShift 4.22 ships **v1.4.1 standard** and its admission policy `openshift-ingress-operator-gatewayapi-crd-admission` blocks anyone but the Ingress Operator from creating or changing *any* `gateway.networking.k8s.io` CRD. The operator logs `Required GatewayAPI resources are not found` and disables the feature. This was reproduced on minikube with the exact CRDs copied from an OpenShift 4.22.23 cluster.
   - Envoy-based ingress that **does** work: **Cilium Ingress** (suite 70, part A, `I01`–`I05`).
   - Gateway API on this cluster: OpenShift's own implementation (Ingress Operator + OpenShift Service Mesh 3, Istio/Envoy; it needs that operator mirrored). Create its GatewayClass (a human decision), then run `GATEWAY_CLASS=<name> ./e2e/run.sh gateway` to apply the same route tests (`G01`–`G07`) to it.
   - Do **not** disable the admission policy or install other Gateway API CRDs.
   - OpenShift 5.0.6 ships **v1.5.1**, which already serves TLSRoute `v1` and ReferenceGrant `v1`. Whether Cilium 1.20 accepts it hasn't been tested yet (`docs/validation/`). If the cluster has `gatewayAPI.enabled`, report what `G00` and the operator log say.
2. **`R04` WARN on Cilium.** The OpenShift-documented "allow from openshift-ingress" NetworkPolicy relies on OVN-Kubernetes treating host-network router traffic as that namespace. Cilium sees the router as `host`/`remote-node`, so the policy blocks the router whenever the router and the backend sit on different nodes. `R05` shows the Cilium policy that works (`fromEntities: [host, remote-node]`).
3. **`B08`: some resets during BGP failover are expected.** ACI has no resilient ECMP hashing. PASS means traffic recovered, not that zero requests failed.
4. **L2 announcements:** one node carries all of a VIP's traffic, and `externalTrafficPolicy: Local` is unsupported. Repeated failovers can trip ACI rogue-endpoint control (see `docs/aci-bgp-and-l2.md` §4); leave more than 60 s between `lb-l2` runs.
5. **CiliumIdentities** are garbage-collected about 15 min after their pods are gone, so the count reported after churn does not drop right away. That is INFO, not a leak. Leaks are checked through CiliumEndpoints and IPAM (`C03`, `C04`).
6. If **`N06` (L7 policy) and `I01` (Ingress) time out while L3/L4 tests pass**, the nodes probably lack the netfilter TPROXY modules Envoy needs (`bpf.tproxy=false` is the default). Report it. The fix (`bpf.tproxy=true`, beta) is a human decision.
7. `cilium connectivity test` skips its "world" tests unless `CT_EXTERNAL_*` point at internal targets.
8. **`H09` fails only on `check-log-errors`.** That test scans each Cilium pod's *whole* log and fails on errors logged before the run too: the `[=] ... check-log-errors` section of `artifacts/connectivity-test.log` lists them. Compare their timestamps with the run's start and with `oc get clusterversion version -o jsonpath='{.status.history[-1].completionTime}'`. If every flagged line, and the last restart of any pod it names, predates the run (typically the cluster installation, when the API was still coming up), report H09 as "connectivity tests all pass; check-log-errors flags install-time logs" with that evidence. Logs from during the run are a real finding. Either way, don't restart Cilium pods to clear the logs; that is a human decision. Seen on OpenShift 5.0.6 (`docs/validation/2026-12-26-openshift-5.0.6-cilium-1.20.6/`).

## 6. Report back to the human

Send `e2e/results/$RUN_ID/report.md`, the debug bundle(s), and a short summary in this shape:

```
Cilium <ver> / OpenShift <ver> — E2E run <RUN_ID>
Result: <n> PASS, <n> FAIL, <n> WARN, <n> SKIP
Blocking failures: <ID — one line each, with your diagnosis and the evidence file>
Known limitations hit: <G00 / R04 / ...>
Key numbers: burst create <s> (<pods/s>), p99 scheduled→network-ready <s>, policy propagation <s>,
             L2 failover window <s>, BGP failover window <s>, ClusterIP max deviation <%>
Not run / skipped and why: <...>
Needs a human: <ACI items, config values, approvals>
```

## Repo map

| Path | What |
|---|---|
| `e2e/run.sh` | runner (list, suites, all, report, teardown) |
| `e2e/config.env.example` | every setting, with defaults and ASK markers |
| `e2e/suites/NN-*.sh` | one file per suite; IDs (C01, N06, …) match the report |
| `e2e/lib/` | shared bash (`common.sh`, `lb.sh`) and the stats/report helper (`helpers.py`) |
| `e2e/tools/collect-debug.sh` | read-only debug bundle |
| `packages/` | Helm chart + helm / cilium / hubble CLIs; run `./packages/unpack.sh` once |
| `deploy/` | values, day-0 render, `day2-apply-cilium.sh` (**human approval required** for `--apply`) |
| `monitoring/` | official Cilium/Hubble Grafana dashboards, ServiceMonitors, Grafana installer (**human approval required**) |
| `examples/` | hand-run L2 / BGP LoadBalancer manifests (the suites create their own objects; don't apply these during a run) |
| `mirror/` | connected-side files (imageset, package fetcher); nothing to run on the bastion |
| `docs/test-coverage.md` | what is tested, pass criteria, where it was validated, what is not covered |
| `docs/e2e-checks.md` | catalog of every check ID (regenerate with `python3 e2e/tools/gen-catalog.py > docs/e2e-checks.md`) |
| `docs/aci-bgp-and-l2.md` | what the network team configures in ACI for BGP and L2 VIPs |
| `docs/upstream/cilium-1.20.5/` | offline Cilium documentation (source `.rst`) |
