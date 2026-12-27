# Cilium E2E report: hosted cluster, OpenShift 5.0.6 + Cilium 1.20.6, 2026-12-26 and 2026-12-27

| Cluster | |
|---|---|
| IS_OCP | 1 |
| HAS_CILIUM | 1 |
| CILIUM_VERSION | v1.20.6 |
| K8S_SERVER | v1.36.7 |
| SCHED_NODES | hc-worker-0 hc-worker-1 |
| CFG_kube_proxy_replacement | true |
| CFG_routing_mode | tunnel |
| CFG_tunnel_protocol | vxlan |
| CFG_enable_l2_announcements | true |
| CFG_enable_bgp_control_plane | true |
| CFG_enable_ingress_controller | true |

**189 PASS · 6 FAIL · 3 WARN · 10 SKIP · 34 INFO**

## Failures and warnings

| Suite | ID | Status | Check | Detail |
|---|---|---|---|---|
| health | H05 | WARN | cluster networkType | Other |
| ocp-routes | R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 23/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
| monitoring | M04 | FAIL | ServiceMonitors present | missing: cilium-agent cilium-operator cilium-envoy hubble  — run monitoring/install.sh scrape (human approval) |
| conformance | X02 | FAIL | openshift-tests openshift/network/third-party completed without failures | rc=1 passed=1894 failed=6 flaky=24 skipped=40; first failures: [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability cleanup / [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability collection / [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability setup / [Monitor:legacy-test-framework-invariants-alerts][bz-apiserver-auth][invariant] alert/PodSecurityViolation should not be at or above info / [sig-network] Netpol NetworkPolicy between server and client should deny ingress access to updated pod [Feature:NetworkPolicy] / [sig-network] Netpol NetworkPolicy between server and client should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed [Feature:NetworkPolicy] |
| conformance | X03 | FAIL | no [sig-network] test failed | 2 of 131 network tests failed: [sig-network] Netpol NetworkPolicy between server and client should deny ingress access to updated pod [Feature:NetworkPolicy] / [sig-network] Netpol NetworkPolicy between server and client should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed [Feature:NetworkPolicy] |
| refill (219 test pods) | U01 | WARN | hc-worker-0 can hold 500 pods | no: maxPods=250, pod IPs 20/510 used. Testing with 250 pods instead (219 test pods + 31 already there); see docs/test-coverage.md, '500 pods per node' |
| refill (219 test pods) | U03 | FAIL | IPs of the drained pods released | hc-worker-0: IPv4: 209/510 allocated from 10.132.0.0/23,  after 90s |
| refill (219 test pods) | U07 | FAIL | no Cilium container restarted | restarts went 10 -> 6 |
| refill (219 test pods) | U08 | FAIL | IPs released after the test pods are gone | hc-worker-0: IPv4: 326/510 allocated from 10.132.0.0/23,  after 90s |

## All checks

### preflight

| ID | Status | Check | Detail |
|---|---|---|---|
| P01 | PASS | tool python3 present |  |
| P01 | PASS | tool curl present |  |
| P01 | PASS | tool awk present |  |
| P01 | PASS | tool sed present |  |
| P01 | PASS | kube client | /w/tools/bin/oc (Client Version: 5.0.6) |
| P01 | PASS | tool openssl present |  |
| P01 | PASS | cilium CLI | /w/tools/bin/cilium (cilium-cli: v0.20.3 compiled with go1.27.3 on linux/arm64) |
| P01 | INFO | hubble CLI | not found (suites use the hubble binary inside the agent pods instead) |
| P02 | PASS | API reachable |  |
| P02 | PASS | cluster-admin |  |
| P03 | INFO | platform | openshift=1 k8s=v1.36.7 nodes=2 schedulable=2 |
| P03 | PASS | at least 2 schedulable nodes | hc-worker-0 hc-worker-1 |
| P04 | PASS | Cilium DaemonSet in namespace cilium | version v1.20.6 |
| P05 | INFO | features | kpr=true routing=tunnel/vxlan l2=true bgp=true ingress=true gatewayAPI=false hubble=true l7proxy=true |
| P05 | PASS | kube-proxy replacement enabled |  |
| P06 | INFO | Gateway API CRDs | backendtlspolicies(v1.5.1,standard,served:v1,v1alpha3) gatewayclasses(v1.5.1,standard,served:v1,v1beta1) gateways(v1.5.1,standard,served:v1,v1beta1) grpcroutes(v1.5.1,standard,served:v1) httproutes(v1.5.1,standard,served:v1,v1beta1) listenersets(v1.5.1,standard,served:v1) referencegrants(v1.5.1,standard,served:v1,v1beta1) tlsroutes(v1.5.1,standard,served:v1,v1alpha2,v1alpha3)  |
| P06 | INFO | Gateway API CRDs are owned by the OpenShift Ingress Operator | admission policy blocks installing/upgrading any gateway.networking.k8s.io CRD |
| P06 | INFO | GatewayClasses | none |
| P08 | INFO | REGISTRY | registry.lab.example:5000 |
| P08 | SKIP | L2 pool | L2_POOL_START/STOP empty: lb-l2 suite and LB-based ingress tests will SKIP |
| P08 | SKIP | BGP config | BGP_* empty: lb-bgp suite will SKIP |
| P09 | PASS | external client runs curl | curl 7.76.1 (aarch64-koji-linux-gnu) libcurl/7.76.1 OpenSSL/3.5.10 zlib/1.2.11 nghttp2/1.43.0 |
| P07 | PASS | image echo pulls and runs | registry.lab.example:5000/k8s-staging-gateway-api/echo-advanced:v20251204-v1.4.1 |
| P07 | PASS | image curl pulls and runs | registry.lab.example:5000/cilium/alpine-curl:v1.10.0 |
| P07 | PASS | image busybox pulls and runs | registry.lab.example:5000/library/busybox:1.38.0 |
| P07 | PASS | image netperf pulls and runs | registry.lab.example:5000/cilium/network-perf:3.22-1793546159-db4fb5f |

### health

| ID | Status | Check | Detail |
|---|---|---|---|
| H01 | PASS | cilium agents ready | 2/2 |
| H01 | PASS | one agent per node | 2 |
| H01 | PASS | cilium-operator available |  |
| H01 | PASS | cilium-envoy ready (L7 proxy, Ingress, Gateway) |  |
| H01 | PASS | hubble-relay available |  |
| H01 | INFO | cilium pod restarts (total, baseline) | 0 |
| H02 | PASS | agent status on hc-worker-0 |  |
| H03 | PASS | cluster health from hc-worker-0 | 2/2 reachable |
| H02 | PASS | agent status on hc-worker-1 |  |
| H03 | PASS | cluster health from hc-worker-1 | 2/2 reachable |
| H04 | PASS | KubeProxyReplacement active | True   [enp0s20f0u10u3    169.254.1.2 <node-ula> <link-local>, eno12399np0  <worker-0-ip> (Direct Routing)] |
| H04 | INFO | routing / masquerading | Routing: Network: Tunnel [vxlan] Host: Legacy;Masquerading: IPTables [IPv4: Enabled, IPv6: Disabled]; |
| H04 | INFO | configured MTU | 1500 |
| H05 | PASS | no kube-proxy / OVN-K / SDN DaemonSets |  |
| H05 | PASS | CNO deployKubeProxy=false |  |
| H05 | WARN | cluster networkType | Other |
| H06 | PASS | every CiliumNode has a pod CIDR |  |
| H06 | INFO | IPAM per node | hc-worker-0=IPv4: 18/510 allocated from 10.132.0.0/23; hc-worker-1=IPv4: 39/510 allocated from 10.132.2.0/23;  |
| H07 | PASS | clusteroperator network Available, not Degraded |  |
| H07 | PASS | multus DaemonSet ready |  |
| H07 | PASS | all clusteroperators healthy |  |
| H09 | INFO | external tests excluded | set CT_EXTERNAL_TARGET (+ CT_EXTERNAL_IP/OTHER_IP/CIDR) to an internal target to include them |
| H09 | PASS | cilium connectivity test | ✅ [cilium-test-1] All 63 tests (474 actions) successful, 75 tests skipped, 9 scenarios skipped.  |

### churn

| ID | Status | Check | Detail |
|---|---|---|---|
| C00 | INFO | scale | 20 pods/node x 2 nodes = 40 pods per burst |
| C90 | INFO | agent metrics (before, hc-worker-0) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 0.000043;endpoint_regeneration_time_stats_seconds scope=total status=success 3.356ms / 320.9ms / 944.4ms; |
| C01 | PASS | burst create: 40 pods Ready | 4.17s |
| C02 | PASS | every burst pod has a unique IP | 40 |
| C02 | PASS | one CiliumEndpoint per pod | 40 |
| C03 | PASS | burst delete: all pods gone | 4.81s |
| C03 | PASS | endpoints and IPs released after burst delete | released in 7.00s |
| C04 | PASS | soak cycles completed | up(s)=6.63 6.60 4.53 down(s)=4.15 4.53 4.51 |
| C04 | PASS | endpoints and IPs released after soak | released in 7.04s |
| C04 | INFO | CiliumIdentities in cluster | 51 (unused ones are garbage-collected after ~15 min) |
| C05 | PASS | network works at container start | 60/60 pods reached the ClusterIP on first try |
| C06 | PASS | rollout finished |  |
| C06 | PASS | zero failed requests during rollout | samples=192 ok=192 failed=0 failure_window=0s codes={'200': 192} |
| C07 | SKIP | density test | DENSITY_PODS_PER_NODE=0 |
| C90 | INFO | agent metrics (after, hc-worker-0) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 0.000045;endpoint_regeneration_time_stats_seconds scope=total status=success 3.985ms / 489.4ms / 957.6ms; |
| C08 | PASS | no Cilium pod restarts during churn | total=0 |
| C09 | PASS | no level=error lines in agent logs during churn |  |

### statefulset

| ID | Status | Check | Detail |
|---|---|---|---|
| S01 | PASS | all 5 StatefulSet pods Ready | 6.18s |
| S02 | PASS | <pod>.<headless-svc> reaches exactly that pod | 5/5 |
| S03 | PASS | headless service returns one A record per ready pod | 5 |
| S04 | PASS | web-1 recreated and Ready | ip 10.132.3.218 -> 10.132.3.86 |
| S04 | PASS | DNS name follows the new pod | reachable by name 12.46s after delete |
| S05 | PASS | ClusterIP balances only over the 2 remaining pods | backends=2/2 requests=60 errors=0 max_dev=10% [web-0:27 web-1:33] |
| S05 | PASS | scaled back to 5 | 2.94s |
| S05 | PASS | ClusterIP balances over all 5 pods again | backends=5/5 requests=300 errors=0 max_dev=18% [web-0:60 web-1:49 web-2:67 web-3:62 web-4:62] |
| S06 | PASS | rolling update finished |  |
| S06 | PASS | zero failed requests during StatefulSet rolling update | samples=193 ok=193 failed=0 failure_window=0s codes={'200': 193} |
| S07 | SKIP | PVC-backed StatefulSet | STS_STORAGE_CLASS empty |

### services

| ID | Status | Check | Detail |
|---|---|---|---|
| V00 | INFO | backends | be-685d6768f7-b5hbv@hc-worker-1 be-685d6768f7-wdmfp@hc-worker-1 be-685d6768f7-xhzcz@hc-worker-0  |
| V01 | PASS | ClusterIP balances from hc-worker-1 | backends=3/3 requests=300 errors=0 max_dev=14% [be-685d6768f7-b5hbv:86 be-685d6768f7-wdmfp:110 be-685d6768f7-xhzcz:104] |
| V01 | PASS | ClusterIP balances from hc-worker-0 | backends=3/3 requests=300 errors=0 max_dev=10% [be-685d6768f7-b5hbv:90 be-685d6768f7-wdmfp:106 be-685d6768f7-xhzcz:104] |
| V01 | PASS | ClusterIP balances (all clients) | backends=3/3 requests=600 errors=0 max_dev=12% [be-685d6768f7-b5hbv:176 be-685d6768f7-wdmfp:216 be-685d6768f7-xhzcz:208] |
| V02 | PASS | all requests stick to one backend | Hostname=be-685d6768f7-wdmfp  |
| V03 | PASS | only node-local backends answer | 2 nodes checked |
| V04 | PASS | NodePort 32142 answers on every node |  |
| V05 | PASS | ClusterIP from a hostNetwork pod | backends=3/3 requests=60 errors=0 max_dev=40% [be-685d6768f7-b5hbv:15 be-685d6768f7-wdmfp:17 be-685d6768f7-xhzcz:28] |
| V06 | PASS | TCP echo via ClusterIP:9090 |  |
| V06 | PASS | cluster DNS (UDP via the DNS ClusterIP) |  |
| V07 | PASS | zero failed requests while backends scale | samples=191 ok=191 failed=0 failure_window=0s codes={'200': 191} |
| V08 | PASS | 100 services created and the last one reachable | 110.82s |
| V08 | PASS | services programmed in the BPF LB map (hc-worker-0) | 100 ClusterIP frontends |

### conntrack

| ID | Status | Check | Detail |
|---|---|---|---|
| T00 | PASS | test pods Ready | 50 pods on 2 nodes |
| T01 | PASS | every pod holds 20 established TCP connections | pods=50 connections=1000 (same node 500, other node 500), after 8.19s |
| T02 | PASS | Cilium tracks every connection on the client's and the server's node | connections=1000 in the client's node table=1000 in the server's node table=1000 |
| T05 | INFO | TCP conntrack table on hc-worker-0 | 8204 entries, room for 1181032 |
| T05 | INFO | TCP conntrack table on hc-worker-1 | 196403 entries, room for 1181036 |
| T03 | PASS | no connection broke in 120s and data still flows | still open=1000/1000 |
| T04 | PASS | connections survive a Cilium agent restart | hc-worker-0: still open=1000/1000 |
| T04 | PASS | still in the conntrack tables after the agent restart | connections=1000 in the client's node table=1000 in the server's node table=1000 |

### netpol

| ID | Status | Check | Detail |
|---|---|---|---|
| N01 | PASS | baseline allowed->server | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N01 | PASS | baseline denied->server | denied -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N01 | PASS | baseline outsider->server | outsider -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N02 | PASS | deny: allowed->server (svc) | allowed -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N02 | PASS | deny: allowed->server (pod IP) | allowed -> http://10.132.3.165:8080/: no(000) |
| N02 | PASS | deny: outsider->server | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N03 | PASS | allow: allowed->server (svc) | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N03 | PASS | allow: allowed->server (pod IP) | allowed -> http://10.132.3.165:8080/: yes |
| N03 | PASS | allow: denied->server (wrong pod label) | denied -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N03 | PASS | allow: outsider->server (wrong namespace) | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N04 | PASS | TCP 9090 blocked while 8080 allowed |  |
| N05 | PASS | egress: allowed->server by name (DNS + 8080 allowed) | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N05 | PASS | egress: allowed->otherserver blocked | allowed -> http://otherserver.cil-e2e-np-other.svc:8080/: no(000) |
| N05 | PASS | DNS still resolves under egress policy | 172.31.5.238 |
| N06 | PASS | L7: GET /allowed/x -> 200 |  |
| N06 | PASS | L7: GET /denied -> 403 from Envoy |  |
| N06 | PASS | L7: POST /allowed/x -> 403 |  |
| N06 | PASS | L7 policy: outsider still blocked at L3 | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N07 | PASS | deny: outsider blocked despite allow-all | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N07 | PASS | deny: allowed client unaffected | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N08 | PASS | hubble observe shows policy drops | 8 flows |
| N09 | PASS | toFQDNs: registry.lab.example:5000 allowed |  |
| N09 | PASS | toFQDNs: in-cluster server not in policy -> blocked | allowed -> http://server.cil-e2e-np-server.svc:8080/: no(000) |

### ocp-routes

| ID | Status | Check | Detail |
|---|---|---|---|
| R00 | INFO | router access | ROUTER_IP <worker-0-ip> |
| R01 | PASS | http://web-cil-e2e-routes.apps.hc.cluster.example answers |  |
| R02 | PASS | https://secure-cil-e2e-routes.apps.hc.cluster.example (edge) answers | after 1.85s |
| R03 | PASS | route roundrobin over 3 backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-fbqg5:30 web-bd57b6477-gccf5:30 web-bd57b6477-zd4qw:30] |
| R06 | PASS | edge with Redirect: http goes to https | 302 |
| R06 | PASS | edge with Allow: http and https both answer |  |
| R06 | PASS | edge with None: https answers, http does not | http 503 |
| R07 | PASS | edge with its own certificate: the router serves that certificate | 200 web-bd57b6477-zd4qw |
| R08 | PASS | passthrough: the client gets the pod's own certificate | 200 tls-b46d75c7c-fndvx |
| R09 | PASS | re-encrypt: answers over TLS on both sides | after 1.41s |
| R09 | PASS | re-encrypt: a pod certificate the route doesn't trust is refused | 503 |
| R10 | PASS | path routing: / and /alt reach different Services |  |
| R11 | PASS | weighted split 80/20 | web=80 alt=20 of 100 |
| R12 | PASS | sticky sessions | with the cookie 1 pod, without it 3 pods |
| R13 | PASS | IP allow-list: a client that is not on the list is refused | connection closed |
| R14 | INFO | client address the pod sees | RequestHeader=X-Forwarded-For:<lab-ip> (the TCP connection itself comes from the router) |
| R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 23/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
| R05 | PASS | router reaches pods with fromEntities [host, remote-node] | 30/30 |

### capture

| ID | Status | Check | Detail |
|---|---|---|---|
| K01 | PASS | oc debug node/hc-worker-0 has tcpdump | tcpdump version 4.99.0 |
| K01 | PASS | oc debug node/hc-worker-1 has tcpdump | tcpdump version 4.99.0 |
| K01 | INFO | tcpdump on the node itself, after chroot /host | no: run it in the debug pod, without chroot |
| K02 | PASS | pod to pod across nodes, on the client's node (hc-worker-0) | 10 connections, both directions; seen on: cilium_vxlan lxcd32c96e15818  |
| K02 | PASS | pod to pod across nodes, on the server's node (hc-worker-1) | 10 connections, both directions; seen on: cilium_vxlan lxc1146d2efb347  |
| K03 | PASS | pod to pod on one node (hc-worker-0) | 20 connections, both directions; seen on: lxc04b117a80fdc lxcd32c96e15818  |
| K04 | PASS | pod packets inside the VXLAN tunnel (UDP 8472) | 60 packets from the client to the server; tunnel packets per interface: eno12399np0: 100  |
| K05 | INFO | what a request to a Service looks like in a capture | only the pod IP: Cilium replaces the ClusterIP before the packet is sent, so filter on the pod's IP |
| K06 | PASS | capture saved as a pcap file on the bastion | artifacts/capture.pcap: 200 packets, 200 between the two pods, 25724 bytes. Command: oc debug node/hc-worker-0 --no-stdin -q -- sh -c 'timeout 30 tcpdump -nn -U -w - -i any host 10.132.2.17 2>/dev/null' > capture.pcap |

### lb-l2

| ID | Status | Check | Detail |
|---|---|---|---|
| L00 | SKIP | L2 LoadBalancer | L2_POOL_START/L2_POOL_STOP not set |

### lb-bgp

| ID | Status | Check | Detail |
|---|---|---|---|
| B00 | SKIP | BGP LoadBalancer | BGP_NODES/BGP_PEERS/BGP_POOL_CIDR not set |

### ingress-gateway

| ID | Status | Check | Detail |
|---|---|---|---|
| I00 | INFO | Cilium Ingress address | <worker-0-ip>:32297 (NodePort (no LB IP: set L2_POOL_* so the ingress service gets one)) |
| I01 | PASS | Ingress /v1 -> v1 | Hostname=v1-6dd77548b5-ggdsb |
| I01 | PASS | Ingress /v2 -> v2 | Hostname=v2-784ff4f869-pbqmx |
| I02 | PASS | Ingress host b.e2e.lab.test -> v2 | Hostname=v2-784ff4f869-pbqmx |
| I02 | PASS | unknown host -> 404 |  |
| I03 | PASS | Ingress TLS https://t.e2e.lab.test terminates and routes to v1 | Hostname=v1-6dd77548b5-ggdsb |
| I03 | PASS | http://t.e2e.lab.test redirects to https (TLS host) | http 301 |
| I04 | PASS | Envoy balances /v1 over both v1 pods | backends=2/2 requests=60 errors=0 max_dev=10% [v1-6dd77548b5-65kbx:27 v1-6dd77548b5-ggdsb:33] |
| I05 | PASS | default-deny blocks Envoy -> backend | http 000 |
| I05 | PASS | fromEntities: [ingress] lets Envoy through again |  |
| G00 | SKIP | Gateway API | no usable GatewayClass: 'cilium' is missing/not Accepted (Cilium 1.20 needs Gateway API >= v1.6.1 CRDs; OpenShift 4.22 ships v1.4.1 — see AGENTS.md). Set GATEWAY_CLASS to test another implementation |

### monitoring

| ID | Status | Check | Detail |
|---|---|---|---|
| M01 | PASS | agent metrics | prometheus-serve-addr=:9962 |
| M01 | PASS | operator metrics | :9963 |
| M01 | PASS | hubble metrics | dns:labelsContext=source_namespace,destination_namespace drop:labelsContext=source_namespace,destination_namespace tcp:labelsContext=source_namespace,destination_namespace flow:labelsContext=source_namespace,destination_namespace port-distribution:labelsContext=source_namespace,destination_namespace icmp:labelsContext=source_namespace,destination_namespace httpV2:exemplars=true;labelsContext=source_ip,source_namespace,source_workload,destination_ip,destination_namespace,destination_workload,traffic_direction |
| M02 | PASS | agent :9962 on hc-worker-0 | 1897 samples |
| M02 | PASS | operator :9963 | 278 samples |
| M02 | PASS | hubble :9965 on hc-worker-0 | 466 samples |
| M02 | PASS | envoy :9964 on hc-worker-0 | 3232 samples |
| M03 | PASS | Services with endpoints: cilium-agent cilium-operator hubble-metrics cilium-envoy |  |
| M04 | FAIL | ServiceMonitors present | missing: cilium-agent cilium-operator cilium-envoy hubble  — run monitoring/install.sh scrape (human approval) |

### perf

| ID | Status | Check | Detail |
|---|---|---|---|
| F01 | PASS | cilium connectivity perf completed | results: artifacts/perf/ |
| F02 | PASS | pod to pod on the same node measured | one stream 11140 Mbit/s, several streams 43972 Mbit/s, 40225 requests/s on one connection (p99 32 us), 12087 new connections/s |
| F03 | PASS | pod to pod across nodes measured | one stream 22700 Mbit/s, several streams 22723 Mbit/s, 19607 requests/s on one connection (p99 56 us), 5749 new connections/s |
| F04 | INFO | what the pod network costs, same-node | pods reach 45% of the node's own single-stream bandwidth and 106% of its request rate |
| F04 | INFO | what the pod network costs, other-node | pods reach 96% of the node's own single-stream bandwidth and 90% of its request rate |

### conformance

| ID | Status | Check | Detail |
|---|---|---|---|
| X00 | INFO | tests image | quay.io/openshift-release-dev/ocp-v5.0-art-dev@sha256:6697a14b97f700484e5c414905dbbcb1d74e931fd95b710d3ecd237ece94ef2f |
| X00 | INFO | disconnected inputs | networkType=Other, 3 IDMS/ICSP mirror rules, 2 extra CA certificates, test images from registry.lab.example:5000/cil-e2e/community-e2e-images |
| X01 | INFO | openshift-tests workaround | trusted the cluster's extra registry CA (SSL_CERT_DIR) |
| X01 | INFO | openshift-tests workaround | rewrote image-references to the IDMS/ICSP mirrors |
| X01 | INFO | openshift-tests workaround | replaced ovn-kubernetes-tests-ext (panics without OVN-Kubernetes node annotations; networkType=Other) by an empty extension |
| X01 | PASS | openshift-tests lists the suite's tests | openshift/network/third-party: 77 tests |
| X02 | INFO | openshift-tests results | passed=1894 failed=6 flaky=24 skipped=40 in 12 min |
| X02 | FAIL | openshift-tests openshift/network/third-party completed without failures | rc=1 passed=1894 failed=6 flaky=24 skipped=40; first failures: [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability cleanup / [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability collection / [Monitor:apiserver-incluster-availability][Jira:"kube-apiserver"] monitor test apiserver-incluster-availability setup / [Monitor:legacy-test-framework-invariants-alerts][bz-apiserver-auth][invariant] alert/PodSecurityViolation should not be at or above info / [sig-network] Netpol NetworkPolicy between server and client should deny ingress access to updated pod [Feature:NetworkPolicy] / [sig-network] Netpol NetworkPolicy between server and client should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed [Feature:NetworkPolicy] |
| X03 | FAIL | no [sig-network] test failed | 2 of 131 network tests failed: [sig-network] Netpol NetworkPolicy between server and client should deny ingress access to updated pod [Feature:NetworkPolicy] / [sig-network] Netpol NetworkPolicy between server and client should ensure an IP overlapping both IPBlock.CIDR and IPBlock.Except is allowed [Feature:NetworkPolicy] |

### disruption (with reboot, 2026-12-26)

| ID | Status | Check | Detail |
|---|---|---|---|
| D00 | PASS | test workload Ready | web x4 (PDB maxUnavailable 1), one client per node |
| D01 | PASS | agent on hc-worker-0 Ready again | 14.31s |
| D01 | PASS | traffic from hc-worker-1 while the agent on hc-worker-0 restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |
| D01 | PASS | traffic from hc-worker-0 while the agent on hc-worker-0 restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |
| D01 | PASS | agent on hc-worker-1 Ready again | 14.28s |
| D01 | PASS | traffic from hc-worker-1 while the agent on hc-worker-1 restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |
| D01 | PASS | traffic from hc-worker-0 while the agent on hc-worker-1 restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |
| D02 | PASS | operator Ready again | 5.56s |
| D02 | PASS | Service reaches all 6 backends after the operator restart | backends=6/6 requests=300 errors=0 max_dev=14% [web-bd57b6477-4k2xz:45 web-bd57b6477-89xs4:46 web-bd57b6477-d88hh:49 web-bd57b6477-rsqng:56 web-bd57b6477-v7zpj:57 web-bd57b6477-zkf8l:47] |
| D03 | PASS | hc-worker-0 drained | 160.36s |
| D03 | PASS | traffic while hc-worker-0 drains | samples=1155 ok=1155 failed=0 failure_window=0s codes={'200': 1155} |
| D03 | PASS | web pods moved off hc-worker-0 and Ready | 4 pods |
| D04 | PASS | hc-worker-0 back Ready after reboot | 197.34s |
| D04 | PASS | Cilium agent Ready on hc-worker-0 | 9.06s after the node |
| D04 | PASS | cilium-dbg status on hc-worker-0 | OK |
| D04 | PASS | pod CIDR of hc-worker-0 unchanged | 10.132.0.0/23 |
| D05 | PASS | from hc-worker-0 to the ClusterIP | 20/20 |
| D05 | PASS | from another node to a new pod on hc-worker-0 | 20/20 |
| D06 | SKIP | watch during an upgrade | DISRUPT_WATCH_MINUTES=0 |

### disruption (no reboot, 2026-12-27)

| ID | Status | Check | Detail |
|---|---|---|---|
| D00 | PASS | test workload Ready | web x4 (PDB maxUnavailable 1), one client per node |
| D01 | PASS | agent on hc-worker-0 Ready again | 13.08s |
| D01 | PASS | traffic from hc-worker-0 while the agent on hc-worker-0 restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |
| D01 | PASS | traffic from hc-worker-1 while the agent on hc-worker-0 restarts | samples=430 ok=430 failed=0 failure_window=0s codes={'200': 430} |
| D01 | PASS | agent on hc-worker-1 Ready again | 17.25s |
| D01 | PASS | traffic from hc-worker-0 while the agent on hc-worker-1 restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |
| D01 | PASS | traffic from hc-worker-1 while the agent on hc-worker-1 restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |
| D02 | PASS | operator Ready again | 7.03s |
| D02 | PASS | Service reaches all 6 backends after the operator restart | backends=6/6 requests=300 errors=0 max_dev=36% [web-bd57b6477-ccn54:39 web-bd57b6477-cnf5p:68 web-bd57b6477-h29nn:65 web-bd57b6477-ppvlc:53 web-bd57b6477-q67fh:32 web-bd57b6477-rxshg:43] |
| D03 | PASS | hc-worker-0 drained | 162.47s |
| D03 | PASS | traffic while hc-worker-0 drains | samples=1158 ok=1158 failed=0 failure_window=0s codes={'200': 1158} |
| D03 | PASS | web pods moved off hc-worker-0 and Ready | 4 pods |
| D04 | SKIP | node reboot | DISRUPT_REBOOT=0 |
| D05 | PASS | from hc-worker-0 to the ClusterIP | 20/20 |
| D05 | PASS | from another node to a new pod on hc-worker-0 | 20/20 |
| D06 | SKIP | watch during an upgrade | DISRUPT_WATCH_MINUTES=0 |

### refill (219 test pods)

| ID | Status | Check | Detail |
|---|---|---|---|
| U01 | WARN | hc-worker-0 can hold 500 pods | no: maxPods=250, pod IPs 20/510 used. Testing with 250 pods instead (219 test pods + 31 already there); see docs/test-coverage.md, '500 pods per node' |
| U02 | PASS | hc-worker-0 filled: 219 pods Ready | 101.72s |
| U03 | PASS | hc-worker-0 drained: all 219 test pods left it | 203.03s |
| U03 | FAIL | IPs of the drained pods released | hc-worker-0: IPv4: 209/510 allocated from 10.132.0.0/23,  after 90s |
| U04 | PASS | all 219 pods are back on hc-worker-0 and Ready after the uncordon | 209.17s |
| U05 | PASS | every pod has its own IP and answers from another node | 219/219 |
| U05 | PASS | the network worked at the first try in every pod | 219 pods |
| U06 | PASS | traffic between the other nodes while hc-worker-0 drains and refills | samples=2598 ok=2598 failed=0 failure_window=0s codes={'200': 2598} |
| U07 | FAIL | no Cilium container restarted | restarts went 10 -> 6 |
| U07 | INFO | pod IPs in use when hc-worker-0 is full | IPv4: 326/510 allocated from 10.132.0.0/23 |
| U08 | FAIL | IPs released after the test pods are gone | hc-worker-0: IPv4: 326/510 allocated from 10.132.0.0/23,  after 90s |

### refill (101 test pods)

| ID | Status | Check | Detail |
|---|---|---|---|
| U01 | PASS | hc-worker-0 can hold 130 pods | maxPods=250, pod IPs=510: 101 test pods + 29 already there |
| U02 | PASS | hc-worker-0 filled: 101 pods Ready | 19.13s |
| U03 | PASS | hc-worker-0 drained: all 101 test pods left it | 174.63s |
| U03 | PASS | IPs of the drained pods released | hc-worker-0, 5.46s |
| U04 | PASS | all 101 pods are back on hc-worker-0 and Ready after the uncordon | 16.24s |
| U05 | PASS | every pod has its own IP and answers from another node | 101/101 |
| U05 | PASS | the network worked at the first try in every pod | 101 pods |
| U06 | PASS | traffic between the other nodes while hc-worker-0 drains and refills | samples=999 ok=999 failed=0 failure_window=0s codes={'200': 999} |
| U07 | PASS | no Cilium container restarted |  |
| U07 | INFO | pod IPs in use when hc-worker-0 is full | IPv4: 119/510 allocated from 10.132.0.0/23 |
| U08 | PASS | IPs released after the test pods are gone | hc-worker-0, 5.66s |
| U07 | PASS | Multus did not restart |  |

## Metrics

| Suite | ID | Metric | Value | Unit |
|---|---|---|---|---|
| churn | C01 | burst_create_wall | 4.17 | s |
| churn | C01 | burst_create_rate | 9.6 | pods/s |
| churn | C01 | create_to_scheduled_s | n=40 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C01 | scheduled_to_network_ready_s | n=40 p50=2.00s p90=2.00s p99=2.00s max=2.00s mean=1.70s |  |
| churn | C01 | scheduled_to_container_start_s | n=40 p50=2.00s p90=2.00s p99=2.00s max=2.00s mean=1.88s |  |
| churn | C01 | create_to_ready_s | n=40 p50=2.00s p90=2.00s p99=2.00s max=2.00s mean=1.88s |  |
| churn | C03 | burst_delete_wall | 4.81 | s |
| churn | C04 | soak_up | n=3 p50=6.60 p90=6.62 p99=6.63 max=6.63 mean=5.92 | s |
| churn | C04 | soak_down | n=3 p50=4.51 p90=4.53 p99=4.53 max=4.53 mean=4.40 | s |
| churn | C05 | job_wall | 14.13 | s |
| churn | C05 | create_to_scheduled_s | n=60 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C05 | scheduled_to_network_ready_s | n=0 |  |
| churn | C05 | scheduled_to_container_start_s | n=60 p50=2.00s p90=2.00s p99=2.00s max=2.00s mean=1.57s |  |
| churn | C05 | create_to_ready_s | n=0 |  |
| churn | C06 | zero_failed_requests_during_rollout | samples=192 ok=192 failed=0 failure_window=0s codes={'200': 192} |  |
| statefulset | S01 | sts_create_wall | 6.20 | s |
| statefulset | S01 | create_to_scheduled_s | n=5 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| statefulset | S01 | scheduled_to_network_ready_s | n=5 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| statefulset | S01 | scheduled_to_container_start_s | n=5 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| statefulset | S01 | create_to_ready_s | n=5 p50=1.00s p90=1.00s p99=1.00s max=1.00s mean=1.00s |  |
| statefulset | S04 | pod_replace_ready | 9.65 | s |
| statefulset | S04 | pod_replace_reachable_by_name | 12.48 | s |
| statefulset | S05 | ClusterIP_balances_only_over_the_2_remaining_pods | backends=2/2 requests=60 errors=0 max_dev=10% [web-0:27 web-1:33] |  |
| statefulset | S05 | ClusterIP_balances_over_all_5_pods_again | backends=5/5 requests=300 errors=0 max_dev=18% [web-0:60 web-1:49 web-2:67 web-3:62 web-4:62] |  |
| statefulset | S06 | zero_failed_requests_during_StatefulSet_rolling_update | samples=193 ok=193 failed=0 failure_window=0s codes={'200': 193} |  |
| services | V01 | ClusterIP_balances_from_hc-worker-1 | backends=3/3 requests=300 errors=0 max_dev=14% [be-685d6768f7-b5hbv:86 be-685d6768f7-wdmfp:110 be-685d6768f7-xhzcz:104] |  |
| services | V01 | ClusterIP_balances_from_hc-worker-0 | backends=3/3 requests=300 errors=0 max_dev=10% [be-685d6768f7-b5hbv:90 be-685d6768f7-wdmfp:106 be-685d6768f7-xhzcz:104] |  |
| services | V01 | ClusterIP_balances_(all_clients) | backends=3/3 requests=600 errors=0 max_dev=12% [be-685d6768f7-b5hbv:176 be-685d6768f7-wdmfp:216 be-685d6768f7-xhzcz:208] |  |
| services | V05 | ClusterIP_from_a_hostNetwork_pod | backends=3/3 requests=60 errors=0 max_dev=40% [be-685d6768f7-b5hbv:15 be-685d6768f7-wdmfp:17 be-685d6768f7-xhzcz:28] |  |
| services | V07 | zero_failed_requests_while_backends_scale | samples=191 ok=191 failed=0 failure_window=0s codes={'200': 191} |  |
| services | V08 | svc_create_to_last_reachable | 110.80 | s |
| services | V08 | svc_delete | 60.05 | s |
| conntrack | T05 | ct_tcp_entries_hc-worker-0 | 8204 | of 1181032 |
| conntrack | T05 | ct_tcp_entries_hc-worker-1 | 196403 | of 1181036 |
| netpol | N02 | policy_deny_propagation | 4.52 | s |
| netpol | N03 | policy_allow_propagation | 3.89 | s |
| ocp-routes | R03 | route_roundrobin_over_3_backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-fbqg5:30 web-bd57b6477-gccf5:30 web-bd57b6477-zd4qw:30] |  |
| ingress-gateway | I04 | Envoy_balances_/v1_over_both_v1_pods | backends=2/2 requests=60 errors=0 max_dev=10% [v1-6dd77548b5-65kbx:27 v1-6dd77548b5-ggdsb:33] |  |
| perf | F01 | pod-to-pod same-node TCP_CRR | 12087 | op/s |
| perf | F01 | pod-to-pod same-node TCP_CRR p99 | 134 | us |
| perf | F01 | pod-to-pod same-node TCP_RR | 40225 | op/s |
| perf | F01 | pod-to-pod same-node TCP_RR p99 | 32 | us |
| perf | F01 | host-to-host same-node TCP_CRR | 13414 | op/s |
| perf | F01 | host-to-host same-node TCP_CRR p99 | 103 | us |
| perf | F01 | host-to-host same-node TCP_RR | 37803 | op/s |
| perf | F01 | host-to-host same-node TCP_RR p99 | 32 | us |
| perf | F01 | pod-to-pod other-node TCP_CRR | 5749 | op/s |
| perf | F01 | pod-to-pod other-node TCP_CRR p99 | 270 | us |
| perf | F01 | pod-to-pod other-node TCP_RR | 19607 | op/s |
| perf | F01 | pod-to-pod other-node TCP_RR p99 | 56 | us |
| perf | F01 | host-to-host other-node TCP_CRR | 6927 | op/s |
| perf | F01 | host-to-host other-node TCP_CRR p99 | 242 | us |
| perf | F01 | host-to-host other-node TCP_RR | 21805 | op/s |
| perf | F01 | host-to-host other-node TCP_RR p99 | 53 | us |
| perf | F01 | pod-to-pod same-node TCP_STREAM | 11140 | Mbit/s |
| perf | F01 | pod-to-pod same-node TCP_STREAM_MULTI | 43972 | Mbit/s |
| perf | F01 | host-to-host same-node TCP_STREAM | 24748 | Mbit/s |
| perf | F01 | host-to-host same-node TCP_STREAM_MULTI | 100730 | Mbit/s |
| perf | F01 | pod-to-pod other-node TCP_STREAM | 22700 | Mbit/s |
| perf | F01 | pod-to-pod other-node TCP_STREAM_MULTI | 22723 | Mbit/s |
| perf | F01 | host-to-host other-node TCP_STREAM | 23531 | Mbit/s |
| perf | F01 | host-to-host other-node TCP_STREAM_MULTI | 23537 | Mbit/s |
| conformance | X01 | tests_in_suite | 77 |  |
| conformance | X02 | run_duration | 769 | s |
| conformance | X02 | results | passed=1894 failed=6 flaky=24 skipped=40 |  |
| disruption (with reboot, 2026-12-26) | D01 | agent_restart_ready_hc-worker-0 | 14.34 | s |
| disruption (with reboot, 2026-12-26) | D01 | traffic_from_hc-worker-1_while_the_agent_on_hc-worker-0_restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |  |
| disruption (with reboot, 2026-12-26) | D01 | traffic_from_hc-worker-0_while_the_agent_on_hc-worker-0_restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |  |
| disruption (with reboot, 2026-12-26) | D01 | agent_restart_ready_hc-worker-1 | 14.30 | s |
| disruption (with reboot, 2026-12-26) | D01 | traffic_from_hc-worker-1_while_the_agent_on_hc-worker-1_restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |  |
| disruption (with reboot, 2026-12-26) | D01 | traffic_from_hc-worker-0_while_the_agent_on_hc-worker-1_restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |  |
| disruption (with reboot, 2026-12-26) | D02 | Service_reaches_all_6_backends_after_the_operator_restart | backends=6/6 requests=300 errors=0 max_dev=14% [web-bd57b6477-4k2xz:45 web-bd57b6477-89xs4:46 web-bd57b6477-d88hh:49 web-bd57b6477-rsqng:56 web-bd57b6477-v7zpj:57 web-bd57b6477-zkf8l:47] |  |
| disruption (with reboot, 2026-12-26) | D03 | drain_seconds | 160.39 | s |
| disruption (with reboot, 2026-12-26) | D03 | traffic_while_hc-worker-0_drains | samples=1155 ok=1155 failed=0 failure_window=0s codes={'200': 1155} |  |
| disruption (with reboot, 2026-12-26) | D04 | reboot_to_ready | 197.36 | s |
| disruption (no reboot, 2026-12-27) | D01 | agent_restart_ready_hc-worker-0 | 13.11 | s |
| disruption (no reboot, 2026-12-27) | D01 | traffic_from_hc-worker-0_while_the_agent_on_hc-worker-0_restarts | samples=434 ok=434 failed=0 failure_window=0s codes={'200': 434} |  |
| disruption (no reboot, 2026-12-27) | D01 | traffic_from_hc-worker-1_while_the_agent_on_hc-worker-0_restarts | samples=430 ok=430 failed=0 failure_window=0s codes={'200': 430} |  |
| disruption (no reboot, 2026-12-27) | D01 | agent_restart_ready_hc-worker-1 | 17.28 | s |
| disruption (no reboot, 2026-12-27) | D01 | traffic_from_hc-worker-0_while_the_agent_on_hc-worker-1_restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |  |
| disruption (no reboot, 2026-12-27) | D01 | traffic_from_hc-worker-1_while_the_agent_on_hc-worker-1_restarts | samples=433 ok=433 failed=0 failure_window=0s codes={'200': 433} |  |
| disruption (no reboot, 2026-12-27) | D02 | Service_reaches_all_6_backends_after_the_operator_restart | backends=6/6 requests=300 errors=0 max_dev=36% [web-bd57b6477-ccn54:39 web-bd57b6477-cnf5p:68 web-bd57b6477-h29nn:65 web-bd57b6477-ppvlc:53 web-bd57b6477-q67fh:32 web-bd57b6477-rxshg:43] |  |
| disruption (no reboot, 2026-12-27) | D03 | drain_seconds | 162.49 | s |
| disruption (no reboot, 2026-12-27) | D03 | traffic_while_hc-worker-0_drains | samples=1158 ok=1158 failed=0 failure_window=0s codes={'200': 1158} |  |
| refill (219 test pods) | U02 | fill_seconds_hc-worker-0 | 101.72 | s |
| refill (219 test pods) | U03 | drain_seconds_hc-worker-0 | 203.05 | s |
| refill (219 test pods) | U04 | refill_seconds_hc-worker-0 | 209.17 | s |
| refill (219 test pods) | U04 | refill_rate_hc-worker-0 | 1.0 | pods/s |
| refill (219 test pods) | U04 | scheduled_to_network_ready_s_hc-worker-0 | n=219 p50=123.00s p90=146.00s p99=201.00s max=205.00s mean=132.43s |  |
| refill (219 test pods) | U04 | scheduled_to_container_start_s_hc-worker-0 | n=219 p50=126.00s p90=149.00s p99=201.00s max=205.00s mean=134.23s |  |
| refill (219 test pods) | U06 | traffic_between_the_other_nodes_while_hc-worker-0_drains_and_refills | samples=2598 ok=2598 failed=0 failure_window=0s codes={'200': 2598} |  |
| refill (101 test pods) | U02 | fill_seconds_hc-worker-0 | 19.13 | s |
| refill (101 test pods) | U03 | drain_seconds_hc-worker-0 | 174.65 | s |
| refill (101 test pods) | U04 | refill_seconds_hc-worker-0 | 16.24 | s |
| refill (101 test pods) | U04 | refill_rate_hc-worker-0 | 6.2 | pods/s |
| refill (101 test pods) | U04 | scheduled_to_network_ready_s_hc-worker-0 | n=101 p50=8.00s p90=13.00s p99=15.00s max=15.00s mean=7.37s |  |
| refill (101 test pods) | U04 | scheduled_to_container_start_s_hc-worker-0 | n=101 p50=8.00s p90=14.00s p99=15.00s max=15.00s mean=7.61s |  |
| refill (101 test pods) | U06 | traffic_between_the_other_nodes_while_hc-worker-0_drains_and_refills | samples=999 ok=999 failed=0 failure_window=0s codes={'200': 999} |  |
