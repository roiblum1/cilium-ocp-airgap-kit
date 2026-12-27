# What the E2E suite tests

`e2e/run.sh` verifies open-source **Cilium 1.20.x as the CNI of OpenShift 4.22 and 5.0** (UPI, disconnected), and **Isovalent Networking for Kubernetes 1.19** (`isovalent/`), from node health to north-south L7. The suite is the same for both; it reads what the cluster runs and adapts (enterprise is open-source Cilium plus enterprise features; preflight `P10` reports the distribution). This page covers:
- what each suite checks and how it decides PASS/FAIL
- where the suite itself was validated
- what is **not** covered

For the same suites in plain language, with the reason behind each one, read [`e2e-explained.md`](e2e-explained.md). The full list of check IDs is in [`e2e-checks.md`](e2e-checks.md). How to run it is in [`../AGENTS.md`](../AGENTS.md).

**Ground rules every suite follows**
- Only the images from `mirror/imageset-cilium.yaml`: echo server (HTTP 8080 / gRPC 7070 / TCP 9090; it reports pod name, client IP, URL and headers), alpine-curl, busybox, network-perf.
- Pods pass OpenShift `restricted-v2` and upstream "restricted" PSA. The exceptions are the host-network client and the connectivity/perf namespaces, which get explicit SCC bindings.
- A check that cannot run its setup reports **FAIL** ("test setup broken, result unknown"), never PASS.
- Balancing checks open a **new TCP connection per request** (one `curl` each), so they measure Cilium's per-connection backend selection.
- "Traffic during …" checks send a request every 0.2 s (2 s timeout) for `LOAD_SECONDS` and count non-2xx/3xx answers.

## Coverage by area

### 1. Platform and Cilium health: `health` (H01–H09)
| What | How / pass criteria |
|---|---|
| Cilium components | `cilium` DaemonSet ready on every node; `cilium-operator`, `cilium-envoy`, `hubble-relay` rolled out |
| Agent health per node | `cilium-dbg status --brief` = OK; *Cluster health* N/N nodes reachable (proves VXLAN UDP 8472 + TCP 4240 + ICMP across segments) |
| kube-proxy replacement | KPR = True on the agent; no kube-proxy / OVN-K / SDN DaemonSet; CNO `deployKubeProxy=false`; networkType = Cilium |
| IPAM | Every CiliumNode has a pod CIDR; per-node allocation reported |
| OpenShift | `co/network` Available and not Degraded, multus ready, all ClusterOperators healthy |
| Upstream conformance | `cilium connectivity test` (cilium-cli v0.20.3) with every image redirected to the mirror. Internet-dependent tests are excluded unless `CT_EXTERNAL_*` names internal targets. Exit code 0 = PASS; JUnit in artifacts |

### 2. Monitoring: `monitoring` (M01–M09)
| What | How / pass criteria |
|---|---|
| Metrics enabled | `cilium-config` has agent / operator / Hubble metrics settings |
| Endpoints serve | API-server pod proxy to agent :9962, operator :9963, Hubble :9965, Envoy :9964 returns `cilium_*` / `cilium_operator_*` / `hubble_*` / `envoy_*` samples |
| Services + ServiceMonitors | 4 metrics Services with endpoints; 4 ServiceMonitors; namespace has the cluster-monitoring label |
| Scraping | `up == 1` for every target of each job (PromQL via `promtool` in the Prometheus pod) |
| Dashboard labels | Series exist with `k8s_app="cilium"`, `io_cilium_app="operator"`, `cluster` (what the dashboards filter on) |
| Grafana | Healthy; datasource health OK with its token; 6 dashboards in folder *Cilium* |
| Dashboards show data | Generates DNS + HTTP traffic through Cilium's proxies, waits two scrapes, then runs **every panel query** (variables widened to `.*`) through Grafana's datasource proxy. Each dashboard needs at least one panel with data. Per-dashboard counts are recorded |

