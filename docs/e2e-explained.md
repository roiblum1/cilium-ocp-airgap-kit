# The E2E tests: what we check, how, why, and what the results mean

This page explains the end-to-end (E2E) tests in `e2e/`. Every suite has a short explanation in plain language. The exact pass criteria are in the fold-out below it, for when you need the details.

- To **run** the tests, follow [`../AGENTS.md`](../AGENTS.md).
- For the **results** on real clusters, see [UPI cluster](validation/upi/README.md) and [hosted cluster](validation/hosted-cluster/README.md).
- To look up a **check ID** such as `N06`, see [`e2e-checks.md`](e2e-checks.md).

The same tests cover open-source **Cilium 1.20.x on OpenShift 4.22 and 5.0** and **Isovalent Networking for Kubernetes 1.19** (`isovalent/`). They read what the cluster runs and adapt to it; `P10` reports which one it is.

## The idea in one minute

Cilium is the cluster's network. It gives every pod its IP, carries traffic between nodes, does the load balancing that kube-proxy used to do, and enforces network policy. If it is wrong, everything on the cluster is wrong.

`cilium status` saying "OK" only tells you that Cilium is running. It doesn't tell you that an application works. So these tests do what real applications do: they create pods, Services, policies and Routes, send real traffic, and check what arrives.

They answer four questions:

1. **Does it work?** Can pods, Services, DNS, Routes and LoadBalancers reach each other?
2. **Does it block?** Is traffic that a policy forbids really stopped?
3. **Does it keep working during change?** Do rollouts, scaling, restarts and node drains lose requests?
4. **Does it clean up and keep up?** Are IPs released, and can it handle many pods, Services and open connections at once?

## How every test works

```
 outside client (bastion) ──► NodePort, LoadBalancer IP, Route, Ingress ──┐
                                                                          ├──► Cilium ──► echo pods
 client pods (inside)     ──► ClusterIP, DNS name, pod IP ────────────────┘
```

Each suite follows the same steps:

1. **Create** its own namespace (`cil-e2e-...`) with small test pods.
2. **Send traffic** with `curl`, from pods inside the cluster or from a client outside it.
3. **Measure** what happened.
4. **Record** a result for every check.
5. **Delete** the namespace.

Three simple tools do most of the work:

| Tool | How it works | What it tells us |
|---|---|---|
| **Echo pods** | A web server that answers with its own pod name and the client IP it saw | Exactly which pod got each request, so we can check load balancing and source IPs |
| **Counting requests** | Up to 300 requests, each on a new connection, then we count the answers per pod | Whether traffic is spread fairly and whether any request failed |
| **Traffic during change** | One request about every 0.2 s while we restart, scale or drain something | How many requests users would have lost, and for how long |

**What the results mean**

| Result | Meaning |
|---|---|
| PASS | We saw the correct behaviour. |
| FAIL | The behaviour is wrong, or the test could not be set up. A test that can't run never counts as a pass. |
| WARN | It works, but look at it. Some WARNs are known Cilium behaviour. |
| SKIP | Not configured here, for example no BGP peers. **A skipped check has not been tested.** |
| INFO | A measured fact, not a verdict. |

<details>
<summary><b>Rules every suite follows</b></summary>

- Only the images from `mirror/imageset-cilium.yaml`: echo server (HTTP 8080 / gRPC 7070 / TCP 9090; it reports pod name, client IP, URL and headers), alpine-curl, busybox, network-perf.
- Pods pass OpenShift `restricted-v2` and upstream "restricted" PSA. The exceptions are the host-network client and the connectivity/perf namespaces, which get explicit SCC bindings.
- A check that cannot run its setup reports **FAIL** ("test setup broken, result unknown"), never PASS.
- Balancing checks open a **new TCP connection per request** (one `curl` each), so they measure Cilium's per-connection backend selection.
- "Traffic during …" checks send a request every 0.2 s (2 s timeout) for `LOAD_SECONDS` and count non-2xx/3xx answers.

</details>

## The suites at a glance

