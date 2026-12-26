# Validation run: OpenShift 5.0.6 hosted cluster + Cilium 1.20.6 (2026-12-26)

The E2E suite run against **Cilium as the CNI of a HyperShift hosted cluster**: OpenShift 5.0.6 on the Agent platform, disconnected, built with [`../../hosted-clusters.md`](../../hosted-clusters.md). The hub cluster it runs on was validated the same day: [`../2026-12-26-openshift-5.0.6-cilium-1.20.6/`](../2026-12-26-openshift-5.0.6-cilium-1.20.6/).

- [`report.md`](report.md) is the report the kit generated (`./e2e/run.sh report`), rebuilt from the last run of each suite, with lab host names and IPs replaced by placeholders.
- [`results.tsv`](results.tsv) and [`metrics.tsv`](metrics.tsv) hold the same data in machine-readable form.

## Result

**112 PASS · 2 FAIL · 2 WARN · 7 SKIP** across 12 suites. Neither FAIL points at Cilium: one is a bug in the suite's `perf` setup on OpenShift, the other is monitoring that was deliberately not installed. No Cilium pod restarted during the run.

| Suite | Result | Notable numbers |
|---|---|---|
| preflight | 17 PASS, 2 SKIP (L2/BGP not configured) | all 4 test images pull from the mirror and run |
| health | 17 PASS, 1 WARN (`H05`, see below) | `cilium connectivity test`: **63/63 tests, 474/474 actions OK** (75 internet tests skipped by the offline filter); cluster health 2/2; kube-proxy gone |
| churn | 12 PASS, 1 SKIP (density) | 40-pod burst Ready in 4.2 s (9.6 pods/s), deleted in 4.8 s; scheduled→network-ready p99 2 s; 60/60 Job pods connected on first try; 0 failed requests during rollout |
| sts | 10 PASS, 1 SKIP (`S07`: no StorageClass in the hosted cluster) | DNS name follows a replaced pod 12.5 s after delete; 0 failed requests during rolling update |
| services | 12 PASS | ClusterIP max deviation 10–14 % per client, 12 % aggregated; NodePort on every node; 0 failed requests while backends scale; 100 Services in the BPF LB map |
| netpol | 23 PASS | deny enforced in 4.5 s, allow in 3.9 s; Envoy L7 403s; CCNP; Hubble shows the drops; `toFQDNs` to the mirror registry |
| routes | 4 PASS, 1 WARN (`R04`, expected) | edge-TLS route served 4.0 s after creation; router round-robin 3 % deviation |
| gateway | Cilium Ingress 9 PASS, Gateway API SKIP (not enabled) | path/host routing, TLS termination + http→https redirect, Envoy balancing 10 % deviation, `fromEntities: [ingress]` |
| monitoring | 8 PASS, **1 FAIL** (`M04`, expected) | agent, operator, Hubble and Envoy metrics endpoints serve data |
| lb-l2, lb-bgp | SKIP | no address pool or BGP peers configured; no node labels added |
| perf | **1 FAIL** (`F01`, kit bug, see below) | no numbers |

### FAILs and WARNs

- **`F01` `cilium connectivity perf`: kit bug.** cilium-cli v0.20.3 deletes the test namespace the suite had prepared (privileged PSA label, privileged SCC RoleBinding) and creates its own without them, so OpenShift refused every perf pod (`NET_RAW`, `hostNetwork`). Same result on a second run. This would happen on any OpenShift cluster; `perf` had never run on one before. Fixed in the same commit as this page (see below); the fix has not been re-run yet.
- **`M04` ServiceMonitors present.** `monitoring/install.sh` needs a human's approval and was not run, so `M05`–`M09` were not run either. Same as on the hub.
- **`H05` cluster networkType = `Other`.** A HostedCluster has no `Cilium` network type, so a hosted cluster always reports `Other`. The check now accepts `Other` when the control plane is external (hosted) and the Cilium DaemonSet runs.
- **`R04`** is the documented Cilium behaviour (`AGENTS.md` §5): the OpenShift "allow from openshift-ingress" policy doesn't match the host-network router; the `R05` Cilium policy does (30/30).

### What is specific to a hosted cluster

- The agents reach the API through HyperShift's `kube-apiserver-proxy` on every worker (`172.20.0.1:6443`, set as `k8sServiceHost`). Health checks, cluster health and the full connectivity test pass through it.
- The routers run with host networking on the workers; route checks behave as on the hub.
- No StorageClass by default, so the PVC-backed StatefulSet test SKIPs.
- `H09` passed here, while on the hub it failed only on `check-log-errors` flagging install-time logs: the hosted cluster's Cilium was applied after the control plane was up.

### Reading the timings

The test client reached the cluster through SSH tunnels over a VPN (about 1 s per API call), which inflates every timing that includes API round trips from the client: `V08` (100 Services reachable after 111 s) is mostly the client creating them, and `N02`/`N03` include applying the policy and polling through `oc exec`. Pod-side numbers (scheduled→network-ready, load-balancing spread, zero-failure windows) are measured inside the cluster.

## Kit bugs found and fixed

| Where | Symptom | Fix |
|---|---|---|
| `e2e/suites/80-perf.sh` (`F01`) | perf pods refused by the SCC admission; a namespace left without the e2e label if the run was interrupted; `KEEP_NS=1` ignored | The CLI's namespace gets its labels through `--namespace-labels` (privileged PSA, e2e label); the SCC grant is a labelled ClusterRoleBinding to the namespace's service-account group, which survives the CLI recreating the namespace. `KEEP_NS=1` keeps both; `run.sh teardown` removes both. |
| `e2e/suites/10-health.sh` (`H05`) | WARN on every hosted cluster | accepts `Other` on a hosted control plane with Cilium running |
| `e2e/suites/70-ingress-gateway.sh` (`G00`) | the SKIP blamed the CRD versions even when Cilium's Gateway API was simply off | names the real reason (`enable-gateway-api` off, or the operator's CRD check) |
| `e2e/config.env.example` (`EXT_SH`) | with `socks5h://` the proxy resolves names, curl ignores `--resolve`, and the Ingress tests fail (seen on the first gateway run) | documents that the client must resolve names itself (`socks5://`) |

## Environment

| | |
|---|---|
| OpenShift | 5.0.6 hosted cluster (Kubernetes v1.36.7), HyperShift on MCE 5.0.2, Agent platform; control plane on the hub |
| Nodes | 2 bare-metal workers, RHCOS on local disks |
| Cilium | 1.20.6 from the mirror registry, applied with `deploy/day2-apply-cilium.sh` and `examples/hosted-cluster-values.yaml`: kube-proxy replacement, VXLAN, cluster-pool IPAM `10.132.0.0/14` (/23 per node), `k8sServiceHost` = the kube-apiserver-proxy, L2 announcements and BGP enabled (not exercised), Cilium Ingress, Hubble + Relay. Gateway API off |
| Test client | RHEL UBI 9 container with `oc` 5.0.6 and cilium-cli v0.20.3 (linux/arm64), on a laptop, through SSH tunnels and a SOCKS proxy |
| Settings | `REGISTRY` = the mirror, `ROUTER_IP` = a worker, `EXT_SH` through the SOCKS proxy; L2/BGP/CT_EXTERNAL/STS_STORAGE_CLASS empty; everything else default |

Suites ran one at a time. The first gateway run used a proxy that resolved names itself (`socks5h://`), which broke the Ingress tests; the table counts the re-run with `socks5://`. Afterwards no test namespaces, Cilium policies, LB pools or node labels were left on the cluster.
