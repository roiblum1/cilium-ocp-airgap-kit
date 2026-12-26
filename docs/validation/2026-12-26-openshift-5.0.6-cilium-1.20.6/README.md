# Validation run: OpenShift 5.0.6 + Cilium 1.20.6 (2026-12-26)

First run of the E2E suite against **Cilium as the CNI of a real OpenShift cluster**. Until now the suite had only run on minikube (Cilium, no OpenShift) and on an OVN-Kubernetes OpenShift cluster (OpenShift, no Cilium); see [`../../test-coverage.md`](../../test-coverage.md#where-the-suite-was-validated).

- [`report.md`](report.md) is the report the kit generated (`./e2e/run.sh report`), with lab host names and IPs replaced by placeholders.
- [`results.tsv`](results.tsv) and [`metrics.tsv`](metrics.tsv) hold the same data in machine-readable form.

## Result

**113 PASS · 2 FAIL · 1 WARN · 4 SKIP** across 9 suites. Neither FAIL points at Cilium. One is noise logged while the cluster was being installed; the other is monitoring that was deliberately not installed. Three bugs in the suite itself turned up and were fixed in the same commit as this page (see [Kit bugs found](#kit-bugs-found-and-fixed)).

| Suite | Result | Notable numbers |
|---|---|---|
| preflight | 17 PASS, 2 SKIP (L2/BGP not configured) | all 4 test images pull from the mirror and run |
| health | 17 PASS, **1 FAIL** (`H09`, see below) | `cilium connectivity test`: **62/63 tests, 471/473 actions OK**; 75 internet tests skipped by the offline filter |
| churn | 12 PASS, 1 SKIP (density) | 40-pod burst Ready in 4.7 s (8.5 pods/s), deleted in 4.6 s, endpoints + IPs released in 7.2 s; scheduled→network-ready p99 3 s; 60/60 Job pods connected on first try; 0 failed requests during rollout |
| sts | 11 PASS | PVC-backed (LVMS); DNS name follows a replaced pod 12 s after delete; data survives pod replacement; 0 failed requests during rolling update |
| services | 12 PASS | ClusterIP max deviation 9–16 % per client, 4 % aggregated; NodePort on every node; 0 failed requests while backends scale; 100 Services in the BPF LB map |
| netpol | 23 PASS | deny enforced in 4.5 s, allow in 4.0 s; Envoy L7 403s; CCNP deny wins over allow; Hubble shows the drops; `toFQDNs` to the mirror registry |
| routes | 4 PASS, 1 WARN (`R04`, expected) | edge-TLS route served 3.8 s after creation; router round-robin 0 % deviation |
| gateway | Cilium Ingress 9 PASS, Gateway API SKIP (not enabled) | path/host routing, TLS termination + http→https redirect, Envoy balancing 3 % deviation, `fromEntities: [ingress]` |
| monitoring | 8 PASS, **1 FAIL** (`M04`, expected) | agent, operator, Hubble and Envoy metrics endpoints serve data (666–4,482 samples each) |

### The two FAILs

- **`H09` `cilium connectivity test`: 1 of 63 tests failed.** Every connectivity test passed. The one failure is `check-log-errors`, which scans each Cilium pod's whole log. The lines it flagged all date from the cluster installation: the agent hit API timeouts while the control plane was still coming up, and Hubble Relay restarted 3 times. Install completed at 20:01 UTC; the flagged lines are from 19:40–19:55 UTC and the last relay restart from 19:44 UTC. During the 40-minute test window both agents logged **0 errors or warnings**. A cluster whose Cilium pods have been restarted after installation would pass this check. `AGENTS.md` §5 now explains how to tell such old log lines from a real problem.
- **`M04` ServiceMonitors present.** `monitoring/install.sh` (ServiceMonitors, Grafana) needs a human's approval and was not run on this lab cluster. The suite stops at that point, so `M05`–`M09` (Prometheus targets, dashboards with data) were not run.

### Expected or not run

- `R04` WARN is the documented Cilium behaviour (`AGENTS.md` §5): the OpenShift "allow from openshift-ingress" policy doesn't match the host-network router; the `R05` Cilium policy does.
- **Not run:** `lb-l2` and `lb-bgp` (they label nodes, which the lab's rules forbid, and need free IPs and BGP peers), `perf`, and the Prometheus/Grafana half of `monitoring`. Gateway API was not enabled in this cluster's Cilium config, so `G00` SKIPs.
- **Gateway API on OpenShift 5.0:** OpenShift 5.0.6 ships Gateway API **v1.5.1** standard CRDs. Unlike 4.22's v1.4.1, they already serve TLSRoute `v1` and ReferenceGrant `v1`, the versions whose absence keeps Cilium 1.20's Gateway API off on 4.22. Whether Cilium 1.20 accepts v1.5.1 is **untested**: that needs `gatewayAPI.enabled=true`, a change to the cluster's CNI configuration, which this run did not make.

### Reading the timings

The test client ran on a laptop that reached the cluster through an SSH tunnel over a VPN, at about 0.9 s per API call. That inflates every timing that includes API round trips from the client:
- `V08` (100 Services reachable after 90 s) is mostly the client creating 100 Services one by one. The BPF LB map held all 100.
- `N02`/`N03` policy propagation (4.5 s / 4.0 s) includes applying the policy and polling through `oc exec`. On the minikube run, with a local client, the same checks took 1.2 s / 0.2 s.

Pod-side numbers (scheduled→network-ready, pod start, load-balancing spread, zero-failure windows) are measured inside the cluster and are not affected.

## Kit bugs found and fixed

| Where | Symptom | Fix |
|---|---|---|
| `e2e/suites/10-health.sh` (`H09`) | `cilium connectivity test` timed out after 5 min: `client-ccnp` never got a pod. cilium-cli v0.20 also runs its CCNP tests in `cilium-test-ccnp1` and `cilium-test-ccnp2`. On OpenShift, pods there need the privileged SCC, which the suite only granted in `cilium-test-1`. The two namespaces were also left behind after the run. The FAIL detail listed no failing test. | The suite now creates all three namespaces with the privileged SCC (they carry the e2e label, so `run.sh teardown` removes them too) and deletes all three afterwards. The FAIL detail now includes setup errors such as `timeout reached …`. |
| `e2e/suites/40-ocp-routes.sh` (`R02`) | The edge-TLS route returned 503 in 3 of 3 runs, yet answered 200 by hand afterwards. Measured on this router: a new plain route serves after 2 s, an edge route created at the same moment after 5 s. `R02` fired a single request right after `R01` succeeded. | `R02` now waits up to 60 s, as `R01` does, and still requires HTTP 200. It reports how long it waited (3.8 s here). |
| `e2e/config.env.example` | `KEEP_NS=1 ./e2e/run.sh <suite>`, the re-run that `AGENTS.md` §4 tells you to use, never kept anything: `config.env` is sourced after the environment, and its `KEEP_NS=0` won. | `KEEP_NS=${KEEP_NS:-0}`. If you already have a `config.env`, make the same one-line change there. |

The table above comes from the run after these fixes. Before them, `H09` failed on the SCC problem and `R02` failed on the timing.

## Environment

| | |
|---|---|
| OpenShift | 5.0.6 (Kubernetes v1.36.7), RHCOS 10.2, CRI-O 1.36, bare metal |
| Nodes | 2: one control-plane + worker, one worker. MCE 5.0.2 installed (hosted-cluster hub). LVMS default StorageClass |
| Cilium | 1.20.6 from the mirror registry: kube-proxy replacement, VXLAN, cluster-pool IPAM `10.128.0.0/14` (/23 per node), L2 announcements, BGP control plane, Cilium Ingress with external Envoy, Hubble + Relay. Gateway API off |
| Network | air-gapped; the mirror registry already held every test image at the versions the kit pins |
| Test client | RHEL UBI 9 container (bash 5.1, Python 3.9, curl 7.76, openssl 3.5) with `oc` 5.0.6 and cilium-cli v0.20.3 (linux/arm64), on a laptop. It reached the API through an SSH tunnel and the node IPs through a SOCKS proxy (`EXT_SH="env ALL_PROXY=socks5://… bash -c"`) |
| Settings | `REGISTRY` = the mirror, `STS_STORAGE_CLASS=lvms-vg1`, `ROUTER_IP` = the router node, `EXT_TARGET_PORT=5000` (`toFQDNs` target = the mirror registry); L2/BGP/CT_EXTERNAL empty; everything else default |

Suites ran one at a time: preflight → health → churn → sts → services → netpol → routes → gateway → monitoring. Afterwards no test namespaces, Cilium policies, LB pools, BGP objects or node labels were left on the cluster.
