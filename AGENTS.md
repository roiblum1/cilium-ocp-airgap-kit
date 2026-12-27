# AGENTS.md: run the Cilium E2E verification

You are an agent on the **bastion of a disconnected OpenShift 5.0 (or 4.22) cluster** that runs Cilium as its CNI, installed with this kit. It is one of two products:
- **open-source Cilium 1.20.6**, from the kit at the top of the repository (`README.md`);
- **Isovalent Networking for Kubernetes 1.19.11-cee.1** (Isovalent's enterprise Cilium, managed by the `clife` operator through a `CiliumConfig`), from `isovalent/` (`isovalent/README.md`).

Preflight `P10` tells you which one you are on. The suites are the same for both; where they differ, this file says so.

Your job is to **verify the cluster end to end with `e2e/run.sh` and give the humans an accurate report**. You run tests, collect evidence and explain the results. You do not redesign the cluster.

## Rules

1. **Only `e2e/run.sh` and `e2e/tools/collect-debug.sh` change the cluster.** What they create:
   - namespaces `cil-e2e-*` and `cilium-test-*`
   - cluster objects labelled `e2e.cilium.io/managed=true`: LB pools, the L2 policy, BGP configs, a CCNP, and on OpenShift the `perf` suite's ClusterRoleBinding to the privileged SCC and the `conformance` suite's ClusterRoleBinding to cluster-admin (for its runner pod)
   - node labels `e2e.cilium.io/l2` and `e2e.cilium.io/bgp`

   `./e2e/run.sh teardown` removes all of it.
2. **Stop and ask a human before you:**
   - change Cilium's configuration (`cilium-config`, Helm values, `deploy/day2-apply-cilium.sh --apply`; on Isovalent the `CiliumConfig` and `isovalent/deploy/day2-apply-ciliumconfig.sh --apply`), including adding anything to `enterprise.featureGate.approved` or setting `strict: false` (approvals come from Isovalent, through a human)
   - run `monitoring/install.sh` (ServiceMonitors, Grafana, a ClusterRoleBinding)
   - change CNO / `network.operator` / `network.config`
   - edit or delete anything you did not create
   - drain, reboot or cordon nodes
   - set `ALLOW_DISRUPTIVE=1`, which the `disruption` suite requires: it deletes Cilium agent and operator pods under load, drains a node, and with `DISRUPT_REBOOT=1` reboots it. The `refill` suite requires it too: it fills a node with pods up to its limit and drains it. In `conntrack` it adds a Cilium agent restart (`T04`)
   - run the `conformance` suite: it runs OpenShift's own tests for up to hours, they create many short-lived `e2e-*` namespaces, and the test images must be mirrored first (`docs/test-coverage.md`, "Conformance")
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
# Isovalent instead: Isovalent's cilium CLI and hubble, then point the suites at them
./isovalent/packages/unpack.sh && export PKG=$PWD/isovalent/packages
```
If they live elsewhere: `export PKG=/path/to/packages`, or point at the binary with `export CILIUM_CLI=/path/to/cilium`.

## 1. Configure

```bash
cp e2e/config.env.example e2e/config.env
```
Fill it in. Things you can discover yourself:

| Variable | How to find it |
|---|---|
| `REGISTRY` | Open-source: `oc -n cilium get ds cilium -o jsonpath='{.spec.template.spec.containers[0].image}'`, then take everything before `/cilium/cilium`. Isovalent: the Cilium pods won't tell you (they pull `containers.isovalent.com/...@sha256` through digest mirrors); the test images sit under the mirror of `containers.isovalent.com/cilium-ubi` minus `/cilium-ubi` in `oc get imagedigestmirrorset -o yaml`. **Confirm with a human.** |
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
./e2e/run.sh conntrack        # 20 open TCP connections per pod
./e2e/run.sh netpol
./e2e/run.sh routes
./e2e/run.sh capture          # tcpdump through oc debug node
./e2e/run.sh lb-l2            # needs L2_POOL_*
./e2e/run.sh lb-bgp           # only after the network team confirms docs/aci-bgp-and-l2.md is configured
./e2e/run.sh gateway          # Cilium Ingress + Gateway API
./e2e/run.sh perf             # optional, loads the nodes for a few minutes
./e2e/run.sh conformance      # optional, ask first: openshift-tests network suite (CONFORMANCE_IMAGE_REPO = mirrored test images)
ALLOW_DISRUPTIVE=1 ./e2e/run.sh disruption   # optional, ask first: agent/operator restarts, drain (+ reboot with DISRUPT_REBOOT=1)
ALLOW_DISRUPTIVE=1 ./e2e/run.sh refill       # optional, ask first: fills a node (500 pods), drains and uncordons it
./e2e/run.sh report           # rebuilds e2e/results/$RUN_ID/report.md
```
`./e2e/run.sh all` runs preflight → gateway in one go (not perf, conformance, disruption or refill), but suite by suite is easier to reason about. Rough durations on a 9-node lab with the defaults: preflight 3 min, health 15–30 min (the connectivity test), churn 10 min, the other suites 2–6 min each; conformance about 30–60 min for the network suite; disruption 15–20 min, plus the reboot; refill about 10 min per node.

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
| conntrack | `artifacts/conntrack-pods-*.txt` (each pod's own list of connections), `conntrack-table-*.txt` (the same connections in Cilium's tables), `cilium-dbg bpf ct list global` on the node, agent logs `grep -i "map.*full"` |
| routes | `oc -n cil-e2e-routes describe route <name>` (admitted?), `oc -n openshift-ingress logs deploy/router-default`; a late answer counts as an error: if the client is behind a VPN, compare with the same request from a pod before you blame the router (`EXT_MAX_TIME`) |
| capture | `artifacts/capture-*.out` (what tcpdump printed); K01 fails when the debug image can't be pulled: `oc -n openshift get is tools`, or set `CAPTURE_IMAGE` |
| netpol | `oc -n cilium exec <agent on server node> -c cilium-agent -- hubble observe --namespace cil-e2e-np-server --last 100`, `cilium-dbg endpoint list`, `cilium-dbg policy get` |
| lb-l2 | `oc -n cilium get leases | grep l2announce`, `oc get ciliumloadbalancerippools -o yaml` (conflicts), ARP from the bastion (`arping -I <if> <vip>`), fabric settings in `docs/aci-bgp-and-l2.md` §4 |
| lb-bgp | `oc get ciliumbgpnodeconfigs -o yaml`, `cilium-dbg bgp peers`, `cilium-dbg bgp routes advertised ipv4 unicast`, `docs/aci-bgp-and-l2.md` §6 |
| gateway | `oc -n cilium logs deploy/cilium-operator | grep -i -E 'gateway|ingress'`, `oc -n cilium logs ds/cilium-envoy`, `oc get ingress,gateway,httproute -A -o yaml` (status conditions) |
| conformance | `artifacts/conformance/run.log` (openshift-tests output), `junit/*.xml` (per-test failure text), `fixes.txt` (the disconnected workarounds the runner pod applied), `dry-run.err` when X01 fails; with `KEEP_NS=1` the pod stays: `oc -n cil-e2e-conformance exec openshift-tests -- ls /results` |
| disruption | `logs/disruption.log` (per-client request counts), `artifacts/disruption/` (node and pod states), `oc -n cilium get pods -o wide` (agent restarts), `cilium-dbg status --verbose` on the drained/rebooted node; after a failed run make sure the node is uncordoned (`oc get nodes`) |
| refill | `artifacts/refill-multus-*.log` (why Multus crashed), `artifacts/refill-pods-*.json`, `oc -n cil-e2e-refill get events`, `cilium-dbg status` on the node (IPAM), agent logs `grep level=error`; after a failed run make sure the node is uncordoned (`oc get nodes`) |
| any, on Isovalent | `oc -n cilium get ciliumconfig -o yaml` (status conditions), `oc -n cilium logs deploy/clife-controller-manager` (reconcile errors), agent logs `grep -i 'feature'` (feature-gate refusals) |

## 5. Known limitations: expected results, don't "fix" them

1. **Open-source Cilium 1.20: Gateway API does not run on OpenShift 4.22** (`G00` SKIP, preflight `P06` WARN). Cilium 1.20 requires Gateway API CRDs **≥ v1.6.1** (TLSRoute v1, ReferenceGrant v1). OpenShift 4.22 ships **v1.4.1 standard** and its admission policy `openshift-ingress-operator-gatewayapi-crd-admission` blocks anyone but the Ingress Operator from creating or changing *any* `gateway.networking.k8s.io` CRD. The operator logs `Required GatewayAPI resources are not found` and disables the feature. This was reproduced on minikube with the exact CRDs copied from an OpenShift 4.22.23 cluster.
   - Envoy-based ingress that **does** work: **Cilium Ingress** (suite 70, part A, `I01`–`I05`).
   - Gateway API on this cluster: OpenShift's own implementation (Ingress Operator + OpenShift Service Mesh 3, Istio/Envoy; it needs that operator mirrored). Create its GatewayClass (a human decision), then run `GATEWAY_CLASS=<name> ./e2e/run.sh gateway` to apply the same route tests (`G01`–`G07`) to it.
   - Do **not** disable the admission policy or install other Gateway API CRDs.
   - OpenShift 5.0.6 ships **v1.5.1**, which already serves TLSRoute `v1` and ReferenceGrant `v1`. Whether Cilium 1.20 accepts it hasn't been tested yet (`docs/validation/upi/`). If the cluster has `gatewayAPI.enabled`, report what `G00` and the operator log say.
2. **`R04` WARN on Cilium.** The OpenShift-documented "allow from openshift-ingress" NetworkPolicy relies on OVN-Kubernetes treating host-network router traffic as that namespace. Cilium sees the router as `host`/`remote-node`, so the policy blocks the router whenever the router and the backend sit on different nodes. `R05` shows the Cilium policy that works (`fromEntities: [host, remote-node]`).
3. **`B08`: some resets during BGP failover are expected.** ACI has no resilient ECMP hashing. PASS means traffic recovered, not that zero requests failed.
4. **L2 announcements:** one node carries all of a VIP's traffic, and `externalTrafficPolicy: Local` is unsupported. Repeated failovers can trip ACI rogue-endpoint control (see `docs/aci-bgp-and-l2.md` §4); leave more than 60 s between `lb-l2` runs.
5. **CiliumIdentities** are garbage-collected about 15 min after their pods are gone, so the count reported after churn does not drop right away. That is INFO, not a leak. Leaks are checked through CiliumEndpoints and IPAM (`C03`, `C04`).
6. If **`N06` (L7 policy) and `I01` (Ingress) time out while L3/L4 tests pass**, the nodes probably lack the netfilter TPROXY modules Envoy needs (`bpf.tproxy=false` is the default). Report it. The fix (`bpf.tproxy=true`, beta) is a human decision.
7. `cilium connectivity test` skips its "world" tests unless `CT_EXTERNAL_*` point at internal targets.
8. **`H09` fails only on `check-log-errors`.** That test scans each Cilium pod's *whole* log and fails on errors logged before the run too: the `[=] ... check-log-errors` section of `artifacts/connectivity-test.log` lists them. Compare their timestamps with the run's start and with `oc get clusterversion version -o jsonpath='{.status.history[-1].completionTime}'`. If every flagged line, and the last restart of any pod it names, predates the run (typically the cluster installation, when the API was still coming up), report H09 as "connectivity tests all pass; check-log-errors flags install-time logs" with that evidence. Logs from during the run are a real finding. Either way, don't restart Cilium pods to clear the logs; that is a human decision. Seen on OpenShift 5.0.6 (`docs/validation/upi/`).
9. **Conformance on a disconnected cluster needs three workarounds, applied by the runner pod and listed as `X01` INFO.** `openshift-tests` extracts the test binaries from the release payload without looking at the cluster's IDMS/ICSP, so the pod points it at the mirrored release (`EXTENSIONS_PAYLOAD_OVERRIDE`), rewrites its cached `image-references` to the mirrors and trusts the cluster's extra registry CA. On a cluster without OVN-Kubernetes, OpenShift's own `ovn-kubernetes-tests-ext` panics while it builds its test list (it reads the `k8s.ovn.org/node-primary-ifaddr` node annotation); its tests are OVN-Kubernetes' own, so the pod replaces it with an empty extension. This is an OpenShift test-tooling issue (seen with 5.0.6), not a Cilium failure. Report it as such; don't change the workarounds. `X02` is openshift-tests' own exit code, which also covers its monitor tests (alerts, API availability). On a hosted cluster the `apiserver-incluster-availability` monitor always fails, because it needs a management-cluster kubeconfig (`HYPERSHIFT_MANAGEMENT_CLUSTER_*`). `X03` is the network verdict; list the failed monitors in the report as they are.
10. **Conformance `X03`: the Netpol test "should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed" fails on Cilium.** Cilium does not apply a NetworkPolicy `ipBlock` to pod IPs (its documented behaviour: CIDR rules don't apply between Cilium-managed endpoints; `policy-cidr-match-mode: nodes` adds node IPs, not pods). Kubernetes describes `ipBlock` as meant for cluster-external IPs. The other `ipBlock` tests pass only because they probe within milliseconds of creating the policy; this one changes a policy that is already enforced. Report X03 with that diagnosis (reproduced by hand on OpenShift 5.0.6 + Cilium 1.20.6). For users it means: select pods with `podSelector`/`namespaceSelector`, not with their IPs. "should deny ingress access to updated pod" can fail too (1 run in 3 there): a label added to a running pod took 8–34 s to reach its Cilium identity (agent log: "Resolving identity labels (non-blocking)" → "Identity of endpoint changed"), and the test waits about 20 s. Report it with those agent-log timestamps; tuning Cilium is a human decision. Any other `[sig-network]` failure is a real finding.
11. **Disruption: `D01`/`D03` WARN means traffic recovered but some requests failed** during the agent restart or the drain (in-flight connections on the restarted node). FAIL means it did not recover, or the setup (drain, reboot) did not complete.
12. **`U01` WARN: the node can't hold 500 pods.** OpenShift's default is 250 per node. The suite then runs with as many as fit; say that number in the report, not 500. Raising it needs `maxPods` and enough pod IPs per node, and the IP range can only be chosen at installation (`docs/test-coverage.md`, "500 pods per node"). Both are human decisions.
13. **`U03`, `U07` and `U08` FAIL together: Multus ran out of threads.** With 200 or more pods starting or stopping at the same moment, Multus can hit the kubelet's `podPidsLimit` (4,096) and crash. `U07` then says "it ran out of threads". Cilium releases the IPs late (8 to 10 minutes), and `U08` reports when. This is a real problem of the node's configuration, not a flake: report it, and leave the kubelet configuration to a human (`docs/test-coverage.md`, "500 pods per node").

### Isovalent only

14. **Enterprise feature gates.** Isovalent grades features; with the default `enterprise.featureGate.strict: true` the agent and operator **refuse to start** when a non-Stable feature is enabled without approval. The kit uses three: `L2Announcement` (Beta), `IngressController` and `GatewayAPI` (Limited). If the humans got them approved, they are listed in the CiliumConfig (`P10` prints the list). If they disabled one instead, the matching suite SKIPs (`lb-l2`, Ingress `I00`, Gateway `G00`). That is a decision, not a failure. Never add to `approved` or set `strict: false` yourself.
15. **Gateway API works with Isovalent 1.19 on OpenShift 4.22** (unlike open-source 1.20, item 1). Cilium 1.19 requires GatewayClass/Gateway/HTTPRoute/GRPCRoute v1 and ReferenceGrant v1beta1, and TLSRoute is optional; all are in the Gateway API v1.4.1 standard CRDs that OpenShift 4.22 installs. This was verified on 2026-12-04 with open-source 1.19.11 (the base of Isovalent 1.19): GatewayClass Accepted, Gateway Programmed, HTTPRoute served 20/20 with a 10/10 backend split. So with `gatewayAPI.enabled` and `GatewayAPI` approved, expect GatewayClass `cilium` Accepted and `G01`–`G07` to run. If the operator still logs `Required GatewayAPI resources are not found`, `P06` names the missing kinds: report it, with `oc get crd | grep gateway.networking.k8s.io`. The admission-policy rule from item 1 applies here too.
16. **Monitoring:** the agent dashboard's policy-change failures panel stays empty on 1.19 (it filters on 1.20's `outcome="failure"`; 1.19 reports `outcome="fail"`). `M09` accepts empty panels, so nothing fails; just don't read an empty panel there as "no policy failures" (query `cilium_policy_change_total{outcome="fail"}` instead).

## 6. Report back to the human

Send `e2e/results/$RUN_ID/report.md`, the debug bundle(s), and a short summary in this shape:

```
Cilium <ver> (open-source or Isovalent, from P10) / OpenShift <ver> — E2E run <RUN_ID>
Result: <n> PASS, <n> FAIL, <n> WARN, <n> SKIP
Blocking failures: <ID — one line each, with your diagnosis and the evidence file>
Known limitations hit: <G00 / R04 / ...>; Isovalent features disabled for lack of approval: <...>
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
| `e2e/tools/ovn-migration-inventory.sh` | read-only: what an OVN-Kubernetes cluster uses that Cilium does not (before a migration, `docs/migration.md`) |
| `packages/` | Helm chart + helm / cilium / hubble CLIs; run `./packages/unpack.sh` once |
| `deploy/` | values, day-0 render, `day2-apply-cilium.sh` (**human approval required** for `--apply`) |
| `monitoring/` | official Cilium/Hubble Grafana dashboards, ServiceMonitors, Grafana installer (**human approval required**) |
| `examples/` | hand-run L2 / BGP LoadBalancer manifests (the suites create their own objects; don't apply these during a run) |
| `mirror/` | connected-side files (imageset, package fetcher, signature copier); nothing to run on the bastion |
| `isovalent/` | the Isovalent variant: `deploy/` (the CiliumConfig, day-0 render, `day2-apply-ciliumconfig.sh`, **human approval required** for `--apply`; `inspect-clife-image.sh`, read-only), `mirror/`, `packages/` (Isovalent CLIs; `packages/bundle/` holds the subscription bundle, not in git), `docs/subscription.md` |
| `docs/e2e-explained.md` | the suites in plain language for humans: what, how and why |
| `docs/test-coverage.md` | what is tested, pass criteria, where it was validated, what is not covered |
| `docs/e2e-checks.md` | catalog of every check ID (regenerate with `python3 e2e/tools/gen-catalog.py > docs/e2e-checks.md`) |
| `docs/validation/` | results of runs on real clusters: `upi/` and `hosted-cluster/`, one page each |
| `docs/aci-bgp-and-l2.md` | what the network team configures in ACI for BGP and L2 VIPs (incl. Isovalent BGP/BFD) |
| `docs/hosted-clusters.md` | Cilium in a HyperShift hosted cluster |
| `docs/migration.md` | OVN-Kubernetes → Isovalent and open-source Cilium → Isovalent |
| `docs/upstream/` | offline open-source Cilium documentation, 1.20.5 and 1.19.11 (source `.rst`; `docs/build-offline-html.sh` renders it). Isovalent's own docs are not in this public repo |
