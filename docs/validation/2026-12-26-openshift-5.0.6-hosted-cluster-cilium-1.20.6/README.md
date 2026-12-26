# Validation run: OpenShift 5.0.6 hosted cluster + Cilium 1.20.6 (2026-12-26)

The E2E suite run against **Cilium as the CNI of a HyperShift hosted cluster**: OpenShift 5.0.6 on the Agent platform, disconnected, built with [`../../hosted-clusters.md`](../../hosted-clusters.md). The hub cluster it runs on was validated the same day: [`../2026-12-26-openshift-5.0.6-cilium-1.20.6/`](../2026-12-26-openshift-5.0.6-cilium-1.20.6/).

- [`report.md`](report.md) is the report the kit generated (`./e2e/run.sh report`), rebuilt from the last run of each suite, with lab host names and IPs replaced by placeholders. `perf`, `conformance` and `disruption` come from a second session the same day, after the kit fixes below (see "Second session").
- [`results.tsv`](results.tsv) and [`metrics.tsv`](metrics.tsv) hold the same data in machine-readable form.

## Result

**132 PASS · 3 FAIL · 2 WARN · 8 SKIP** across 14 suites, OpenShift's own network conformance suite and a disruption suite (agent/operator restarts, node drain and reboot) included. No FAIL points at a broken data path:
- `M04`: monitoring was deliberately not installed.
- `X02`/`X03`: two upstream NetworkPolicy tests and OpenShift monitor tests (details below).

| Suite | Result | Notable numbers |
|---|---|---|
| preflight | 17 PASS, 2 SKIP (L2/BGP not configured) | all 4 test images pull from the mirror and run |
| health | 17 PASS, 1 WARN (`H05`, fixed since: see "Second session") | `cilium connectivity test`: **63/63 tests, 474/474 actions OK** (75 internet tests skipped by the offline filter); cluster health 2/2; kube-proxy gone |
| churn | 12 PASS, 1 SKIP (density) | 40-pod burst Ready in 4.2 s (9.6 pods/s), deleted in 4.8 s; scheduled→network-ready p99 2 s; 60/60 Job pods connected on first try; 0 failed requests during rollout |
| sts | 10 PASS, 1 SKIP (`S07`: no StorageClass in the hosted cluster) | DNS name follows a replaced pod 12.5 s after delete; 0 failed requests during rolling update |
| services | 12 PASS | ClusterIP max deviation 10–14 % per client, 12 % aggregated; NodePort on every node; 0 failed requests while backends scale; 100 Services in the BPF LB map |
| netpol | 23 PASS | deny enforced in 4.5 s, allow in 3.9 s; Envoy L7 403s; CCNP; Hubble shows the drops; `toFQDNs` to the mirror registry |
| routes | 4 PASS, 1 WARN (`R04`, expected) | edge-TLS route served 4.0 s after creation; router round-robin 3 % deviation |
| gateway | Cilium Ingress 9 PASS, Gateway API SKIP (not enabled) | path/host routing, TLS termination + http→https redirect, Envoy balancing 10 % deviation, `fromEntities: [ingress]` |
| monitoring | 8 PASS, **1 FAIL** (`M04`, expected) | agent, operator, Hubble and Envoy metrics endpoints serve data |
| lb-l2, lb-bgp | SKIP | no address pool or BGP peers configured; no node labels added |
| perf | 1 PASS | across nodes: pod-to-pod TCP_STREAM **22.7 Gbit/s** (host-to-host 23.5), TCP_RR about 19,000 transactions/s (p50 52 µs), TCP_CRR about 5,700 connections/s (host-to-host 6,900) |
| conformance | 4 PASS, **2 FAIL** (`X02`, `X03`) | `openshift-tests` suite `openshift/network/third-party`: **75 of 77 network tests passed**; see below |
| disruption | **19 PASS** | 0 failed requests out of 1,734 while each node's agent restarted (agent Ready in 14 s); operator back in 5.6 s, new pods joined the Service; drain in 160 s with 1,155/1,155 requests OK; **reboot: node Ready in 197 s, agent 9 s later, `cilium-dbg status` OK, pod CIDR kept**; traffic to and from the node afterwards 20/20 |

### FAILs and WARNs