### 3. Pod churn benchmark: `churn` (C01–C09)
| What | How / pass criteria |
|---|---|
| Burst create | `CHURN_PODS_PER_NODE` × nodes pods (topology-spread) until all Ready. Wall time, pods/s, and per-pod percentiles: create→scheduled, **scheduled→network ready** (`PodReadyToStartContainers`, i.e. sandbox + CNI ADD), scheduled→container start, create→Ready |
| Addressing | Every pod has an IP, all unique; one CiliumEndpoint per pod |
| Burst delete + leaks | Scale to 0 until all pods are gone; within 90 s **no CiliumEndpoint and no IPAM allocation** remains for the namespace on any node |
| Soak | `CHURN_CYCLES` × (up, down), each cycle with a new label set (new security identity). Per-cycle times; leak check again; identity count (INFO, GC runs after about 15 min) |
| Network at container start | `JOB_PODS` short-lived Job pods whose **first** action is DNS + TCP + HTTP to a ClusterIP, with no retry. PASS = 0 failures |
| Rollout under load | `rollout restart` of a 4-replica Deployment behind a ClusterIP during continuous requests. PASS = **0 failed requests** |
| Density (optional) | `DENSITY_PODS_PER_NODE` pods per node all Ready, IPAM per node, release afterwards |
| Agent stability | No Cilium pod restart during the suite; no `level=error` agent log lines (WARN); API rate-limiter and regeneration-time metrics before/after |

### 4. StatefulSets: `sts` (S01–S07)
| What | How / pass criteria |
|---|---|
| Start-up | Parallel StatefulSet, time to all Ready, per-pod latencies |
| Stable identity | `<pod>.<headless>` reaches exactly that pod (by the echoed hostname); headless DNS returns one A record per ready pod |
| Pod replacement | Delete one pod: recreated and Ready; new IP; **the DNS name follows the new pod**; time to reachable by name |
| Scale | Down to 2: ClusterIP balances only over the remaining pods. Back up: balances over all |
| Rolling update under load | Update the pod template during continuous ClusterIP requests. PASS = 0 failed requests |
| PVC (optional) | Data on the volume survives pod replacement (`STS_STORAGE_CLASS`) |

### 5. Services, east-west load balancing: `services` (V01–V08)
| What | How / pass criteria |
|---|---|
| ClusterIP distribution | From a client **on every node**: every backend answers, no errors, max deviation from the mean ≤ 60 % per client and ≤ 35 % aggregated |
| sessionAffinity ClientIP | All requests from one client hit one backend |
| internalTrafficPolicy Local | Only node-local backends answer |
| NodePort | Every node answers on the NodePort from the external client |
| Host-network client | ClusterIP works from a `hostNetwork` pod (socket LB in the host namespace) |
| Plain TCP + DNS | TCP echo via ClusterIP:9090; cluster DNS (UDP) through the DNS ClusterIP |
| Backend scale under load | Scale backends 3→1→3 during traffic. PASS = 0 failed requests |
| Service programming benchmark | `SVC_COUNT` Services in one apply: time until the last one is reachable; all present in the agent's BPF service map |

### 6. Network policy: `netpol` (N01–N09)
Every "blocked" expectation is checked via both the ClusterIP and the pod IP.