| Suite | The question it answers | Included in `all`? |
|---|---|---|
| [`preflight`](#preflight-are-we-ready-to-test-p) | Are we ready to test? | yes |
| [`health`](#health-is-cilium-itself-healthy-h) | Is Cilium itself healthy? | yes |
| [`monitoring`](#monitoring-can-we-see-what-cilium-is-doing-m) | Can we see what Cilium is doing? | yes |
| [`churn`](#churn-can-it-handle-many-pods-starting-and-stopping-c) | Can it handle many pods starting and stopping? | yes |
| [`sts`](#sts-do-databases-and-other-stateful-apps-work-s) | Do databases and other stateful apps work? | yes |
| [`services`](#services-does-load-balancing-inside-the-cluster-work-v) | Does load balancing inside the cluster work? | yes |
| [`conntrack`](#conntrack-do-open-connections-stay-open-t) | Do open connections stay open? | yes |
| [`netpol`](#netpol-do-network-policies-really-block-n) | Do network policies really block? | yes |
| [`routes`](#routes-do-openshift-routes-work-r) | Do OpenShift Routes work? | yes |
| [`capture`](#capture-can-we-debug-with-tcpdump-k) | Can we debug with tcpdump? | yes |
| [`lb-l2`](#lb-l2-do-loadbalancer-ips-work-without-bgp-l) | Do LoadBalancer IPs work without BGP? | yes, needs free IPs |
| [`lb-bgp`](#lb-bgp-do-loadbalancer-ips-work-with-bgp-b) | Do LoadBalancer IPs work with BGP? | yes, needs BGP peers |
| [`gateway`](#gateway-does-http-routing-through-envoy-work-i-g) | Does HTTP routing through Envoy work? | yes |
| [`perf`](#perf-how-fast-is-the-network-f) | How fast is the network? | no, it loads the nodes |
| [`conformance`](#conformance-does-openshifts-own-test-suite-agree-x) | Does OpenShift's own test suite agree? | no, ask first |
| [`disruption`](#disruption-do-users-notice-when-something-restarts-d) | Do users notice when something restarts? | no, ask first |
| [`refill`](#refill-can-a-full-node-come-back-u) | Can a full node come back after a drain? | no, ask first |

The letter in each heading below is the prefix of that suite's check IDs.

## Which suites should I run, and when?

| Situation | Run |
|---|---|
| New cluster | `preflight` and `health` first. If they pass, all the other suites marked "yes" above |
| After a Cilium or OpenShift upgrade | `health`, `services`, `netpol`, `routes` |
| After a firewall or switch change | `health`, `lb-l2`, `lb-bgp` |
| Before moving applications from OVN-Kubernetes | `netpol`, `routes`, `conformance` |
| Before you raise the number of pods per node | `refill`, `churn` |
| Before production | everything, including `perf`, `conformance`, `disruption` and `refill` |

`conformance`, `disruption` and `refill` always need a person's approval first.

## preflight: are we ready to test? (P)

**What:** the tools, the access, the settings and the test images.

**Why:** in an air-gapped cluster, a missing image looks just like a broken network: the pod never starts. We rule that out first, so that a later FAIL is really about Cilium.

**How:**
- Check that `oc`, `python3`, `curl` and the Cilium CLI are there, that we are cluster-admin, and that at least 2 nodes can run pods. Traffic between nodes can't be tested with one node.
- Start one pod from each test image, to prove the mirror registry has it.
- Read which Cilium runs (open-source or Isovalent) and which features are on, so later suites know what to skip.
- Check that the LoadBalancer IP ranges don't contain a node's own IP.

## health: is Cilium itself healthy? (H)

**What:** the Cilium pods, the links between nodes, the replacement of kube-proxy, and OpenShift's own view of the network.

**Why:** if the base is broken, every later result is meaningless. **Stop here if this suite fails**, unless it is the known log-only `H09` case in `AGENTS.md` §5.

**How:**
- Every node has a ready Cilium agent, and its own status is OK (`H01`, `H02`).
- Every node can reach every other node (`H03`). This catches a firewall that blocks UDP 8472 or TCP 4240.
- Cilium has replaced kube-proxy, and no kube-proxy or OVN-Kubernetes is left (`H04`, `H05`). Two systems doing the same job would conflict.
- Every node has its own range of pod IPs (`H06`).
- OpenShift reports its network operator as healthy (`H07`).
- Run `cilium connectivity test`, the Cilium project's own test (`H09`): 63 tests in our setup. Tests that need the internet are left out.

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| Cilium components | `cilium` DaemonSet ready on every node; `cilium-operator`, `cilium-envoy`, `hubble-relay` rolled out |
| Agent health per node | `cilium-dbg status --brief` = OK; *Cluster health* N/N nodes reachable (proves VXLAN UDP 8472 + TCP 4240 + ICMP across segments) |
| kube-proxy replacement | KPR = True on the agent; no kube-proxy / OVN-K / SDN DaemonSet; CNO `deployKubeProxy=false`; networkType = Cilium |
| IPAM | Every CiliumNode has a pod CIDR; per-node allocation reported |
| OpenShift | `co/network` Available and not Degraded, multus ready, all ClusterOperators healthy |
| Upstream conformance | `cilium connectivity test` (cilium-cli v0.20.3) with every image redirected to the mirror. Internet-dependent tests are excluded unless `CT_EXTERNAL_*` names internal targets. Exit code 0 = PASS; JUnit in artifacts |

</details>

## monitoring: can we see what Cilium is doing? (M)

**What:** the whole chain from Cilium's metrics, through Prometheus, to the Grafana dashboards.

**Why:** a dashboard can look fine and be empty. You don't want to find that out during an incident.

**How:**
- Read the metrics directly from the agent, the operator, Hubble (Cilium's traffic viewer) and Envoy (its HTTP proxy) (`M01`, `M02`).
- Check that Prometheus finds and scrapes every target (`M03`–`M05`).
- Create some DNS and HTTP traffic, then run **every query of every dashboard** and count the panels that return data (`M09`).

`M04` fails until someone runs `monitoring/install.sh`, and the checks after it don't run. That is a missing installation step, not a network problem.

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| Metrics enabled | `cilium-config` has agent / operator / Hubble metrics settings |
| Endpoints serve | API-server pod proxy to agent :9962, operator :9963, Hubble :9965, Envoy :9964 returns `cilium_*` / `cilium_operator_*` / `hubble_*` / `envoy_*` samples |
| Services + ServiceMonitors | 4 metrics Services with endpoints; 4 ServiceMonitors; namespace has the cluster-monitoring label |
| Scraping | `up == 1` for every target of each job (PromQL via `promtool` in the Prometheus pod) |
| Dashboard labels | Series exist with `k8s_app="cilium"`, `io_cilium_app="operator"`, `cluster` (what the dashboards filter on) |
| Grafana | Healthy; datasource health OK with its token; 6 dashboards in folder *Cilium* |
| Dashboards show data | Generates DNS + HTTP traffic through Cilium's proxies, waits two scrapes, then runs **every panel query** (variables widened to `.*`) through Grafana's datasource proxy. Each dashboard needs at least one panel with data. Per-dashboard counts are recorded |

</details>

## churn: can it handle many pods starting and stopping? (C)

**What:** many pods created and deleted at once, several times.

**Why:** each new pod needs an IP, a network connection and its policies before it can work. Each deleted pod must give its IP back. If IPs leak, the cluster looks fine for weeks and then new pods stop starting.

**How:**
- Start 20 pods per node at once and time how long until all are ready (`C01`). Every pod must have its own IP (`C02`).
- Delete them all. Within 90 s, **no IP may still be in use** (`C03`).
- Repeat 3 times and check for leaks again (`C04`).
- Start 60 short pods whose very first action is a network call, with no retry (`C05`). This catches pods that start before their network is ready.
- Restart a Deployment while traffic runs. **Zero failed requests** allowed (`C06`).
- Check that no Cilium pod crashed during all this (`C08`).

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

## sts: do databases and other stateful apps work? (S)

**What:** StatefulSets, the way databases, Kafka and similar systems run.

**Why:** these apps find each other by name (`db-0`, `db-1`). When a pod is replaced it gets a new IP, and the name must follow it. If the name keeps pointing to the old IP, the database cluster breaks.

**How:**
- Call each pod by its own name, and check that exactly that pod answers (`S02`).
- Delete a pod and wait for its replacement. The same name must now reach the **new** pod (`S04`).
- Scale down and up, and check that traffic only goes to pods that exist (`S05`).
- Do a rolling update while traffic runs, with zero failed requests (`S06`).
- If a storage class is set, check that the data survives a pod replacement (`S07`).

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| Start-up | Parallel StatefulSet, time to all Ready, per-pod latencies |
| Stable identity | `<pod>.<headless>` reaches exactly that pod (by the echoed hostname); headless DNS returns one A record per ready pod |
| Pod replacement | Delete one pod: recreated and Ready; new IP; **the DNS name follows the new pod**; time to reachable by name |
| Scale | Down to 2: ClusterIP balances only over the remaining pods. Back up: balances over all |
| Rolling update under load | Update the pod template during continuous ClusterIP requests. PASS = 0 failed requests |
| PVC (optional) | Data on the volume survives pod replacement (`STS_STORAGE_CLASS`) |

</details>

## services: does load balancing inside the cluster work? (V)

**What:** ClusterIP, NodePort, session affinity and DNS.

**Why:** almost every application talks through a Service. Without kube-proxy, Cilium does this work alone, on every node. One node with wrong rules gives errors that come and go and are very hard to find.

**How:**
- Send 300 requests **from every node** and count the answers per pod. Every pod must answer, with no errors and a fair spread (`V01`).
- With session affinity on, one client must always reach the same pod (`V02`).
- With `internalTrafficPolicy: Local`, only pods on the same node may answer (`V03`).
- Call the NodePort on every node from outside the cluster (`V04`).
- Call a Service from a pod that uses the node's own network (`V05`), as many OpenShift system pods do.
- Scale from 3 pods to 1 and back during traffic, with zero failed requests (`V07`).
- Create 100 Services at once and check that Cilium has programmed them all (`V08`).

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

## conntrack: do open connections stay open? (T)

**What:** every test pod opens 20 TCP connections to other pods and keeps them open.

**Why:** the other suites open a connection, ask something and close it. Databases, message queues and connection pools keep theirs open for hours. Cilium remembers every connection in a table in the kernel (connection tracking, or conntrack). If an entry is missing or the table is full, open connections hang or break, and applications only say "connection reset".

**How:**
- Start 25 pods per node. Each connects to 20 other pods, half of them on its own node, and sends a little data every 3 s. On two nodes that is 1,000 connections.
- Ask **every pod** how many of its connections are established (`T01`). It must be exactly 20.
- Look up **every connection** in Cilium's table, on the client's node and on the server's node (`T02`).
- Wait 2 minutes and look again. The same connections must still be there, with new data on each (`T03`). A broken connection is never reopened, so it can't go unnoticed.
- With `ALLOW_DISRUPTIVE=1`, restart the Cilium agent on one node. The connections must survive that too (`T04`).
- Report how full the table is (`T05`).

For a long test, set `CONNTRACK_HOLD_SECONDS=28800` (8 hours).

<details>
<summary><b>Exact pass criteria</b></summary>

`CONNTRACK_PODS_PER_NODE` × nodes pods (default 25) each open `CONNTRACK_CONNS_PER_POD` (default 20) TCP connections to the pods after them in a list that alternates between the nodes. Every connection carries a line of data every 3 s, which the server echoes. A broken connection is not reopened.

| What | How / pass criteria |
|---|---|
| Established (`T01`) | Read from `/proc/net/tcp` in every pod: exactly 20 established connections each, and data comes back on all of them |
| Tracked (`T02`) | Every one of these connections (IP and port on both ends) is in `cilium-dbg bpf ct list global` as `OUT` on the client's node and as `IN` on the server's node, and not marked closing |
| Kept (`T03`) | After `CONNTRACK_HOLD_SECONDS` (default 120) the same connections, with the same ports, are still established and carried new data |
| Agent restart (`T04`, `ALLOW_DISRUPTIVE=1`) | Same as `T03` and `T02` after deleting one node's Cilium agent pod |
| Table size (`T05`) | INFO: TCP entries and capacity per node |

</details>

## netpol: do network policies really block? (N)

**What:** Kubernetes NetworkPolicy, plus Cilium's own policies for HTTP paths, DNS names and explicit deny.

**Why:** this is the security suite. A policy that blocks too much is noticed in minutes. **A policy that blocks nothing is noticed by nobody**, so we test the "no" as carefully as the "yes".

**How:** three clients try to reach one server: an allowed pod, a pod with the wrong label, and a pod in the wrong namespace.
- First, with no policy, all three must get in (`N01`). Without this step, "blocked" could simply mean "broken".
- Deny everything: nobody gets in, neither through the Service nor directly to the pod IP (`N02`). We also time how long it takes.
- Allow one label in one namespace: only that pod gets in (`N03`), and only on the allowed port (`N04`).
- Limit outgoing traffic and check that DNS still works (`N05`). OpenShift's DNS pods listen on port 5353, not only 53, and forgetting that is a common mistake.
- Allow only `GET /allowed`: other paths and methods must get a 403 (`N06`).
- An explicit deny must win over an "allow all" (`N07`).
- Hubble must show the blocked traffic (`N08`), because that is how you will debug policies.
- Allow outgoing traffic to one DNS name only (`N09`).

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

## routes: do OpenShift Routes work? (R)

**What:** HTTP and HTTPS Routes through the standard OpenShift router.

**Why:** this is how users reach most applications. It is also where Cilium behaves differently from OVN-Kubernetes, so it matters for a migration.

**How:**
- Call an HTTP Route and an HTTPS Route from outside (`R01`, `R02`), and check that the router uses all pods (`R03`).
- Test the three ways a Route can handle HTTPS:

  | Type | Who handles the encryption | What we check |
  |---|---|---|
  | **edge** | The router. Traffic to the pod is plain HTTP | Plain HTTP is redirected, allowed or refused, as the Route says (`R06`); the Route can have its own certificate (`R07`) |
  | **passthrough** | The pod. The router can't read the traffic | The user gets the pod's own certificate (`R08`) |
  | **re-encrypt** | Both. The router opens a second encrypted connection to the pod | It works, and the router refuses a pod whose certificate it doesn't trust (`R09`) |

- Test the common Route options: two paths on one host (`R10`), an 80/20 split between two Services (`R11`), sticky sessions with a cookie (`R12`) and an IP allow-list (`R13`).
- Apply the policy from the OpenShift documentation that allows traffic from the router (`R04`). **With Cilium this gives a WARN, and that is expected:** the router uses the node's network, so Cilium sees it as a node and not as the `openshift-ingress` namespace. Some requests are blocked.
- Apply the Cilium version of the same policy, `fromEntities: [host, remote-node]` (`R05`). It must work 30 times out of 30.

**What to do about it:** if your applications use the documented policy, add the `R05` policy before you move them to Cilium.

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

## capture: can we debug with tcpdump? (K)

**What:** `tcpdump` on a node, started with `oc debug node/<node>`.

**Why:** when something breaks, a network engineer wants to see the packets. Cilium handles packets inside the kernel in its own way, so it isn't obvious that tcpdump still sees them. Find that out before the incident.

**How:** send requests between test pods while tcpdump runs on the nodes, then look for them in the captures.
- tcpdump starts on every node (`K01`).
- Pod traffic between two nodes is visible on both nodes (`K02`), and so is traffic between two pods on one node (`K03`). Both directions must be there for every connection.
- On the physical network the pod packets are inside the VXLAN tunnel, and tcpdump can read them there (`K04`).
- The capture can be saved as a file for Wireshark (`K06`).

**Good to know when you debug:**
- **Don't run `chroot /host` first.** RHCOS has no tcpdump; the debug pod has it.
- **Filter on the pod's IP, not on the Service's IP.** Cilium replaces the Service IP before the packet is sent, so it normally never shows up (`K05` tells you how it is on your cluster).
- Watch pod traffic live:

  ```bash
  oc debug node/<node> -- tcpdump -nn -l -i any host <pod IP>
  ```
- Watch pod packets on the physical network. Without `-T vxlan`, tcpdump takes them for another protocol:

  ```bash
  oc debug node/<node> -- tcpdump -nn -l -i any -T vxlan udp port 8472
  ```
- Save a file for Wireshark. Keep `--no-stdin` and `2>/dev/null` exactly there: without them the file is damaged.

  ```bash
  oc debug node/<node> --no-stdin -q -- sh -c \
    'timeout 30 tcpdump -nn -U -w - -i any host <pod IP> 2>/dev/null' > capture.pcap
  ```

<details>
<summary><b>Exact pass criteria</b></summary>

`tcpdump` through `oc debug node/<node>` while a client pod sends 10 requests to a pod on its own node, to a pod on another node, and to a Service. `CAPTURE_IMAGE` replaces OpenShift's debug image.

| What | How / pass criteria |
|---|---|
| tcpdump available (`K01`) | `tcpdump --version` runs in the debug pod of every node; INFO: whether the host itself has it (RHCOS doesn't) |
| Pod traffic (`K02`, `K03`) | Every connection's SYN and SYN-ACK are in the capture: across nodes on both nodes, and between two pods of one node |
| Tunnel (`K04`) | The client's packets to the server are readable inside VXLAN (`-T vxlan`). SKIP without VXLAN |
| Service IP (`K05`) | INFO: whether the ClusterIP shows up in a capture |
| pcap file (`K06`) | A capture written to the bastion is a valid pcap with packets between the two pods |

</details>

## lb-l2: do LoadBalancer IPs work without BGP? (L)

**What:** Services of type LoadBalancer, where one node answers for the IP on the local network (ARP).

**Why:** on bare metal and VMs there is no cloud to provide a load balancer, so Cilium does it. The risk is failover: if the node that holds the IP goes away, another must take over, and the physical network must notice.

**How:**
- A Service must get an IP from the pool (`L01`), and exactly one node must own it (`L02`).
- Call it from outside, and check that all pods are used (`L03`) and that only one MAC address answers (`L04`).
- Take the IP away from its node during traffic. Another node must take over and traffic must recover (`L05`).

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| LB-IPAM | IP from the pool within 60 s; pool conflict detection |
| Leader election | One announcing node holds the Lease |
| Reachability + balancing | External client → VIP balanced over all backends; source IP seen by backends recorded |
| ARP | Exactly one MAC answers ARP for the VIP (when `arping` exists) |
| Failover | Stop announcing from the leader during traffic: **Lease moves**, time measured, traffic recovers (GARP picked up) |
| Agent restart on leader (`ALLOW_DISRUPTIVE=1`) | Traffic recovers |

</details>

## lb-bgp: do LoadBalancer IPs work with BGP? (B)

**What:** the same kind of Service, but the nodes announce the IP to the network switches (for example Cisco ACI) over BGP.

**Why:** with BGP several nodes can carry the traffic at once, and failover is a routing change. But it depends on two teams' configuration matching, so both sides must be tested together.

**How:**
- Every node must have a session with every switch (`B02`) and announce the IP (`B04`).
- Call it from outside and check that the traffic enters through more than one node (`B05`, `B06`).
- Stop BGP on one node during traffic. Traffic must recover through the others (`B08`). A few lost requests are expected here.

What the network team configures on the switches: [`aci-bgp-and-l2.md`](aci-bgp-and-l2.md).

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| Control plane | CiliumBGPNodeConfig per bare-metal node; **every node ↔ every peer Established** (time measured) |
| Advertisement | VIP from the BGP pool; every node advertises the /32; optional check that it is on the leaf (`BGP_PEER_SHOW`) |
| Data plane | Routed external client → VIP balanced over all backends |
| ECMP | The fabric spreads traffic over several bare-metal nodes (ingress node identified by its SNAT address) |
| externalTrafficPolicy Local | Only nodes with a local backend advertise; client source IP preserved |
| Failover | One node stops peering during traffic: traffic recovers through the others; session re-established after relabel |
| Graceful restart (`ALLOW_DISRUPTIVE=1`) | Agent restart on a BGP node: ≤ 2 failed requests, sessions back |

</details>

## gateway: does HTTP routing through Envoy work? (I, G)

**What:** Cilium Ingress (`I`) and the newer Gateway API (`G`). Both use Envoy, the HTTP proxy that comes with Cilium.

**Why:** they can route by host name, path or header, handle TLS, and split traffic between two versions. A mistake here sends users to the wrong application.

**How:**
- **Ingress:** check routing by path and host, a 404 for unknown hosts, HTTPS, the redirect from HTTP to HTTPS, and a network policy in front of the pods (`I01`–`I05`).
- **Gateway API:** the same kind of checks, plus an 80/20 traffic split, header changes, URL rewrites, and permission to use a Service in another namespace (`G01`–`G07`).

The Gateway API part is skipped when Cilium's Gateway API is off, which is this kit's default for open-source Cilium. `AGENTS.md` §5 explains why.

<details>
<summary><b>Exact pass criteria</b></summary>

| What | How / pass criteria |
|---|---|
| Cilium Ingress | Path routing, host routing, unknown host → 404, TLS termination, HTTP→HTTPS redirect on TLS hosts, Envoy balancing, default-deny blocks Envoy until `fromEntities: [ingress]` |
| Gateway API (any GatewayClass; `cilium` when Accepted) | Gateway Programmed with an address from an LB pool; HTTPRoute Accepted/ResolvedRefs; path + header matches; unmatched → 404; **80/20 weighted split within ±10 points**; request/response header modifiers; URL rewrite; redirect 301; HTTPS listener; cross-namespace backend refused without and allowed with a ReferenceGrant |

On OpenShift 4.22 with open-source Cilium 1.20, `G00` is **SKIP by design**: its Gateway API controller cannot run there (see `AGENTS.md` §5, item 1). Isovalent 1.19 does run on 4.22's CRDs, so there `G01`–`G07` are expected to run once `GatewayAPI` is approved (item 15). The same G-tests can target OpenShift's own Gateway implementation with `GATEWAY_CLASS=<name>`.

</details>

## perf: how fast is the network? (F)

**What:** bandwidth, latency and new connections per second, for two pods on the same node and for two pods on different nodes.

**Why:** the two paths are different. Between nodes, Cilium wraps the traffic in VXLAN and the network card is the limit. On one node nothing leaves the machine, and the CPU is the limit.

**How:** run `cilium connectivity perf`. `F02` reports pod to pod on the same node, `F03` between nodes, and `F04` compares both with the speed of the nodes without the pod network. **PASS only means that the test finished.** There is no speed limit in the test, so a person must read the numbers and compare them with what the hardware should give.

<details>
<summary><b>Exact pass criteria</b></summary>

`cilium connectivity perf`: netperf TCP_RR, TCP_CRR and TCP_STREAM (single and multi-stream), pod-to-pod and host-to-host, same node and across nodes. The stream tests write 16 KB at a time (netperf's default: the node's send buffer). JSON results in artifacts; the mean of the samples for every combination in the metrics. `F02` and `F03` PASS when all pod-to-pod numbers for the same node and across nodes were measured, and show them. `F04` (INFO) compares pods with the node's own network. There is no speed threshold.

</details>

### Why one stream is slower on the same node

In the `perf` suite, one TCP stream between two pods on the **same** node gets 10–11 Gbit/s, and 19–23 Gbit/s between two nodes. **This is mostly the benchmark, not a Cilium problem.** The benchmark (`netperf`) sends its data in 16 KB pieces, the default send buffer of these nodes. With larger pieces, the same node is about twice as fast as two nodes.

We verified this on the hosted cluster on 2026-12-28 (80 CPUs per node, no Cilium changes). One stream, Gbit/s, average of 3 to 5 runs (16 KB on the same node: three series):

| | 16 KB pieces (benchmark default) | 64 KB | 256 KB | 1 MB |
|---|---|---|---|---|
| **Same node** | **10.5–11.4** | **34.3** | **39.1** | **45.3** |
| Other node | 22.7 | not measured | not measured | 22.7 |
| Inside one pod (loopback), for comparison | 41.4 | 47.3 | not measured | 57.5 |

The UPI cluster's control-plane node behaves the same: 11.1 with 16 KB and 37.1 with 1 MB.

**What happens:**
1. **On the same node, one CPU core is the limit.** The sender's core was 100 % busy, and half of that was network processing (softirq). To another node, the same core was only 39 % busy, because other cores and the other server do part of the work. There the 25 Gbit/s network card is the limit.
2. **Small pieces make many packets.** On the same node the packets were 8 KB on average, to another node 63 KB. So the full core had to handle about 8 times more packets for the same data. The likely reason: on the same node every 16 KB piece leaves at once, as two packets. On the way to another node the data waits a moment and is merged into large packets.

**The place of the two programs matters too.** With 16 KB pieces on the same node:

| Sender and receiver run on | Gbit/s |
|---|---|
| the same core | 16.4 |
| two cores that share memory (one NUMA node) | 13.3 |
| two cores on different CPU sockets | 9.0 |

**What to do:** nothing in Cilium. If one application must copy very large data over one connection, let it write 64 KB or more at a time, or use several connections.

<details>
<summary><b>Do other Cilium settings help? (test in a small VM)</b></summary>

Tested on 2026-12-27 in a VM with 6 arm64 CPUs, kernel 7.2.5, one Kubernetes node and Cilium 1.20.6 with this kit's datapath settings (VXLAN, kube-proxy replacement, legacy host routing, Hubble). Client on CPU 2, server on CPU 3, one `iperf3` stream, average of 3 to 6 runs. Compare the rows with each other, not with the numbers above:

| One stream | Gbit/s | With the receive work moved to a third CPU (RPS) |
|---|---|---|
| Loopback, no pods | 33 (MTU 1500), 38–41 (MTU 65536) | not measured |
| veth pair, no Cilium | 33 | 55 |
| Cilium, kit settings | 18.5 | 24.9 |
| Cilium, Hubble off | 21.2 | 24.9 |
| Cilium, `bpf.masquerade=true` (eBPF host routing) | 19.9 | 20.4 (packets skip the queue that RPS uses) |
| Cilium, netkit and eBPF host routing | 21.0 | 33.2 |

eBPF host routing, netkit or switching Hubble off gain only 1–3 Gbit/s on their own, and the runs differ by about that much anyway. **We don't recommend changing Cilium for this.**

If you measure by hand: `iperf3` 3.9 sometimes hangs for 10 seconds at the end and then reports a "received" speed that is far too low. Use the "sent" value, or compare with the interface counters. `iperf3` also writes 128 KB at a time by default, so its numbers are higher than those of the `perf` suite.

</details>

## conformance: does OpenShift's own test suite agree? (X)

**What:** Red Hat's own test program, `openshift-tests`, with the network suite meant for third-party network plugins (77 tests on OpenShift 5.0.6).

**Why:** we wrote the other suites, so they contain our assumptions. This one was written by somebody else and checks what Kubernetes and OpenShift promise.

**How:** run it in a pod inside the cluster and read its results. `X03` is the one to look at: did any network test fail? `X02` also counts OpenShift checks that have nothing to do with the network.

<details>
<summary><b>Exact pass criteria</b></summary>

OpenShift's own test binary, `openshift-tests` from the release's `tests` image, run in a pod inside the cluster (cluster-admin service account, labelled ClusterRoleBinding). The default suite is `openshift/network/third-party`, the network suite meant for third-party CNI plugins: on OpenShift 5.0.6 that is **77 `[sig-network]` tests** (DNS, Services incl. session affinity and NodePort, EndpointSlices, Netpol, HostPort, Proxy, pod networking). `CONFORMANCE_SUITE=openshift/conformance/parallel` runs the much larger general suite.

| ID | Pass criteria |
|---|---|
| X00 | INFO: tests image, network type, number of IDMS/ICSP mirror rules and extra CA certificates handed to the pod. SKIP when not OpenShift or the tests image can't be found (`CONFORMANCE_IMAGE`) |
| X01 | The runner pod starts and `openshift-tests run --dry-run` lists the suite's tests. INFO lines name every disconnected workaround the pod needed (`AGENTS.md` §5, item 9) |
| X02 | `openshift-tests run` completes with rc 0 within `CONFORMANCE_TIMEOUT`. INFO: passed/failed/flaky/skipped from the JUnit files, which also hold openshift-tests' monitor and invariant tests (about 1,900 entries for the network suite; a test that failed and then passed on retry counts as flaky) |
| X03 | The network verdict: no `[sig-network]` / `[sig-network-edge]` test failed; the detail gives the count |

</details>

### Conformance test images (disconnected)

The tests pull their images from `--from-repository` (default `quay.io/openshift/community-e2e-images`). Mirror them once:
1. Run `./e2e/run.sh conformance` with `CONFORMANCE_IMAGE_REPO` empty. The pod lists the tests and writes the mirror lists, then the suite SKIPs `X02`: `artifacts/conformance/images.txt` (all images of every OpenShift suite, about 53, several GB) and `images-network.txt` (the 10 the network suite uses: agnhost, the DNS test image, busybox, nginx, pause; **about 235 MB** for linux/amd64). The suite adds the Kubernetes test images that `openshift-tests images` leaves out (on 5.0.6 `pause:3.10.2`, which "Service endpoints latency" needs).
2. On the connected side: `oc image mirror --filter-by-os=linux/amd64 -f images-network.txt` (or to a directory with `--dir`, carried over, then `--from-dir`). The destination repository is `$REGISTRY/openshift/community-e2e-images` unless you edit the file.
3. Set `CONFORMANCE_IMAGE_REPO` to that repository and run the suite again.

The tests image itself is part of the release payload, so it is already mirrored. On a hosted cluster (no CVO in the guest) the suite asks the registry for it with `oc adm release info`; if the bastion can't do that, set `CONFORMANCE_IMAGE`.

## disruption: do users notice when something restarts? (D)

**What:** Cilium restarts, a node drain and a node reboot, all with traffic running.

**Why:** this is what happens in every upgrade. Cilium's forwarding rules live in the Linux kernel, so traffic should continue even while the agent is down. We want to see that, not assume it.

**How:**
- Restart the Cilium agent on each node in turn, while every node sends traffic (`D01`).
- Restart the operator while new pods are starting. They must still get a network (`D02`).
- Drain a node (`D03`) and optionally reboot it (`D04`). It must come back healthy and keep its IP range.
- Check traffic to and from that node again (`D05`).
- Optionally, keep traffic running while a person upgrades the cluster (`D06`).

PASS means zero lost requests. WARN means some were lost but traffic recovered. This suite really restarts things, so it only runs with `ALLOW_DISRUPTIVE=1` and a person's approval.

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

## refill: can a full node come back? (U)

**What:** a node with 500 pods is drained and then uncordoned, so all 500 start on it at the same moment.

**Why:** this is what every node goes through in an upgrade, and it is the hardest moment for the network plugin. Each pod needs an IP, a network connection and its policies, all at once. If Cilium is too slow, the upgrade of a large cluster takes hours. If it makes mistakes, some pods come back without a network.

**How:**
- Check whether the node can hold 500 pods at all (`U01`). **If it can't, the test uses as many as fit and gives a WARN.** See [500 pods per node](#500-pods-per-node).
- Fill the node (`U02`), then drain it (`U03`). Every IP must be released.
- Uncordon it and time how long until all pods are ready (`U04`). "Ready" is strict here: a pod must first reach a Service by name, and then answer over the network itself.
- Call every single pod from another node (`U05`). Every one must answer, each with its own IP. We also count the pods whose first network call failed.
- Meanwhile, traffic between the other nodes must not lose a request (`U06`), and neither Cilium nor Multus, which calls Cilium for every new pod, may crash (`U07`).
- Delete the pods and check that every IP is free again (`U08`).

This suite drains a node, so it needs `ALLOW_DISRUPTIVE=1` and a person's approval. `REFILL_NODES=all` does every worker, one after the other.

<details>
<summary><b>Exact pass criteria</b></summary>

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

</details>

### 500 pods per node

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

## What our runs showed

We ran the tests on two real OpenShift 5.0.6 clusters with open-source Cilium 1.20.6, on 2026-12-26 and 2026-12-27. Full reports: [UPI cluster](validation/upi/README.md) and [hosted cluster](validation/hosted-cluster/README.md).

| | UPI cluster | Hosted cluster |
|---|---|---|
| Result | 138 PASS, 2 FAIL, 1 WARN, 5 SKIP | 189 PASS, 6 FAIL, 3 WARN, 10 SKIP |
| 1,000 open TCP connections | all still open after 2 minutes | all still open after 2 minutes |
| Pod traffic visible in tcpdump | yes | yes |
| 101 pods back after a node drain | not run | all, with a working network, in 16 s |
| 219 pods back after a node drain | not run | all, with a working network, but in 209 s (see `U03` below) |
| 1,000 open connections while a Cilium agent restarted | not run | all still open |
| 40 pods started at once | all ready in 4.7 s, and in 12.6 s the next day | all ready in 4.2 s |
| Failed requests during rollouts and scaling | 0 | 0 |
| Failed requests while Cilium agents restarted | not run | 0 of 1,734 |
| Failed requests during a node drain | not run | 0 of 1,155 |
| Speed between pods on different nodes | 19.4 Gbit/s (node to node: 20.0) | 22.7 Gbit/s (node to node: 23.5) |
| Speed between pods on the same node | 10.1 Gbit/s with one connection, 42.2 with several | 11.1 Gbit/s with one connection, 44.0 with several |

**Why is one connection slower on the same node?** Mostly because of the benchmark: it sends data in 16 KB pieces, and on the same node that makes many small packets for one CPU core. With 1 MB pieces, one connection on the same node reaches 45 Gbit/s, twice the speed between two nodes. Normal traffic, with many small requests, is also about twice as fast on the same node. Verified on the hosted cluster: [why one stream is slower on the same node](#why-one-stream-is-slower-on-the-same-node).

**Why do the two clusters differ?**
- **More tests on the hosted cluster:** `conformance`, `disruption` and `refill` ran only there. They add 50 PASS and 5 of its 6 FAIL.
- **Speed between nodes:** the servers differ, not Cilium. On the UPI cluster only one direction is slower: 18.8 Gbit/s towards the control-plane node, and 22.6 the other way, the same as on the hosted cluster. The control-plane node is a different server and also runs the hosted cluster's control plane. Without pods the difference is there too (20.0 against 23.5), and with several connections it is gone. Details: [UPI cluster](validation/upi/README.md#speed-between-two-pods).

**The failures, explained**

| Check | What happened | Is it a problem? |
|---|---|---|
| `M04` (both) | The monitoring part was not installed | No, but dashboards are still untested on OpenShift |
| `H09` (UPI) | All traffic tests passed. One check found old error lines in the logs, from the time of the installation | No |
| `X03`, `ipBlock` test (hosted) | Cilium doesn't apply `ipBlock` rules to pod IPs. This is documented Cilium behaviour | **Check your policies:** select pods by label, not by IP |
| `X03`, updated-pod test (hosted) | Failed in 1 of 3 runs. When you change a label on a **running** pod, the policy follows only after 8–34 s. New pods are not affected | **Know about it** if you use labels to isolate running pods |
| `U03`, `U08` (hosted) | 219 pods started on one node at once. Multus, the OpenShift part that calls Cilium for every pod, ran out of threads and crashed. All pods came up, but slowly, and their IPs were released 8 to 10 minutes late | **Yes, if you want many pods per node.** Raise the limits first: [500 pods per node](#500-pods-per-node) |
| `U07` (hosted) | Reported a Cilium restart that did not happen. A bug in our check, fixed since | No |
| `X02` (hosted) | Counts the two conformance tests above, plus OpenShift checks that aren't about the network | No, beyond the two above |

The updated-pod delay comes mostly from a random wait in Cilium (`identity-max-jitter`, 30 s by default). A fix has been proposed to the Cilium project: [cilium/cilium#50984](https://github.com/cilium/cilium/pull/50984).

## What a green run does not prove

Check these before you go to production:

- **`lb-l2` and `lb-bgp` have not run on OpenShift yet**, only on a small test cluster with a simulated BGP router. Real ACI switches are untested.
- **Isovalent's enterprise build has not been run** with these tests. The results above are for open-source Cilium.
- **Upgrades are not automated.** `D06` only watches while a person does the upgrade.
- **500 pods on one node have not been tested.** Our nodes allow 250, and that already showed the Multus problem above. See [500 pods per node](#500-pods-per-node).
- **Time and size.** The runs took hours on 2 nodes. They don't show what happens after weeks or on 100 nodes.
- **Your own policies and applications.** The tests use simple pods. Try your real workloads too.
- **Features this kit doesn't turn on,** such as IPv6, encryption, Egress Gateway and ClusterMesh.

### All known gaps

Not run anywhere yet, so the real cluster is the first time:
- Isovalent Networking for Kubernetes itself (any image from `containers.isovalent.com`, the real OpenShift bundle, the `clife` operator reconciling the kit's CiliumConfig, `P10`)
- `lb-l2` and `lb-bgp` on OpenShift, and real ACI BGP and ARP behaviour
- the OpenShift platform-monitoring path (ServiceMonitors, Thanos datasource, Route): `monitoring` `M04`–`M09`
- Cilium Gateway API on OpenShift 5.0 (v1.5.1 CRDs)
- `conformance`, `disruption` and `refill` on a UPI (non-hosted) OpenShift cluster, and `conformance` with the broader `openshift/conformance/parallel` suite

Not covered by the tests:

- IPv6 / dual-stack, transparent encryption (WireGuard/IPsec), Egress Gateway, ClusterMesh, BGP pod-CIDR advertisement (native routing), Bandwidth Manager, host firewall: not enabled in this kit.
- Multus secondary networks (macvlan/SR-IOV) next to Cilium.
- How fast policy follows a label added to a running pod. No suite measures it; conformance on OpenShift 5.0.6 + Cilium 1.20.6 showed 8–34 s from the label to the new identity ([`validation/hosted-cluster/`](validation/hosted-cluster/README.md)).
- OpenShift upgrades, MachineConfig rollouts and Cilium upgrades with traffic running are not driven by the kit: `disruption` `D06` only watches while a human runs them. Node drain and reboot are covered by `D03`/`D04`.
- Scale beyond the lab and long soaks (hours). Turn up `CHURN_*`, `DENSITY_PODS_PER_NODE`, `SVC_COUNT`, `CHURN_CYCLES`, `CONNTRACK_*` to stretch it.
- GRPCRoute, TLSRoute, TCPRoute/UDPRoute, BackendTLSPolicy; Hubble UI.
- Real Cisco ACI. BGP was validated against an FRR router with dynamic neighbors and ECMP. The leaf side is described in `aci-bgp-and-l2.md` and checked on the real fabric by `lb-bgp` (plus `BGP_PEER_SHOW`).

## Where the tests themselves were tested

Before you trust a test, you want to know that the test works. In every case the "bastion" was a RHEL UBI9 container (bash 5.1, Python 3.9, curl 7.76), so it matched the real bastion.

| | Where | What it proved |
|---|---|---|
| A | minikube with Cilium 1.20.5 | the suites that existed then, except `routes`, including L2 and BGP with a simulated router |
| B | OpenShift 4.22 with OVN-Kubernetes | the parts that don't need Cilium, under OpenShift's security rules and with its router |
| C | OpenShift 5.0.6 with Cilium 1.20.6 | the real thing: [UPI cluster](validation/upi/README.md) and [hosted cluster](validation/hosted-cluster/README.md), with the results and the bugs these runs found in the kit |
| D | the Isovalent variant | only the parts that need no subscription |

<details>
<summary><b>Details of A and B</b></summary>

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

</details>

<details>
<summary><b>Details of D</b></summary>

**D. Isovalent variant, `isovalent/` (2026-12-04).** Without a subscription bundle, only the parts that don't need one:

| What | How | Result |
|---|---|---|
| `isovalent/deploy/render-isovalent-manifests.sh` | 9 cases in a UBI9 container against a stand-in bundle shaped like Isovalent's (namespace, CRD, `clife-controller-manager` Deployment pinned by digest, sample CiliumConfig) | refuses: gates not approved, no digest mirror, a repo without a mirror, a tag-only image, CiliumConfig name mismatch, wrong networkType, a second run; renders with registry-level or per-repository mirrors and fills `k8sServiceHost` |
| `isovalent/deploy/ciliumconfig.py` gate check | approved inline / as a block list / one missing, `strict: false`, `minimumMaturity: Limited` | matches the chart's `enterprise_features_validate.yaml` rules |
| `isovalent/deploy/inspect-clife-image.sh` | against the public operator image `quay.io/isovalent/clife:v1.19.3-pre.1` | reads chart 1.19.3-pre.1, 18 default images, 36 gated features; the gate check uses the extracted levels |
| imageset | Red Hat certified catalog API (`clife.v1.19.11-cee.1` relatedImages), `skopeo list-tags` | operator package and image digests are real |
| **Gateway API on 1.19 with OpenShift 4.22's CRDs** | minikube (Kubernetes 1.37, no kube-proxy), open-source Cilium **1.19.11** (commit `0ea77482`, the base of Isovalent 1.19), Gateway API **v1.4.1 standard** CRDs only (what 4.22 installs), `gatewayAPI.enabled` | operator accepted the CRDs (no "Required GatewayAPI resources are not found"); GatewayClass `cilium` Accepted; Gateway Programmed with an LB-IPAM address; HTTPRoute Accepted/ResolvedRefs; **20/20 HTTP 200**, backend split **10/10**, RequestHeaderModifier applied, unmatched path 404. Not run: Isovalent's build, OpenShift's CRD annotations/admission policy (they don't change the schema) |
| dashboards / monitoring | enterprise chart vs open-source chart | same metrics Services and ServiceMonitor names; the 1.19 chart's dashboards match the 1.20 ones except one query (1.19 uses `outcome="fail"` where 1.20 uses `"failure"`) |

</details>

## Numbers the report collects (`metrics.tsv`)

- **Churn:** burst create/delete wall time, pods/s, and p50/p90/p99/max for create→scheduled, scheduled→network-ready, scheduled→container-start, create→ready (burst, soak, Job pods, StatefulSet)
- **Services:** time until N new Services are reachable; per-client and aggregated distribution
- **Policy:** deny and allow propagation time
- **LB-IPAM:** IP assignment time
- **L2:** Lease move time, failover traffic window
- **BGP:** session establishment, failover traffic window
- **Gateway:** Programmed time, split ratio
- **Monitoring:** panels with data per dashboard
- **Perf:** netperf throughput and latency