- **`X03` two upstream NetworkPolicy tests (`[Feature:NetworkPolicy]`, not `[Conformance]`).**
  - *"should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed"* failed in all 3 runs. It is Cilium's documented behaviour: a NetworkPolicy `ipBlock` does not select pod IPs (CIDR rules don't apply between Cilium-managed endpoints; this cluster's `policy-cidr-match-mode: nodes` adds node IPs only). Reproduced by hand: an egress policy that allows `<pod-b-ip>/32`, or the whole pod CIDR, still blocks pod b, on the same node and across nodes. The other `ipBlock` tests pass only because they probe within milliseconds of creating the policy, before it is enforced. Kubernetes describes `ipBlock` as meant for cluster-external IPs. Users should select pods with `podSelector`/`namespaceSelector`.
  - *"should deny ingress access to updated pod"* failed in 1 of 3 runs. After a pod gets the label a deny policy selects, traffic stayed allowed for the test's whole window of about 20 s. Agent log: label seen at 04:09:59.5, no new identity before the pod was deleted 25 s later. Measured by hand afterwards (8 relabels each, agent log): a new label reached the pod's identity in **7.7–22.9 s** here and **15.7–34.3 s** on the standalone hub cluster. About 5.5 s of that is Cilium's `identity-change-grace-period` (by design); the rest is the agent creating the CiliumIdentity (CRD mode, agent-managed). New pods get their identity at creation, so this only affects labels added to running pods. Worth raising with Cilium/Isovalent; no Cilium setting was changed.
- **`X02`** is openshift-tests' own exit code. Besides the two tests above it counts OpenShift monitor tests:
  - `apiserver-incluster-availability` (setup, collection, cleanup) needs a management-cluster kubeconfig (`HYPERSHIFT_MANAGEMENT_CLUSTER_*`), so it always fails on a hosted cluster.
  - the `PodSecurityViolation` alert fired in `openshift-kube-apiserver` during the run. Neither the kit nor Cilium touches that namespace.
- **`M04` ServiceMonitors present.** `monitoring/install.sh` needs a human's approval and was not run, so `M05`–`M09` were not run either. Same as on the hub.
- **`H05` cluster networkType = `Other`.** A HostedCluster has no `Cilium` network type, so a hosted cluster always reports `Other`. The check now accepts `Other` when the control plane is external (hosted) and the Cilium DaemonSet runs; the re-check passed.
- **`R04`** is the documented Cilium behaviour (`AGENTS.md` §5): the OpenShift "allow from openshift-ingress" policy doesn't match the host-network router; the `R05` Cilium policy does (30/30).

### OpenShift conformance (`X00`–`X03`)

- `openshift-tests` 5.0.0 from the release's `tests` image, run in a pod on the cluster. The suite has 77 `[sig-network]` tests: DNS, Services (session affinity, NodePort, type changes), EndpointSlices, NetworkPolicy, HostPort, Proxy, pod-to-pod and node-to-pod networking. Each run took 12–16 min.
- The JUnit files hold about 1,960 entries in all, because openshift-tests adds its monitor and invariant tests.
- Test images: the 10 the suite uses, about 235 MB, mirrored into a separate repository of the lab registry. The first run failed one test because `openshift-tests images` leaves out `pause:3.10.2`; the suite now adds such images to its mirror list.
- Three runs:

  | Run | Network tests passed | Failed |
  |---|---|---|
  | 1 | 75 / 77 | the missing pause image, the `ipBlock` test |
  | 2 | 76 / 77 | the `ipBlock` test |
  | 3 (published) | 75 / 77 | the `ipBlock` test, the updated-pod test |
- The runner pod needed three workarounds on this disconnected hosted cluster; the suite applies them and lists them as `X01` INFO:
  1. openshift-tests reads the release payload without the cluster's IDMS, so it gets the mirrored payload and mirror-rewritten image references.
  2. It trusts the cluster's extra registry CA.
  3. OpenShift's `ovn-kubernetes-tests-ext` panics on a cluster without OVN-Kubernetes node annotations, so it is replaced by an empty extension.

  All three are test-tooling issues, not Cilium ones.

### What is specific to a hosted cluster

- The agents reach the API through HyperShift's `kube-apiserver-proxy` on every worker (`172.20.0.1:6443`, set as `k8sServiceHost`). Health checks, cluster health and the full connectivity test pass through it.
- The routers run with host networking on the workers; route checks behave as on the hub.
- No StorageClass by default, so the PVC-backed StatefulSet test SKIPs.
- `H09` passed here, while on the hub it failed only on `check-log-errors` flagging install-time logs: the hosted cluster's Cilium was applied after the control plane was up.

