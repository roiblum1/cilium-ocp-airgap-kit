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

### 5b. Connection tracking: `conntrack` (T00–T05)
`CONNTRACK_PODS_PER_NODE` × nodes pods (default 25) each open `CONNTRACK_CONNS_PER_POD` (default 20) TCP connections to the pods after them in a list that alternates between the nodes. Every connection carries a line of data every 3 s, which the server echoes. A broken connection is not reopened.

| What | How / pass criteria |
|---|---|
| Established (`T01`) | Read from `/proc/net/tcp` in every pod: exactly 20 established connections each, and data comes back on all of them |
| Tracked (`T02`) | Every one of these connections (IP and port on both ends) is in `cilium-dbg bpf ct list global` as `OUT` on the client's node and as `IN` on the server's node, and not marked closing |
| Kept (`T03`) | After `CONNTRACK_HOLD_SECONDS` (default 120) the same connections, with the same ports, are still established and carried new data |
| Agent restart (`T04`, `ALLOW_DISRUPTIVE=1`) | Same as `T03` and `T02` after deleting one node's Cilium agent pod |
| Table size (`T05`) | INFO: TCP entries and capacity per node |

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

### 7. OpenShift Routes: `routes` (R01–R14)
| What | How / pass criteria |
|---|---|
| HTTP + edge-TLS Routes | Through the default IngressController from the external client |
| Router balancing | roundrobin over 3 backends |
| Edge: plain HTTP (`R06`) | `Redirect` → 302 to https; `Allow` → 200 on both; `None` → https 200, http 503 |
| Edge with its own certificate (`R07`) | The client accepts only the Route's certificate and gets 200 |
| Passthrough (`R08`) | The client accepts only the certificate that the pod itself serves, and gets 200 |
| Re-encrypt (`R09`) | 200 with the right `destinationCACertificate`; 503 with a wrong one |
| Paths, weights (`R10`, `R11`) | `/` and `/alt` of one host reach different Services; an 80/20 split over 100 requests within ±10 points |
| Sticky sessions (`R12`) | With the router's cookie 20 requests reach 1 pod, without it more than 1 |
| IP allow-list (`R13`) | A listed client gets 200; an unlisted one has its connection closed (a timeout doesn't count) |
| Client address (`R14`) | INFO: the `X-Forwarded-For` header the pod receives |
| Router + NetworkPolicy (`R04`, `R05`) | The OpenShift-documented "allow from openshift-ingress" policy. **Expected WARN with Cilium**: the host-network router is identity `host`/`remote-node`. R05 proves `fromEntities: [host, remote-node]` works |

`R04` and `R05` send their requests from a pod, always with a 3 s limit. When a policy blocks the router from a pod, HAProxy waits 5 s and then tries another pod, so a client with more patience never sees the problem.

### 7b. Packet capture: `capture` (K01–K06)
`tcpdump` through `oc debug node/<node>` while a client pod sends 10 requests to a pod on its own node, to a pod on another node, and to a Service. `CAPTURE_IMAGE` replaces OpenShift's debug image.

| What | How / pass criteria |
|---|---|
| tcpdump available (`K01`) | `tcpdump --version` runs in the debug pod of every node; INFO: whether the host itself has it (RHCOS doesn't) |
| Pod traffic (`K02`, `K03`) | Every connection's SYN and SYN-ACK are in the capture: across nodes on both nodes, and between two pods of one node |
| Tunnel (`K04`) | The client's packets to the server are readable inside VXLAN (`-T vxlan`). SKIP without VXLAN |
| Service IP (`K05`) | INFO: whether the ClusterIP shows up in a capture |
| pcap file (`K06`) | A capture written to the bastion is a valid pcap with packets between the two pods |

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

On OpenShift 4.22 with open-source Cilium 1.20, `G00` is **SKIP by design**: its Gateway API controller cannot run there (see `AGENTS.md` §5, item 1). Isovalent 1.19 does run on 4.22's CRDs, so there `G01`–`G07` are expected to run once `GatewayAPI` is approved (item 15). The same G-tests can target OpenShift's own Gateway implementation with `GATEWAY_CLASS=<name>`.

### 11. Performance (optional): `perf` (F01–F04)
`cilium connectivity perf`: netperf TCP_RR, TCP_CRR and TCP_STREAM (single and multi-stream), pod-to-pod and host-to-host, same node and across nodes. JSON results in artifacts; the mean of the samples for every combination in the metrics. `F02` and `F03` PASS when all pod-to-pod numbers for the same node and across nodes were measured, and show them. `F04` (INFO) compares pods with the node's own network. There is no speed threshold.

#### Why one stream is slower on the same node

On both validated clusters, one TCP stream between two pods on the **same** node got 10–11 Gbit/s, and 19–23 Gbit/s between two nodes. Several streams, requests per second, new connections and latency are all better on the same node. So this only affects one very large transfer over one connection.

**Very likely cause: one CPU core does two jobs.** For traffic that stays on the node, the sender's core sends the data and also does most of the receive work for the other pod, including Cilium's eBPF programs. When that core is full, the stream can't go faster. Between two nodes, the other server does the receive work and the network cards help, so the limit is the 25 Gbit/s card.

**Status: reproduced in a VM on 2026-12-27, not verified on the OpenShift nodes yet.** The VM had 6 arm64 CPUs, kernel 7.2.5, one Kubernetes node and Cilium 1.20.6 with this kit's datapath settings (VXLAN, kube-proxy replacement, legacy host routing, Hubble). Client on CPU 2, server on CPU 3, one stream, average of 3 to 6 runs:

| One stream | Gbit/s | With the receive work moved to a third CPU (RPS) |
|---|---|---|
| Loopback, no pods | 33 (MTU 1500), 38–41 (MTU 65536) | not measured |
| veth pair, no Cilium | 33 | **55** |
| Cilium, kit settings | 18.5 | **24.9** |
| Cilium, Hubble off | 21.2 | 24.9 |
| Cilium, `bpf.masquerade=true` (eBPF host routing) | 19.9 | 20.4 (packets skip the queue that RPS uses) |
| Cilium, netkit and eBPF host routing | 21.0 | **33.2** |

- With the kit settings the sender's CPU was at 99 %, and more than half of that was network receive work (softirq). Moving this work to another CPU gave about 35 % more speed.
- eBPF host routing, netkit or switching Hubble off gain only 1–3 Gbit/s on their own, and the runs differ by about that much anyway. **We don't recommend changing Cilium for this.**
- Published research agrees on the main point: one core handles about 42 Gbit/s at best, and about 20 % less when the work runs on the wrong CPU socket ([Understanding Host Network Stack Overheads, SIGCOMM 2021](https://cs.cornell.edu/~ragarwal/pubs/network-stack.pdf)).

Still open:
- The same test on the OpenShift nodes. They have far more CPUs and may have several sockets, which can add to the slowdown.
- Four streams reached only 28–30 Gbit/s in the VM, so it does not show the 4 times gain that we measured on both clusters.

If you measure this by hand: `iperf3` 3.9 sometimes hangs for 10 seconds at the end and then reports a "received" speed that is far too low. Use the "sent" value, or compare with the interface counters.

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

### 14. Refill a drained node (optional, `ALLOW_DISRUPTIVE=1`): `refill` (U00–U08)
Fills a node up to `REFILL_PODS_PER_NODE` pods in total (default 500, counting what already runs there), drains it, and uncordons it. The test pods are pinned to the node, so they wait as Pending and then all start at once.

| ID | What | Pass criteria |
|---|---|---|
| U01 | Can the node hold that many pods? | maxPods and the free pod IPs allow it. Otherwise WARN, and the test runs with as many pods as fit |
| U02 | Fill the node | All test pods Ready within `REFILL_TIMEOUT` |
| U03 | `oc adm drain` | Drain completes (no `--force`), no test pod left on the node, all their IPs released within 90 s |
| U04 | `oc adm uncordon` | All test pods Ready again on the node within `REFILL_TIMEOUT`. Metrics: time, pods/s, scheduled→network-ready percentiles |
| U05 | Network of every pod | Called from another node, every pod answers and has its own IP. PASS if every pod's first request (DNS + Service) worked, WARN if some had to retry |
| U06 | Traffic between the other nodes, from the drain until the end | As D01 |
| U07 | Cilium and Multus | No Cilium container and no Multus container restarted. When Multus did, the detail says whether it ran out of threads. INFO: pod IPs in use |
| U08 | Clean-up | Every test pod's IP released within 90 s after scaling to 0. If not, FAIL, and the suite waits up to 16 min to tell late (INFO) from never (a second FAIL) |

The suite uncordons the node on exit. It needs a human's approval (`AGENTS.md` rule 2).

#### 500 pods per node
OpenShift allows 250 pods per node by default. For 500, look at three settings:

| Setting | What 500 pods need | When you can change it |
|---|---|---|
| **maxPods** | 500 or more, in a `KubeletConfig` for the worker pool. On a hosted cluster the `KubeletConfig` goes into a ConfigMap listed in the NodePool's `spec.config` | Any time, but it restarts the nodes |
| **Pod IPs per node** | This kit uses `/23` (`clusterPoolIPv4MaskSize: 23` and OpenShift's `hostPrefix: 23`): **510 IPs** per node, a few of them used by Cilium itself. On paper that is enough for 500 pods. In our test it was not: 219 pods used up all 510 for a while (see below). Use `/22` (1,022 IPs) or larger | **Only at installation.** Cilium does not support changing the mask size later |

| **`podPidsLimit`** | More than the default 4,096, in the same `KubeletConfig`. It limits the processes and threads of every pod, **including Multus**, which runs one network plugin process for each pod that starts or stops. We have not tested a higher value yet | Any time, but it restarts the nodes |

**What we measured (2026-12-27, bare-metal node with 80 CPUs, `/23`, default limits).** 219 test pods started at the same moment:
- Multus reached the 4,096 limit and crashed (`failed to create new OS thread`), 5 times in the whole test: twice while the node filled, twice after the uncordon and once when all pods were deleted.
- Every pod still came up with a working network (219 of 219), but it took 209 s. A burst of 40 pods needs about 4 s on the same nodes.
- A crash in the middle of a pod start leaves the pod's IP reserved for 10 minutes. The retry takes another IP, so the node ran out: 510 of 510 in use, and pods had to wait for a free one.
- A crash in the middle of a pod deletion means that Cilium is never told. Its own clean-up removed all 219 leftovers after 8 minutes.
- Cilium also limits how fast it sets up new pods (its API rate limiter for `endpoint-create`, which adjusts itself). When we looked, our four nodes allowed a first burst of 13 to 24 pods and then 3 to 6 per second. On the drained node it refused 144 requests, which were tried again later. So even without the Multus crash, expect 500 pods on one node to take minutes. To see the limiter: `cilium-dbg metrics list -p api_limiter`.
- Traffic between other nodes was not affected: 2,598 of 2,598 requests OK.

With 101 test pods on the same node nothing of this happened: all were back in 16 s and Multus was never refused a thread. So on this hardware the limit lies between 101 and 219 pods starting at the same moment.

A Go program starts more threads on a machine with more CPUs, so smaller nodes should reach the limit later. Run `refill` on your own hardware, and repeat it after changing any of these settings.

So decide the number of pods per node before you install. A larger range per node also means fewer nodes: a `/14` cluster network holds 512 nodes with `/23` and 256 with `/22`.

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

**C. UPI cluster: OpenShift 5.0.6 with Cilium 1.20.6 (2 bare-metal nodes, air-gapped lab), 2026-12-26 and 2026-12-27.** This was the first run with Cilium as the CNI of a real OpenShift cluster. `lb-l2` and `lb-bgp` were left out because they label nodes; `refill`, `disruption` and `conformance` ran on the hosted cluster only. Details, the generated report and the kit bugs it exposed: [`validation/upi/`](validation/upi/README.md).

| Suite | Result |
|---|---|
| preflight | 17 PASS, 2 SKIP (L2/BGP not configured); all test images pull from the mirror |
| health | 17 PASS, 1 FAIL: `cilium connectivity test` **62/63 tests, 471/473 actions OK**. The failure is `check-log-errors` flagging logs from the cluster installation (`AGENTS.md` §5.8) |
| churn, sts, services, netpol | **58/58 PASS**, PVC-backed StatefulSet included: 40-pod burst Ready in 4.7 s on the first day and 12.6 s on the second, zero failed requests in every rollout/scale test, L7 and CCNP policies enforced |
| conntrack | 4 PASS, `T04` SKIP: 1,000 of 1,000 connections established, tracked on both nodes and still open after 2 min |
| routes | 15 PASS, `R04` WARN (expected on Cilium) |
| capture | 7 PASS |
| gateway | Cilium Ingress 9/9 PASS; Gateway API not enabled (SKIP) |
| monitoring | M01–M03 PASS (all four metrics endpoints serve data), `M04` FAIL because `monitoring/install.sh` was not run |
| perf | 3 PASS. One stream: 10.1 Gbit/s on the same node, 19.4 across nodes |

Kit bugs found by this run and fixed: `H09` on OpenShift needs the privileged SCC in `cilium-test-ccnp1/2` as well (cilium-cli v0.20); `R02` must wait for the edge route like `R01` does; `KEEP_NS=1 ./e2e/run.sh <suite>` was overridden by `config.env`.

**C2. Hosted cluster: OpenShift 5.0.6 (HyperShift, Agent platform, 2 bare-metal workers) with Cilium 1.20.6, 2026-12-26 and 2026-12-27.** It runs on the cluster from C. Details: [`validation/hosted-cluster/`](validation/hosted-cluster/README.md).

| Suite | Result |
|---|---|
| preflight, health | 34 PASS, 2 SKIP, `H05` WARN (`networkType: Other` on a hosted cluster; the check now accepts it, re-check PASS). `cilium connectivity test` **63/63 tests, 474/474 actions OK**, through HyperShift's kube-apiserver-proxy |
| churn, sts, services, netpol | **57 PASS**, `S07` SKIP (no StorageClass): 40-pod burst Ready in 4.2 s, scheduled→network-ready p99 2 s, zero failed requests in every rollout/scale test |
| conntrack | 6 PASS: 1,000 of 1,000 connections still open after 2 min, and after a Cilium agent restart (`T04`) |
| routes, gateway | 24 PASS, `R04` WARN (expected), Gateway API SKIP (not enabled) |
| capture | 7 PASS |
| monitoring | M01–M03 PASS, `M04` FAIL (`monitoring/install.sh` not run) |
| perf | 3 PASS. One stream: 11.1 Gbit/s on the same node, 22.7 across nodes. The very first run failed on a kit bug (cilium-cli recreates its namespace without the privileged SCC/PSA), fixed since |
| conformance | `openshift-tests` `openshift/network/third-party`: **75–76 of 77 network tests pass** (3 runs). Always failing: the `ipBlock` overlap test (Cilium doesn't apply `ipBlock` to pod IPs, `AGENTS.md` §5 item 10). Once in 3 runs: "deny ingress access to updated pod" (a relabeled pod took longer than the test's 20 s to get its new identity; measured 8–23 s here, 16–34 s on the UPI cluster) |
| disruption | With a reboot: **18 PASS**, `D06` SKIP: 0 failed requests during agent restarts (1,734 requests) and a node drain (1,155); operator restart; node reboot back Ready in 197 s with Cilium OK and the pod CIDR kept. Re-run without a reboot after its shared code moved: 14 PASS, 0 failed requests |
| refill | 219 test pods (250 on the node): the drain, the refill and the network of all pods PASS; `U03` and `U08` FAIL (IPs released late, because Multus crashed, see [500 pods per node](#500-pods-per-node)). `U07` reported a Cilium restart that did not happen: a bug in the check, fixed since. The fixed suite then ran with 101 test pods (130 on the node): **11 PASS**, all back in 16 s, IPs released in under 6 s, no Multus crash |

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
- `conformance`, `disruption` and `refill` on a UPI (non-hosted) OpenShift cluster, and `conformance` with the broader `openshift/conformance/parallel` suite

## Not covered: known gaps
- IPv6 / dual-stack, transparent encryption (WireGuard/IPsec), Egress Gateway, ClusterMesh, BGP pod-CIDR advertisement (native routing), Bandwidth Manager, host firewall: not enabled in this kit.
- Multus secondary networks (macvlan/SR-IOV) next to Cilium.
- How fast policy follows a label added to a running pod. No suite measures it; conformance on OpenShift 5.0.6 + Cilium 1.20.6 showed 8–34 s from the label to the new identity ([`validation/hosted-cluster/`](validation/hosted-cluster/README.md)).
- Why one stream is slower between two pods on the same node: explained and reproduced in a VM, not verified on OpenShift nodes (see [above](#why-one-stream-is-slower-on-the-same-node)).
- 500 pods on one node have not been run yet: both validated clusters allow 250, and with 250 Multus already ran out of threads (see [500 pods per node](#500-pods-per-node)).
- OpenShift upgrades, MachineConfig rollouts and Cilium upgrades with traffic running are not driven by the kit: `disruption` `D06` only watches while a human runs them. Node drain and reboot are covered by `D03`/`D04`.
- Scale beyond the lab and long soaks (hours). Turn up `CHURN_*`, `DENSITY_PODS_PER_NODE`, `SVC_COUNT`, `CHURN_CYCLES`, `CONNTRACK_*` to stretch it.
- GRPCRoute, TLSRoute, TCPRoute/UDPRoute, BackendTLSPolicy; Hubble UI.
- Real Cisco ACI. BGP was validated against an FRR router with dynamic neighbors and ECMP. The leaf side is described in `aci-bgp-and-l2.md` and checked on the real fabric by `lb-bgp` (plus `BGP_PEER_SHOW`).