| What | How / pass criteria |
|---|---|
| Baseline | Everything connects without policy |
| Default-deny ingress | Everything blocked; **time until enforced** measured |
| namespaceSelector AND podSelector | Only the matching pod in the matching namespace gets in; **time until allowed** measured |
| Port-level | 8080 allowed, 9090 blocked |
| Egress default-deny + DNS | Allowed by name (DNS to the DNS pods' real ports, 53 **and 5353** on OpenShift), other namespace blocked |
| L7 HTTP (Envoy) | CiliumNetworkPolicy: GET /allowed → 200, GET /denied → 403, POST → 403; L3 still enforced |
| Deny wins | CiliumClusterwideNetworkPolicy `ingressDeny` blocks a namespace despite an allow-all NetworkPolicy |
| Visibility | `hubble observe --verdict DROPPED` shows the policy drops |
| FQDN | `toFQDNs` allows exactly the internal FQDN (registry by default); in-cluster traffic not in the policy is blocked |

### 7. OpenShift Routes: `routes` (R01–R05)
| What | How / pass criteria |
|---|---|
| HTTP + edge-TLS Routes | Through the default IngressController from the external client |
| Router balancing | roundrobin over 3 backends |
| Router + NetworkPolicy | The OpenShift-documented "allow from openshift-ingress" policy. **Expected WARN with Cilium**: the host-network router is identity `host`/`remote-node`. R05 proves `fromEntities: [host, remote-node]` works |

### 8. LoadBalancer without BGP, L2 announcements: `lb-l2` (L01–L06)
| What | How / pass criteria |
|---|---|
| LB-IPAM | IP from the pool within 60 s; pool conflict detection |
| Leader election | One announcing node holds the Lease |
| Reachability + balancing | External client → VIP balanced over all backends; source IP seen by backends recorded |
| ARP | Exactly one MAC answers ARP for the VIP (when `arping` exists) |
| Failover | Stop announcing from the leader during traffic: **Lease moves**, time measured, traffic recovers (GARP picked up) |
| Agent restart on leader (`ALLOW_DISRUPTIVE=1`) | Traffic recovers |

### 9. LoadBalancer with BGP: `lb-bgp` (B01–B09) + [`aci-bgp-and-l2.md`](aci-bgp-and-l2.md)
| What | How / pass criteria |
|---|---|
| Control plane | CiliumBGPNodeConfig per bare-metal node; **every node ↔ every peer Established** (time measured) |
| Advertisement | VIP from the BGP pool; every node advertises the /32; optional check that it is on the leaf (`BGP_PEER_SHOW`) |
| Data plane | Routed external client → VIP balanced over all backends |
| ECMP | The fabric spreads traffic over several bare-metal nodes (ingress node identified by its SNAT address) |
| externalTrafficPolicy Local | Only nodes with a local backend advertise; client source IP preserved |
| Failover | One node stops peering during traffic: traffic recovers through the others; session re-established after relabel |
| Graceful restart (`ALLOW_DISRUPTIVE=1`) | Agent restart on a BGP node: ≤ 2 failed requests, sessions back |

### 10. North-south L7 through Envoy: `gateway` (I01–I05, G00–G07)
| What | How / pass criteria |
|---|---|
| Cilium Ingress | Path routing, host routing, unknown host → 404, TLS termination, HTTP→HTTPS redirect on TLS hosts, Envoy balancing, default-deny blocks Envoy until `fromEntities: [ingress]` |
| Gateway API (any GatewayClass; `cilium` when Accepted) | Gateway Programmed with an address from an LB pool; HTTPRoute Accepted/ResolvedRefs; path + header matches; unmatched → 404; **80/20 weighted split within ±10 points**; request/response header modifiers; URL rewrite; redirect 301; HTTPS listener; cross-namespace backend refused without and allowed with a ReferenceGrant |

On OpenShift 4.22 with open-source Cilium 1.20, `G00` is **SKIP by design**: its Gateway API controller cannot run there (see `AGENTS.md` §5, item 1). Isovalent 1.19 does run on 4.22's CRDs, so there `G01`–`G07` are expected to run once `GatewayAPI` is approved (item 13). The same G-tests can target OpenShift's own Gateway implementation with `GATEWAY_CLASS=<name>`.

### 11. Performance (optional): `perf` (F01)
`cilium connectivity perf`: netperf TCP_RR, TCP_CRR and TCP_STREAM (single and multi-stream), pod-to-pod and host-to-host, same node and across nodes. JSON results in artifacts.

### 12. OpenShift conformance (optional): `conformance` (X00–X03)
OpenShift's own test binary, `openshift-tests` from the release's `tests` image, run in a pod inside the cluster (cluster-admin service account, labelled ClusterRoleBinding). The default suite is `openshift/network/third-party`, the network suite meant for third-party CNI plugins: on OpenShift 5.0.6 that is **77 `[sig-network]` tests** (DNS, Services incl. session affinity and NodePort, EndpointSlices, Netpol, HostPort, Proxy, pod networking). `CONFORMANCE_SUITE=openshift/conformance/parallel` runs the much larger general suite.

| ID | Pass criteria |
|---|---|
| X00 | INFO: tests image, network type, number of IDMS/ICSP mirror rules and extra CA certificates handed to the pod. SKIP when not OpenShift or the tests image can't be found (`CONFORMANCE_IMAGE`) |
| X01 | The runner pod starts and `openshift-tests run --dry-run` lists the suite's tests. INFO lines name every disconnected workaround the pod needed (`AGENTS.md` §5, item 9) |
| X02 | `openshift-tests run` completes with rc 0 within `CONFORMANCE_TIMEOUT`. INFO: passed/failed/flaky/skipped from the JUnit files, which also hold openshift-tests' monitor and invariant tests (about 1,900 entries for the network suite; a test that failed and then passed on retry counts as flaky) |
| X03 | The network verdict: no `[sig-network]` / `[sig-network-edge]` test failed; the detail gives the count |

**Test images (disconnected).** The tests pull their images from `--from-repository` (default `quay.io/openshift/community-e2e-images`). Mirror them once:
1. Run `./e2e/run.sh conformance` with `CONFORMANCE_IMAGE_REPO` empty. The pod lists the tests and writes the mirror lists, then the suite SKIPs `X02`: `artifacts/conformance/images.txt` (all images of every OpenShift suite, about 53, several GB) and `images-network.txt` (the 10 the network suite uses: agnhost, the DNS test image, busybox, nginx, pause; **about 235 MB** for linux/amd64). The suite adds the Kubernetes test images that `openshift-tests images` leaves out (on 5.0.6 `pause:3.10.2`, which "Service endpoints latency" needs).
2. On the connected side: `oc image mirror --filter-by-os=linux/amd64 -f images-network.txt` (or to a directory with `--dir`, carried over, then `--from-dir`). The destination repository is `$REGISTRY/openshift/community-e2e-images` unless you edit the file.
3. Set `CONFORMANCE_IMAGE_REPO` to that repository and run the suite again.
The tests image itself is part of the release payload, so it is already mirrored. On a hosted cluster (no CVO in the guest) the suite asks the registry for it with `oc adm release info`; if the bastion can't do that, set `CONFORMANCE_IMAGE`.

### 13. Disruption (optional, `ALLOW_DISRUPTIVE=1`): `disruption` (D00–D06)
Traffic keeps running while Cilium and the nodes are disturbed. A web Deployment (2 pods per node, at least 4), a client DaemonSet and a PDB live in `cil-e2e-disrupt`.

| ID | What | Pass criteria |
|---|---|---|
| D01 | Delete each node's Cilium agent pod in turn while every client loads the ClusterIP for `DISRUPT_LOAD_SECONDS` | PASS: 0 failed requests; WARN: recovered with some failures; FAIL: no recovery. New agent Ready |
| D02 | Delete the Cilium operator pods while the web Deployment scales up | Operator back Ready; the new backends get traffic (every backend reached) |
| D03 | `oc adm drain` one worker (`DISRUPT_NODE`, default: the first worker that isn't a control-plane node) while a client on another node loads the Service for `DISRUPT_DRAIN_LOAD_SECONDS` | Drain completes (no `--force`); web pods moved off; traffic verdict as D01 |
| D04 | With `DISRUPT_REBOOT=1`: reboot the drained node (`oc debug node/… -- chroot /host systemctl reboot`) | Node goes NotReady, comes back Ready within `DISRUPT_REBOOT_TIMEOUT`, agent Ready, `cilium-dbg status --brief` OK, pod CIDR unchanged |
| D05 | Uncordon; client on the node and a backend pinned to it | 20/20 requests each way |
| D06 | With `DISRUPT_WATCH_MINUTES>0`: watch the cluster while a human runs an upgrade or MachineConfig rollout | No failed requests during the window (node states logged) |

The suite always uncordons the node on exit. Run it only with a human's approval (`AGENTS.md` rule 2).

## Benchmarks the report collects (`metrics.tsv`)
- **Churn:** burst create/delete wall time, pods/s, and p50/p90/p99/max for create→scheduled, scheduled→network-ready, scheduled→container-start, create→ready (burst, soak, Job pods, StatefulSet)
- **Services:** time until N new Services are reachable; per-client and aggregated distribution
- **Policy:** deny and allow propagation time
- **LB-IPAM:** IP assignment time
- **L2:** Lease move time, failover traffic window
- **BGP:** session establishment, failover traffic window
- **Gateway:** Programmed time, split ratio
- **Monitoring:** panels with data per dashboard
- **Perf:** netperf throughput and latency

## Where the suite was validated

The suite was developed and run against two environments before handover (A, B), then run on a real OpenShift cluster with Cilium as its CNI (C). In every case the "bastion" was a RHEL UBI9 container (bash 5.1, Python 3.9, curl 7.76), so it matched the real bastion.

**A. minikube, Cilium 1.20.5.** 3 nodes, Kubernetes 1.37, no kube-proxy, rendered with the same feature set as `deploy/cilium-values-ocp.yaml`. The client sat on the node segment, like the bastion on the VM network. A BGP peer was simulated with FRR 10.7.1: dynamic neighbors, `maximum-paths 8`, L4 ECMP hash, and the client routed through it.

| Suite | Result | Notable numbers |
|---|---|---|
| preflight | all PASS (WARN: no REGISTRY, expected there) | 4/4 images pull and run |
| health | 15/15 PASS | `cilium connectivity test`: **63 tests / 499 actions OK** (75 internet tests skipped by the offline filter) |
| monitoring | 24/24 PASS (after the retry fix for targets of restarted pods) | panels with data: agent 48/70, operator 3/9 (rest = AWS ENI IPAM), Hubble 25/33, network-ns 6/8, DNS-ns 3/4, L7 HTTP 9/11 |
| churn | all PASS | 30-pod burst Ready in 3.6 s, deleted in 2.4 s, endpoints + IPs released in 4.4 s; scheduled→network-ready p99 2 s; 30/30 Job pods connected on first try; 0 errors during rollout |
| sts | all PASS | DNS name follows a replaced pod 6.6 s after delete; 0 errors during rolling update |
| services | all PASS | ClusterIP max deviation 14–18 % per client, 1 % aggregated; 40 Services reachable 1.1 s after apply |
| netpol | all PASS | deny enforced in 1.2 s, allow in 0.2 s; Envoy L7 403s; deny-wins; Hubble drops visible |
| lb-l2 | all PASS | one ARP MAC; Lease moved in 0.94 s with **0 failed requests** |
| lb-bgp (`ALLOW_DISRUPTIVE=1`) | 12/12 PASS | sessions up in 3.3 s; ECMP over both BGP nodes; node failover and agent restart (graceful restart) with 0 failed requests |
| gateway | Cilium Ingress 9/9 PASS with OpenShift's exact v1.4.1 Gateway CRDs (G00 SKIP, as on OpenShift) · Gateway API 16/16 PASS after installing v1.6.3 CRDs | 80/20 split measured 75/25 |
| day-2 tool | `--diff` idempotent (Hubble certs kept), shows a changed value; `--apply` re-rendered and restarted operator → Envoy → agents cleanly | |

Final regression of preflight → gateway after all fixes: **145 PASS, 0 FAIL**, 1 WARN (no REGISTRY), 7 SKIP (routes on non-OpenShift, PVC, density, disruptive tests, FQDN without target).

**B. Shared OpenShift 4.22.23 cluster (OVN-Kubernetes, platform None, 3 nodes).** This ran only the CNI-agnostic parts, to prove OpenShift compatibility: SCC/PSA, the router, DNS on 5353, `promtool` in the platform Prometheus. Cilium-specific checks SKIP there by design.

| Suite | Result |
|---|---|
| preflight / health | all test images pass `restricted-v2`; ClusterOperators/multus checks PASS; P04 "no Cilium" FAIL is correct |
| churn, sts, services | First run: S04 hit `kubectl wait --timeout=2s` on a high-latency API link (fixed: plain GET polling), and C06 counted one >1 s reply as a failure (load probes now allow 2 s). **Re-run after the fixes: sts + churn 17/17 PASS.** V04 NodePort was unreachable only because the test client was outside the lab network |
| netpol | all Kubernetes NetworkPolicy checks PASS, including egress DNS to OpenShift's DNS pods on 5353 |
| routes | R01–R04 PASS (HTTP, edge TLS, roundrobin 3 % deviation, and the OpenShift allow-from-ingress policy, which works on OVN-K; with Cilium the same check is expected to WARN) |

**C. OpenShift 5.0.6 with Cilium 1.20.6 (2 bare-metal nodes, air-gapped lab), 2026-12-26.** This was the first run with Cilium as the CNI of a real OpenShift cluster. It ran every suite that stays in its own namespaces; `lb-l2` and `lb-bgp` were left out because they label nodes. Details, the generated report and the kit bugs it exposed are in [`validation/2026-12-26-openshift-5.0.6-cilium-1.20.6/`](validation/2026-12-26-openshift-5.0.6-cilium-1.20.6/README.md).

| Suite | Result |
|---|---|
| preflight | 17 PASS, 2 SKIP (L2/BGP not configured); all test images pull from the mirror |
| health | 17 PASS, 1 FAIL: `cilium connectivity test` **62/63 tests, 471/473 actions OK**. The failure is `check-log-errors` flagging logs from the cluster installation (`AGENTS.md` §5.8) |
| churn, sts, services, netpol | **58/58 PASS**, PVC-backed StatefulSet included: 40-pod burst Ready in 4.7 s, scheduled→network-ready p99 3 s, zero failed requests in every rollout/scale test, L7 and CCNP policies enforced |
| routes | 4 PASS, `R04` WARN (expected on Cilium) |
| gateway | Cilium Ingress 9/9 PASS; Gateway API not enabled (SKIP) |
| monitoring | M01–M03 PASS (all four metrics endpoints serve data), `M04` FAIL because `monitoring/install.sh` was not run |

Kit bugs found by this run and fixed in the same commit: `H09` on OpenShift needs the privileged SCC in `cilium-test-ccnp1/2` as well (cilium-cli v0.20); `R02` must wait for the edge route like `R01` does; `KEEP_NS=1 ./e2e/run.sh <suite>` was overridden by `config.env`.

**C2. OpenShift 5.0.6 hosted cluster (HyperShift, Agent platform, 2 bare-metal workers) with Cilium 1.20.6, 2026-12-26.** Same suites, plus `perf`, `conformance` and `disruption`, on a hosted cluster running on the cluster from C. Details: [`validation/2026-12-26-openshift-5.0.6-hosted-cluster-cilium-1.20.6/`](validation/2026-12-26-openshift-5.0.6-hosted-cluster-cilium-1.20.6/).

| Suite | Result |
|---|---|
| preflight, health | 34 PASS, 2 SKIP, `H05` WARN (`networkType: Other` on a hosted cluster; the check now accepts it, re-check PASS). `cilium connectivity test` **63/63 tests, 474/474 actions OK**, through HyperShift's kube-apiserver-proxy |
| churn, sts, services, netpol | **57 PASS**, `S07` SKIP (no StorageClass): 40-pod burst Ready in 4.2 s, scheduled→network-ready p99 2 s, zero failed requests in every rollout/scale test |
| routes, gateway | 13 PASS, `R04` WARN (expected), Gateway API SKIP (not enabled) |
| monitoring | M01–M03 PASS, `M04` FAIL (`monitoring/install.sh` not run) |
| perf | First run `F01` FAIL: kit bug (cilium-cli recreates its namespace without the privileged SCC/PSA). After the fix: PASS, pod-to-pod across nodes 22.7 Gbit/s, TCP_RR p50 52 µs |
| conformance | `openshift-tests` `openshift/network/third-party`: **75–76 of 77 network tests pass** (3 runs). Always failing: the `ipBlock` overlap test (Cilium doesn't apply `ipBlock` to pod IPs, `AGENTS.md` §5 item 10). Once in 3 runs: "deny ingress access to updated pod" (a relabeled pod took longer than the test's 20 s to get its new identity; measured 8–23 s here, 16–34 s on the hub) |
| disruption | **19/19 PASS**: 0 failed requests during agent restarts (1,734 requests) and a node drain (1,155); operator restart; node reboot back Ready in 197 s with Cilium OK and the pod CIDR kept |

**D. Isovalent variant, `isovalent/` (2026-12-04).** Without a subscription bundle, only the parts that don't need one:

| What | How | Result |
|---|---|---|
| `isovalent/deploy/render-isovalent-manifests.sh` | 9 cases in a UBI9 container against a stand-in bundle shaped like Isovalent's (namespace, CRD, `clife-controller-manager` Deployment pinned by digest, sample CiliumConfig) | refuses: gates not approved, no digest mirror, a repo without a mirror, a tag-only image, CiliumConfig name mismatch, wrong networkType, a second run; renders with registry-level or per-repository mirrors and fills `k8sServiceHost` |
| `isovalent/deploy/ciliumconfig.py` gate check | approved inline / as a block list / one missing, `strict: false`, `minimumMaturity: Limited` | matches the chart's `enterprise_features_validate.yaml` rules |
| `isovalent/deploy/inspect-clife-image.sh` | against the public operator image `quay.io/isovalent/clife:v1.19.3-pre.1` | reads chart 1.19.3-pre.1, 18 default images, 36 gated features; the gate check uses the extracted levels |
| imageset | Red Hat certified catalog API (`clife.v1.19.11-cee.1` relatedImages), `skopeo list-tags` | operator package and image digests are real |
| **Gateway API on 1.19 with OpenShift 4.22's CRDs** | minikube (Kubernetes 1.37, no kube-proxy), open-source Cilium **1.19.11** (commit `0ea77482`, the base of Isovalent 1.19), Gateway API **v1.4.1 standard** CRDs only (what 4.22 installs), `gatewayAPI.enabled` | operator accepted the CRDs (no "Required GatewayAPI resources are not found"); GatewayClass `cilium` Accepted; Gateway Programmed with an LB-IPAM address; HTTPRoute Accepted/ResolvedRefs; **20/20 HTTP 200**, backend split **10/10**, RequestHeaderModifier applied, unmatched path 404. Not run: Isovalent's build, OpenShift's CRD annotations/admission policy (they don't change the schema) |
| dashboards / monitoring | enterprise chart vs open-source chart | same metrics Services and ServiceMonitor names; the 1.19 chart's dashboards match the 1.20 ones except one query (1.19 uses `outcome="fail"` where 1.20 uses `"failure"`) |

Not run anywhere yet, so the real cluster is the first time:
- Isovalent Networking for Kubernetes itself (any image from `containers.isovalent.com`, the real OpenShift bundle, the `clife` operator reconciling the kit's CiliumConfig, `P10`)
- `lb-l2` and `lb-bgp` on OpenShift, and real ACI BGP and ARP behaviour
- the OpenShift platform-monitoring path (ServiceMonitors, Thanos datasource, Route): `monitoring` `M04`–`M09`
- Cilium Gateway API on OpenShift 5.0 (v1.5.1 CRDs)
- `conformance` and `disruption` on a standalone (non-hosted) OpenShift cluster, and `conformance` with the broader `openshift/conformance/parallel` suite

## Not covered: known gaps
- IPv6 / dual-stack, transparent encryption (WireGuard/IPsec), Egress Gateway, ClusterMesh, BGP pod-CIDR advertisement (native routing), Bandwidth Manager, host firewall: not enabled in this kit.
- Multus secondary networks (macvlan/SR-IOV) next to Cilium.
- How fast policy follows a label added to a running pod. No suite measures it; conformance on OpenShift 5.0.6 + Cilium 1.20.6 showed 8–34 s from the label to the new identity (`validation/2026-12-26-openshift-5.0.6-hosted-cluster-cilium-1.20.6/`).
- OpenShift upgrades, MachineConfig rollouts and Cilium upgrades with traffic running are not driven by the kit: `disruption` `D06` only watches while a human runs them. Node drain and reboot are covered by `D03`/`D04`.
- Scale beyond the lab and long soaks (hours). Turn up `CHURN_*`, `DENSITY_PODS_PER_NODE`, `SVC_COUNT`, `CHURN_CYCLES` to stretch it.
- GRPCRoute, TLSRoute, TCPRoute/UDPRoute, BackendTLSPolicy; Hubble UI.
- Real Cisco ACI. BGP was validated against an FRR router with dynamic neighbors and ECMP. The leaf side is described in `aci-bgp-and-l2.md` and checked on the real fabric by `lb-bgp` (plus `BGP_PEER_SHOW`).