### Reading the timings

The test client reached the cluster through SSH tunnels over a VPN (about 1 s per API call), which inflates every timing that includes API round trips from the client: `V08` (100 Services reachable after 111 s) is mostly the client creating them, and `N02`/`N03` include applying the policy and polling through `oc exec`. Pod-side numbers (scheduled→network-ready, load-balancing spread, zero-failure windows) are measured inside the cluster.

### Second session (same day): kit fixes re-checked, new suites

After the fixes below, `preflight`, `health` (without the 40-minute connectivity test, which had passed 63/63), `gateway` and `perf` were run again:
- 0 FAIL in any of them; `H05` now PASSes ("Other (hosted cluster, Cilium DaemonSet running)").
- `G00` names the real reason (Cilium's Gateway API controller is off).
- `perf` completed.

Then the new `conformance` and `disruption` suites ran (`ALLOW_DISRUPTIVE=1 DISRUPT_REBOOT=1`). Before rebooting, the workers' journals showed they had already rebooted cleanly from disk once (the first-boot reboot). Afterwards both nodes were Ready and schedulable, every ClusterOperator was Available, and the rebooted node's agent and Envoy had one restart each. The table above includes these suites.

## Kit bugs found and fixed

| Where | Symptom | Fix |
|---|---|---|
| `e2e/suites/80-perf.sh` (`F01`) | perf pods refused by the SCC admission; a namespace left without the e2e label if the run was interrupted; `KEEP_NS=1` ignored | The CLI's namespace gets its labels through `--namespace-labels` (privileged PSA, e2e label); the SCC grant is a labelled ClusterRoleBinding to the namespace's service-account group, which survives the CLI recreating the namespace. `KEEP_NS=1` keeps both; `run.sh teardown` removes both. |
| `e2e/suites/10-health.sh` (`H05`) | WARN on every hosted cluster | accepts `Other` on a hosted control plane with Cilium running |
| `e2e/suites/70-ingress-gateway.sh` (`G00`) | the SKIP blamed the CRD versions even when Cilium's Gateway API was simply off | names the real reason (`enable-gateway-api` off, or the operator's CRD check) |
| `e2e/suites/85-conformance.sh` (new) | first run: the suite read the dry-run result while the pod was still retrying; X02 counted JUnit files of an earlier run with the same `RUN_ID`; the mirror list missed `pause:3.10.2` | result written once after all attempts; JUnit directory cleared per run; missing `registry.k8s.io` images added to the list |
| `e2e/config.env.example` (`EXT_SH`) | with `socks5h://` the proxy resolves names, curl ignores `--resolve`, and the Ingress tests fail (seen on the first gateway run) | documents that the client must resolve names itself (`socks5://`) |

## Environment

| | |
|---|---|
| OpenShift | 5.0.6 hosted cluster (Kubernetes v1.36.7), HyperShift on MCE 5.0.2, Agent platform; control plane on the hub |
| Nodes | 2 bare-metal workers, RHCOS on local disks |
| Cilium | 1.20.6 from the mirror registry, applied with `deploy/day2-apply-cilium.sh` and `examples/hosted-cluster-values.yaml`: kube-proxy replacement, VXLAN, cluster-pool IPAM `10.132.0.0/14` (/23 per node), `k8sServiceHost` = the kube-apiserver-proxy, L2 announcements and BGP enabled (not exercised), Cilium Ingress, Hubble + Relay. Gateway API off |
| Test client | RHEL UBI 9 container with `oc` 5.0.6 and cilium-cli v0.20.3 (linux/arm64), on a laptop, through SSH tunnels and a SOCKS proxy |
| Settings | `REGISTRY` = the mirror, `ROUTER_IP` = a worker, `EXT_SH` through the SOCKS proxy; L2/BGP/CT_EXTERNAL/STS_STORAGE_CLASS empty; second session: `CONFORMANCE_IMAGE` (the bastion container couldn't query the registry), `CONFORMANCE_IMAGE_REPO`, `ALLOW_DISRUPTIVE=1`, `DISRUPT_REBOOT=1`; everything else default |

Suites ran one at a time; between the sessions and afterwards no test namespaces, ClusterRoleBindings, Cilium policies, LB pools or node labels were left on the cluster. The first gateway run used a proxy that resolved names itself (`socks5h://`), which broke the Ingress tests; the table counts the re-run with `socks5://`.
