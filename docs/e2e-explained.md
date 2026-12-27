# The E2E tests explained: what we check, how, and why

This page explains the end-to-end (E2E) tests in `e2e/` in plain language. Read it to understand what a green run means before you trust it.

- To **run** the tests, follow [`../AGENTS.md`](../AGENTS.md).
- For the exact **pass criteria** and where each suite was validated, see [`test-coverage.md`](test-coverage.md).
- To look up a **check ID** such as `N06`, see [`e2e-checks.md`](e2e-checks.md).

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

## monitoring: can we see what Cilium is doing? (M)

**What:** the whole chain from Cilium's metrics, through Prometheus, to the Grafana dashboards.

**Why:** a dashboard can look fine and be empty. You don't want to find that out during an incident.

**How:**
- Read the metrics directly from the agent, the operator, Hubble (Cilium's traffic viewer) and Envoy (its HTTP proxy) (`M01`, `M02`).
- Check that Prometheus finds and scrapes every target (`M03`–`M05`).
- Create some DNS and HTTP traffic, then run **every query of every dashboard** and count the panels that return data (`M09`).

`M04` fails until someone runs `monitoring/install.sh`, and the checks after it don't run. That is a missing installation step, not a network problem.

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

## sts: do databases and other stateful apps work? (S)

**What:** StatefulSets, the way databases, Kafka and similar systems run.

**Why:** these apps find each other by name (`db-0`, `db-1`). When a pod is replaced it gets a new IP, and the name must follow it. If the name keeps pointing to the old IP, the database cluster breaks.

**How:**
- Call each pod by its own name, and check that exactly that pod answers (`S02`).
- Delete a pod and wait for its replacement. The same name must now reach the **new** pod (`S04`).
- Scale down and up, and check that traffic only goes to pods that exist (`S05`).
- Do a rolling update while traffic runs, with zero failed requests (`S06`).
- If a storage class is set, check that the data survives a pod replacement (`S07`).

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

## lb-l2: do LoadBalancer IPs work without BGP? (L)

**What:** Services of type LoadBalancer, where one node answers for the IP on the local network (ARP).

**Why:** on bare metal and VMs there is no cloud to provide a load balancer, so Cilium does it. The risk is failover: if the node that holds the IP goes away, another must take over, and the physical network must notice.

**How:**
- A Service must get an IP from the pool (`L01`), and exactly one node must own it (`L02`).
- Call it from outside, and check that all pods are used (`L03`) and that only one MAC address answers (`L04`).
- Take the IP away from its node during traffic. Another node must take over and traffic must recover (`L05`).

## lb-bgp: do LoadBalancer IPs work with BGP? (B)

**What:** the same kind of Service, but the nodes announce the IP to the network switches (for example Cisco ACI) over BGP.

**Why:** with BGP several nodes can carry the traffic at once, and failover is a routing change. But it depends on two teams' configuration matching, so both sides must be tested together.

**How:**
- Every node must have a session with every switch (`B02`) and announce the IP (`B04`).
- Call it from outside and check that the traffic enters through more than one node (`B05`, `B06`).
- Stop BGP on one node during traffic. Traffic must recover through the others (`B08`). A few lost requests are expected here.

## gateway: does HTTP routing through Envoy work? (I, G)

**What:** Cilium Ingress (`I`) and the newer Gateway API (`G`). Both use Envoy, the HTTP proxy that comes with Cilium.

**Why:** they can route by host name, path or header, handle TLS, and split traffic between two versions. A mistake here sends users to the wrong application.

**How:**
- **Ingress:** check routing by path and host, a 404 for unknown hosts, HTTPS, the redirect from HTTP to HTTPS, and a network policy in front of the pods (`I01`–`I05`).
- **Gateway API:** the same kind of checks, plus an 80/20 traffic split, header changes, URL rewrites, and permission to use a Service in another namespace (`G01`–`G07`).

The Gateway API part is skipped when Cilium's Gateway API is off, which is this kit's default for open-source Cilium. `AGENTS.md` §5 explains why.

## perf: how fast is the network? (F)

**What:** bandwidth, latency and new connections per second, for two pods on the same node and for two pods on different nodes.

**Why:** the two paths are different. Between nodes, Cilium wraps the traffic in VXLAN and the network card is the limit. On one node nothing leaves the machine, and the CPU is the limit.

**How:** run `cilium connectivity perf`. `F02` reports pod to pod on the same node, `F03` between nodes, and `F04` compares both with the speed of the nodes without the pod network. **PASS only means that the test finished.** There is no speed limit in the test, so a person must read the numbers and compare them with what the hardware should give.

## conformance: does OpenShift's own test suite agree? (X)

**What:** Red Hat's own test program, `openshift-tests`, with the network suite meant for third-party network plugins (77 tests on OpenShift 5.0.6).

**Why:** we wrote the other suites, so they contain our assumptions. This one was written by somebody else and checks what Kubernetes and OpenShift promise.

**How:** run it in a pod inside the cluster and read its results. `X03` is the one to look at: did any network test fail? `X02` also counts OpenShift checks that have nothing to do with the network.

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

## refill: can a full node come back? (U)

**What:** a node with 500 pods is drained and then uncordoned, so all 500 start on it at the same moment.

**Why:** this is what every node goes through in an upgrade, and it is the hardest moment for the network plugin. Each pod needs an IP, a network connection and its policies, all at once. If Cilium is too slow, the upgrade of a large cluster takes hours. If it makes mistakes, some pods come back without a network.

**How:**
- Check whether the node can hold 500 pods at all (`U01`). **If it can't, the test uses as many as fit and gives a WARN.** See [500 pods per node](test-coverage.md#500-pods-per-node).
- Fill the node (`U02`), then drain it (`U03`). Every IP must be released.
- Uncordon it and time how long until all pods are ready (`U04`). "Ready" is strict here: a pod must first reach a Service by name, and then answer over the network itself.
- Call every single pod from another node (`U05`). Every one must answer, each with its own IP. We also count the pods whose first network call failed.
- Meanwhile, traffic between the other nodes must not lose a request (`U06`), and neither Cilium nor Multus, which calls Cilium for every new pod, may crash (`U07`).
- Delete the pods and check that every IP is free again (`U08`).

This suite drains a node, so it needs `ALLOW_DISRUPTIVE=1` and a person's approval. `REFILL_NODES=all` does every worker, one after the other.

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

**Why is one connection slower on the same node?** Only one very big transfer is slower. Normal traffic, with many small requests, is about twice as fast on the same node. For one big transfer, a single CPU core of the node does the sending and most of the receiving, and that core is full. Between two nodes, two servers share the work. We reproduced this in a small VM, but not on these nodes yet. Details: [why one stream is slower on the same node](test-coverage.md#why-one-stream-is-slower-on-the-same-node).

**Why do the two clusters differ?**
- **More tests on the hosted cluster:** `conformance`, `disruption` and `refill` ran only there. They add 50 PASS and 5 of its 6 FAIL.
- **Speed between nodes:** the servers differ, not Cilium. Without pods, one connection gets 20.0 Gbit/s on the UPI cluster and 23.5 on the hosted one, and pods reach 96–97 % of that on both. With several connections they are almost equal (22.5 and 22.7). A likely reason, not tested: the UPI nodes are two different servers, and they also run the hosted cluster's control plane.

**The failures, explained**

| Check | What happened | Is it a problem? |
|---|---|---|
| `M04` (both) | The monitoring part was not installed | No, but dashboards are still untested on OpenShift |
| `H09` (UPI) | All traffic tests passed. One check found old error lines in the logs, from the time of the installation | No |
| `X03`, `ipBlock` test (hosted) | Cilium doesn't apply `ipBlock` rules to pod IPs. This is documented Cilium behaviour | **Check your policies:** select pods by label, not by IP |
| `X03`, updated-pod test (hosted) | Failed in 1 of 3 runs. When you change a label on a **running** pod, the policy follows only after 8–34 s. New pods are not affected | **Know about it** if you use labels to isolate running pods |
| `U03`, `U08` (hosted) | 219 pods started on one node at once. Multus, the OpenShift part that calls Cilium for every pod, ran out of threads and crashed. All pods came up, but slowly, and their IPs were released 8 to 10 minutes late | **Yes, if you want many pods per node.** Raise the limits first: [500 pods per node](test-coverage.md#500-pods-per-node) |
| `U07` (hosted) | Reported a Cilium restart that did not happen. A bug in our check, fixed since | No |
| `X02` (hosted) | Counts the two conformance tests above, plus OpenShift checks that aren't about the network | No, beyond the two above |

The updated-pod delay comes mostly from a random wait in Cilium (`identity-max-jitter`, 30 s by default). A fix has been proposed to the Cilium project: [cilium/cilium#50984](https://github.com/cilium/cilium/pull/50984).

## What a green run does not prove

Check these before you go to production:

- **`lb-l2` and `lb-bgp` have not run on OpenShift yet**, only on a small test cluster with a simulated BGP router. Real ACI switches are untested.
- **Isovalent's enterprise build has not been run** with these tests. The results above are for open-source Cilium.
- **Upgrades are not automated.** `D06` only watches while a person does the upgrade.
- **500 pods on one node have not been tested.** Our nodes allow 250, and that already showed the Multus problem above.
- **Time and size.** The runs took hours on 2 nodes. They don't show what happens after weeks or on 100 nodes.
- **Your own policies and applications.** The tests use simple pods. Try your real workloads too.
- **Features this kit doesn't turn on,** such as IPv6, encryption, Egress Gateway and ClusterMesh.

The complete list is in [`test-coverage.md`](test-coverage.md#not-covered-known-gaps).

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
