# Cilium E2E report: UPI cluster, OpenShift 5.0.6 + Cilium 1.20.6, 2026-12-26 and 2026-12-27

| Cluster | |
|---|---|
| IS_OCP | 1 |
| HAS_CILIUM | 1 |
| CILIUM_VERSION | v1.20.6 |
| K8S_SERVER | v1.36.7 |
| SCHED_NODES | master-0.cluster.example worker-0.cluster.example |
| CFG_kube_proxy_replacement | true |
| CFG_routing_mode | tunnel |
| CFG_tunnel_protocol | vxlan |
| CFG_enable_l2_announcements | true |
| CFG_enable_bgp_control_plane | true |
| CFG_enable_ingress_controller | true |

**138 PASS · 2 FAIL · 1 WARN · 5 SKIP · 26 INFO**

## Failures and warnings

| Suite | ID | Status | Check | Detail |
|---|---|---|---|---|
| health | H09 | FAIL | cilium connectivity test | rc=1 ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped: [cilium-test-1] 1 tests failed  — see artifacts/connectivity-test.log; failing tests:   ❌ Non-zero (3) restart count of ocp/cilium/hubble-relay-67fd86d474-chxhd (hubble-relay) must be investigated ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped:  |
| ocp-routes | R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 28/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
| monitoring | M04 | FAIL | ServiceMonitors present | missing: cilium-agent cilium-operator cilium-envoy hubble  — run monitoring/install.sh scrape (human approval) |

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
| P03 | PASS | at least 2 schedulable nodes | master-0.cluster.example worker-0.cluster.example |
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
| H01 | INFO | cilium pod restarts (total, baseline) | 11 |
| H02 | PASS | agent status on master-0.cluster.example |  |
| H03 | PASS | cluster health from master-0.cluster.example | 2/2 reachable |
| H02 | PASS | agent status on worker-0.cluster.example |  |
| H03 | PASS | cluster health from worker-0.cluster.example | 2/2 reachable |
| H04 | PASS | KubeProxyReplacement active | True   [enp0s20f0u10u3    169.254.1.2 <node-ula> <link-local>, eno12399np0  <master-0-ip> (Direct Routing)] |
| H04 | INFO | routing / masquerading | Routing: Network: Tunnel [vxlan] Host: Legacy;Masquerading: IPTables [IPv4: Enabled, IPv6: Disabled]; |
| H04 | INFO | configured MTU | 1500 |
| H05 | PASS | no kube-proxy / OVN-K / SDN DaemonSets |  |
| H05 | PASS | CNO deployKubeProxy=false |  |
| H05 | PASS | cluster networkType | Cilium |
| H06 | PASS | every CiliumNode has a pod CIDR |  |
| H06 | INFO | IPAM per node | master-0.cluster.example=IPv4: 79/510 allocated from 10.128.0.0/23; worker-0.cluster.example=IPv4: 55/510 allocated from 10.128.2.0/23;  |
| H07 | PASS | clusteroperator network Available, not Degraded |  |
| H07 | PASS | multus DaemonSet ready |  |
| H07 | PASS | all clusteroperators healthy |  |
| H09 | INFO | external tests excluded | set CT_EXTERNAL_TARGET (+ CT_EXTERNAL_IP/OTHER_IP/CIDR) to an internal target to include them |
| H09 | FAIL | cilium connectivity test | rc=1 ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped: [cilium-test-1] 1 tests failed  — see artifacts/connectivity-test.log; failing tests:   ❌ Non-zero (3) restart count of ocp/cilium/hubble-relay-67fd86d474-chxhd (hubble-relay) must be investigated ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped:  |

### churn

| ID | Status | Check | Detail |
|---|---|---|---|
| C00 | INFO | scale | 20 pods/node x 2 nodes = 40 pods per burst |
| C90 | INFO | agent metrics (before, master-0.cluster.example) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 0.137608;endpoint_regeneration_time_stats_seconds scope=total status=success 8.855ms / 82.42ms / 530.2ms; |
| C01 | PASS | burst create: 40 pods Ready | 12.56s |
| C02 | PASS | every burst pod has a unique IP | 40 |
| C02 | PASS | one CiliumEndpoint per pod | 40 |
| C03 | PASS | burst delete: all pods gone | 8.07s |
| C03 | PASS | endpoints and IPs released after burst delete | released in 29.74s |
| C04 | PASS | soak cycles completed | up(s)=19.76 11.56 16.52 down(s)=8.19 9.42 13.96 |
| C04 | PASS | endpoints and IPs released after soak | released in 20.32s |
| C04 | INFO | CiliumIdentities in cluster | 217 (unused ones are garbage-collected after ~15 min) |
| C05 | PASS | network works at container start | 60/60 pods reached the ClusterIP on first try |
| C06 | PASS | rollout finished |  |
| C06 | PASS | zero failed requests during rollout | samples=187 ok=187 failed=0 failure_window=0s codes={'200': 187} |
| C07 | SKIP | density test | DENSITY_PODS_PER_NODE=0 |
| C90 | INFO | agent metrics (after, master-0.cluster.example) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 2.706393;endpoint_regeneration_time_stats_seconds scope=total status=success 8.86ms / 82.51ms / 545.4ms; |
| C08 | PASS | no Cilium pod restarts during churn | total=20 |
| C09 | PASS | no level=error lines in agent logs during churn |  |

### statefulset

| ID | Status | Check | Detail |
|---|---|---|---|
| S01 | PASS | all 5 StatefulSet pods Ready | 6.70s |
| S02 | PASS | <pod>.<headless-svc> reaches exactly that pod | 5/5 |
| S03 | PASS | headless service returns one A record per ready pod | 5 |
| S04 | PASS | web-1 recreated and Ready | ip 10.128.3.164 -> 10.128.3.214 |
| S04 | PASS | DNS name follows the new pod | reachable by name 12.04s after delete |
| S05 | PASS | ClusterIP balances only over the 2 remaining pods | backends=2/2 requests=60 errors=0 max_dev=27% [web-0:22 web-1:38] |
| S05 | PASS | scaled back to 5 | 3.32s |
| S05 | PASS | ClusterIP balances over all 5 pods again | backends=5/5 requests=300 errors=0 max_dev=20% [web-0:58 web-1:68 web-2:48 web-3:65 web-4:61] |
| S06 | PASS | rolling update finished |  |
| S06 | PASS | zero failed requests during StatefulSet rolling update | samples=191 ok=191 failed=0 failure_window=0s codes={'200': 191} |
| S07 | PASS | PVC data survives pod replacement | boots=2 |

### services

| ID | Status | Check | Detail |
|---|---|---|---|
| V00 | INFO | backends | be-685d6768f7-5nsbz@master-0.cluster.example be-685d6768f7-dssg5@master-0.cluster.example be-685d6768f7-gvjqx@worker-0.cluster.example  |
| V01 | PASS | ClusterIP balances from worker-0.cluster.example | backends=3/3 requests=300 errors=0 max_dev=9% [be-685d6768f7-5nsbz:107 be-685d6768f7-dssg5:91 be-685d6768f7-gvjqx:102] |
| V01 | PASS | ClusterIP balances from master-0.cluster.example | backends=3/3 requests=300 errors=0 max_dev=16% [be-685d6768f7-5nsbz:89 be-685d6768f7-dssg5:116 be-685d6768f7-gvjqx:95] |
| V01 | PASS | ClusterIP balances (all clients) | backends=3/3 requests=600 errors=0 max_dev=4% [be-685d6768f7-5nsbz:196 be-685d6768f7-dssg5:207 be-685d6768f7-gvjqx:197] |
| V02 | PASS | all requests stick to one backend | Hostname=be-685d6768f7-gvjqx  |
| V03 | PASS | only node-local backends answer | 2 nodes checked |
| V04 | PASS | NodePort 31061 answers on every node |  |
| V05 | PASS | ClusterIP from a hostNetwork pod | backends=3/3 requests=60 errors=0 max_dev=30% [be-685d6768f7-5nsbz:21 be-685d6768f7-dssg5:14 be-685d6768f7-gvjqx:25] |
| V06 | PASS | TCP echo via ClusterIP:9090 |  |
| V06 | PASS | cluster DNS (UDP via the DNS ClusterIP) |  |
| V07 | PASS | zero failed requests while backends scale | samples=190 ok=190 failed=0 failure_window=0s codes={'200': 190} |
| V08 | PASS | 100 services created and the last one reachable | 89.96s |
| V08 | PASS | services programmed in the BPF LB map (master-0.cluster.example) | 100 ClusterIP frontends |

### conntrack

| ID | Status | Check | Detail |
|---|---|---|---|
| T00 | PASS | test pods Ready | 50 pods on 2 nodes |
| T01 | PASS | every pod holds 20 established TCP connections | pods=50 connections=1000 (same node 500, other node 500), after 7.53s |
| T02 | PASS | Cilium tracks every connection on the client's and the server's node | connections=1000 in the client's node table=1000 in the server's node table=1000 |
| T05 | INFO | TCP conntrack table on master-0.cluster.example | 83622 entries, room for 1180618 |
| T05 | INFO | TCP conntrack table on worker-0.cluster.example | 23917 entries, room for 1181032 |
| T03 | PASS | no connection broke in 120s and data still flows | still open=1000/1000 |
| T04 | SKIP | connections survive a Cilium agent restart | ALLOW_DISRUPTIVE=0 |

### netpol

| ID | Status | Check | Detail |
|---|---|---|---|
| N01 | PASS | baseline allowed->server | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N01 | PASS | baseline denied->server | denied -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N01 | PASS | baseline outsider->server | outsider -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N02 | PASS | deny: allowed->server (svc) | allowed -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N02 | PASS | deny: allowed->server (pod IP) | allowed -> http://10.128.0.38:8080/: no(000) |
| N02 | PASS | deny: outsider->server | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N03 | PASS | allow: allowed->server (svc) | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N03 | PASS | allow: allowed->server (pod IP) | allowed -> http://10.128.0.38:8080/: yes |
| N03 | PASS | allow: denied->server (wrong pod label) | denied -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N03 | PASS | allow: outsider->server (wrong namespace) | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N04 | PASS | TCP 9090 blocked while 8080 allowed |  |
| N05 | PASS | egress: allowed->server by name (DNS + 8080 allowed) | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N05 | PASS | egress: allowed->otherserver blocked | allowed -> http://otherserver.cil-e2e-np-other.svc:8080/: no(000) |
| N05 | PASS | DNS still resolves under egress policy | 172.30.205.106 |
| N06 | PASS | L7: GET /allowed/x -> 200 |  |
| N06 | PASS | L7: GET /denied -> 403 from Envoy |  |
| N06 | PASS | L7: POST /allowed/x -> 403 |  |
| N06 | PASS | L7 policy: outsider still blocked at L3 | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N07 | PASS | deny: outsider blocked despite allow-all | outsider -> http://server.cil-e2e-np-server.svc:8080/: no(000) |
| N07 | PASS | deny: allowed client unaffected | allowed -> http://server.cil-e2e-np-server.svc:8080/: yes |
| N08 | PASS | hubble observe shows policy drops | 4 flows |
| N09 | PASS | toFQDNs: registry.lab.example:5000 allowed |  |
| N09 | PASS | toFQDNs: in-cluster server not in policy -> blocked | allowed -> http://server.cil-e2e-np-server.svc:8080/: no(000) |

### ocp-routes

| ID | Status | Check | Detail |
|---|---|---|---|
| R00 | INFO | router access | ROUTER_IP <lab-ip> |
| R01 | PASS | http://web-cil-e2e-routes.apps.cluster.example answers |  |
| R02 | PASS | https://secure-cil-e2e-routes.apps.cluster.example (edge) answers | after 1.31s |
| R03 | PASS | route roundrobin over 3 backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-68pqx:30 web-bd57b6477-74ktx:30 web-bd57b6477-wwqx6:30] |
| R06 | PASS | edge with Redirect: http goes to https | 302 |
| R06 | PASS | edge with Allow: http and https both answer |  |
| R06 | PASS | edge with None: https answers, http does not | http 503 |
| R07 | PASS | edge with its own certificate: the router serves that certificate | 200 web-bd57b6477-wwqx6 |
| R08 | PASS | passthrough: the client gets the pod's own certificate | 200 tls-b46d75c7c-w8bv9 |
| R09 | PASS | re-encrypt: answers over TLS on both sides | after 5.57s |
| R09 | PASS | re-encrypt: a pod certificate the route doesn't trust is refused | 503 |
| R10 | PASS | path routing: / and /alt reach different Services |  |
| R11 | PASS | weighted split 80/20 | web=80 alt=20 of 100 |
| R12 | PASS | sticky sessions | with the cookie 1 pod, without it 3 pods |
| R13 | PASS | IP allow-list: a client that is not on the list is refused | connection closed |
| R14 | INFO | client address the pod sees | RequestHeader=X-Forwarded-For:<lab-ip> (the TCP connection itself comes from the router) |
| R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 28/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
| R05 | PASS | router reaches pods with fromEntities [host, remote-node] | 30/30 |

### capture

| ID | Status | Check | Detail |
|---|---|---|---|
| K01 | PASS | oc debug node/master-0.cluster.example has tcpdump | tcpdump version 4.99.0 |
| K01 | PASS | oc debug node/worker-0.cluster.example has tcpdump | tcpdump version 4.99.0 |
| K01 | INFO | tcpdump on the node itself, after chroot /host | no: run it in the debug pod, without chroot |
| K02 | PASS | pod to pod across nodes, on the client's node (master-0.cluster.example) | 10 connections, both directions; seen on: cilium_vxlan lxc179aa063cca4  |
| K02 | PASS | pod to pod across nodes, on the server's node (worker-0.cluster.example) | 10 connections, both directions; seen on: cilium_vxlan lxc0f41fc56ee27  |
| K03 | PASS | pod to pod on one node (master-0.cluster.example) | 20 connections, both directions; seen on: lxc179aa063cca4 lxc9d299cc153ac  |
| K04 | PASS | pod packets inside the VXLAN tunnel (UDP 8472) | 60 packets from the client to the server; tunnel packets per interface: eno12399np0: 100  |
| K05 | INFO | what a request to a Service looks like in a capture | only the pod IP: Cilium replaces the ClusterIP before the packet is sent, so filter on the pod's IP |
| K06 | PASS | capture saved as a pcap file on the bastion | artifacts/capture.pcap: 200 packets, 200 between the two pods, 25804 bytes. Command: oc debug node/master-0.cluster.example --no-stdin -q -- sh -c 'timeout 30 tcpdump -nn -U -w - -i any host 10.128.2.172 2>/dev/null' > capture.pcap |

### ingress-gateway

| ID | Status | Check | Detail |
|---|---|---|---|
| I00 | INFO | Cilium Ingress address | <lab-ip>:30843 (NodePort (no LB IP: set L2_POOL_* so the ingress service gets one)) |
| I01 | PASS | Ingress /v1 -> v1 | Hostname=v1-6dd77548b5-4f5rn |
| I01 | PASS | Ingress /v2 -> v2 | Hostname=v2-784ff4f869-f8rlb |
| I02 | PASS | Ingress host b.e2e.lab.test -> v2 | Hostname=v2-784ff4f869-f8rlb |
| I02 | PASS | unknown host -> 404 |  |
| I03 | PASS | Ingress TLS https://t.e2e.lab.test terminates and routes to v1 | Hostname=v1-6dd77548b5-tktdm |
| I03 | PASS | http://t.e2e.lab.test redirects to https (TLS host) | http 301 |
| I04 | PASS | Envoy balances /v1 over both v1 pods | backends=2/2 requests=60 errors=0 max_dev=7% [v1-6dd77548b5-4f5rn:32 v1-6dd77548b5-tktdm:28] |
| I05 | PASS | default-deny blocks Envoy -> backend | http 000 |
| I05 | PASS | fromEntities: [ingress] lets Envoy through again |  |
| G00 | SKIP | Gateway API | no usable GatewayClass: Cilium's Gateway API controller is off (enable-gateway-api is not true in cilium-config: gatewayAPI.enabled=false, the kit's open-source default; Isovalent also needs GatewayAPI in enterprise.featureGate.approved) — see AGENTS.md. Set GATEWAY_CLASS to test another implementation |

### monitoring

| ID | Status | Check | Detail |
|---|---|---|---|
| M01 | PASS | agent metrics | prometheus-serve-addr=:9962 |
| M01 | PASS | operator metrics | :9963 |
| M01 | PASS | hubble metrics | dns:labelsContext=source_namespace,destination_namespace drop:labelsContext=source_namespace,destination_namespace tcp:labelsContext=source_namespace,destination_namespace flow:labelsContext=source_namespace,destination_namespace port-distribution:labelsContext=source_namespace,destination_namespace icmp:labelsContext=source_namespace,destination_namespace httpV2:exemplars=true;labelsContext=source_ip,source_namespace,source_workload,destination_ip,destination_namespace,destination_workload,traffic_direction |
| M02 | PASS | agent :9962 on master-0.cluster.example | 2093 samples |
| M02 | PASS | operator :9963 | 666 samples |
| M02 | PASS | hubble :9965 on master-0.cluster.example | 1860 samples |
| M02 | PASS | envoy :9964 on master-0.cluster.example | 4482 samples |
| M03 | PASS | Services with endpoints: cilium-agent cilium-operator hubble-metrics cilium-envoy |  |
| M04 | FAIL | ServiceMonitors present | missing: cilium-agent cilium-operator cilium-envoy hubble  — run monitoring/install.sh scrape (human approval) |

### perf

| ID | Status | Check | Detail |
|---|---|---|---|
| F01 | PASS | cilium connectivity perf completed | results: artifacts/perf/ |
| F02 | PASS | pod to pod on the same node measured | one stream 10058 Mbit/s, several streams 42215 Mbit/s, 39523 requests/s on one connection (p99 36 us), 12204 new connections/s |
| F03 | PASS | pod to pod across nodes measured | one stream 19437 Mbit/s, several streams 22536 Mbit/s, 17591 requests/s on one connection (p99 92 us), 4950 new connections/s |
| F04 | INFO | what the pod network costs, same-node | pods reach 39% of the node's own single-stream bandwidth and 97% of its request rate |
| F04 | INFO | what the pod network costs, other-node | pods reach 97% of the node's own single-stream bandwidth and 81% of its request rate |

## Metrics

| Suite | ID | Metric | Value | Unit |
|---|---|---|---|---|
| churn | C01 | burst_create_wall | 12.56 | s |
| churn | C01 | burst_create_rate | 3.2 | pods/s |
| churn | C01 | create_to_scheduled_s | n=40 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C01 | scheduled_to_network_ready_s | n=40 p50=2.00s p90=6.00s p99=6.00s max=6.00s mean=3.00s |  |
| churn | C01 | scheduled_to_container_start_s | n=40 p50=2.00s p90=6.00s p99=7.00s max=7.00s mean=3.23s |  |
| churn | C01 | create_to_ready_s | n=40 p50=2.00s p90=6.00s p99=7.00s max=7.00s mean=3.23s |  |
| churn | C03 | burst_delete_wall | 8.07 | s |
| churn | C04 | soak_up | n=3 p50=16.52 p90=19.11 p99=19.70 max=19.76 mean=15.95 | s |
| churn | C04 | soak_down | n=3 p50=9.42 p90=13.05 p99=13.87 max=13.96 mean=10.52 | s |
| churn | C05 | job_wall | 49.73 | s |
| churn | C05 | create_to_scheduled_s | n=60 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C05 | scheduled_to_network_ready_s | n=0 |  |
| churn | C05 | scheduled_to_container_start_s | n=60 p50=7.50s p90=16.00s p99=18.00s max=18.00s mean=9.10s |  |
| churn | C05 | create_to_ready_s | n=0 |  |
| churn | C06 | zero_failed_requests_during_rollout | samples=187 ok=187 failed=0 failure_window=0s codes={'200': 187} |  |
| statefulset | S01 | sts_create_wall | 6.73 | s |
| statefulset | S01 | create_to_scheduled_s | n=5 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| statefulset | S01 | scheduled_to_network_ready_s | n=5 p50=1.00s p90=1.00s p99=1.00s max=1.00s mean=0.60s |  |
| statefulset | S01 | scheduled_to_container_start_s | n=5 p50=1.00s p90=1.00s p99=1.00s max=1.00s mean=1.00s |  |
| statefulset | S01 | create_to_ready_s | n=5 p50=1.00s p90=2.00s p99=2.00s max=2.00s mean=1.40s |  |
| statefulset | S04 | pod_replace_ready | 8.82 | s |
| statefulset | S04 | pod_replace_reachable_by_name | 12.06 | s |
| statefulset | S05 | ClusterIP_balances_only_over_the_2_remaining_pods | backends=2/2 requests=60 errors=0 max_dev=27% [web-0:22 web-1:38] |  |
| statefulset | S05 | ClusterIP_balances_over_all_5_pods_again | backends=5/5 requests=300 errors=0 max_dev=20% [web-0:58 web-1:68 web-2:48 web-3:65 web-4:61] |  |
| statefulset | S06 | zero_failed_requests_during_StatefulSet_rolling_update | samples=191 ok=191 failed=0 failure_window=0s codes={'200': 191} |  |
| services | V01 | ClusterIP_balances_from_worker-0.cluster.example | backends=3/3 requests=300 errors=0 max_dev=9% [be-685d6768f7-5nsbz:107 be-685d6768f7-dssg5:91 be-685d6768f7-gvjqx:102] |  |
| services | V01 | ClusterIP_balances_from_master-0.cluster.example | backends=3/3 requests=300 errors=0 max_dev=16% [be-685d6768f7-5nsbz:89 be-685d6768f7-dssg5:116 be-685d6768f7-gvjqx:95] |  |
| services | V01 | ClusterIP_balances_(all_clients) | backends=3/3 requests=600 errors=0 max_dev=4% [be-685d6768f7-5nsbz:196 be-685d6768f7-dssg5:207 be-685d6768f7-gvjqx:197] |  |
| services | V05 | ClusterIP_from_a_hostNetwork_pod | backends=3/3 requests=60 errors=0 max_dev=30% [be-685d6768f7-5nsbz:21 be-685d6768f7-dssg5:14 be-685d6768f7-gvjqx:25] |  |
| services | V07 | zero_failed_requests_while_backends_scale | samples=190 ok=190 failed=0 failure_window=0s codes={'200': 190} |  |
| services | V08 | svc_create_to_last_reachable | 89.94 | s |
| services | V08 | svc_delete | 56.82 | s |
| conntrack | T05 | ct_tcp_entries_master-0.cluster.example | 83622 | of 1180618 |
| conntrack | T05 | ct_tcp_entries_worker-0.cluster.example | 23917 | of 1181032 |
| netpol | N02 | policy_deny_propagation | 4.52 | s |
| netpol | N03 | policy_allow_propagation | 3.95 | s |
| ocp-routes | R03 | route_roundrobin_over_3_backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-68pqx:30 web-bd57b6477-74ktx:30 web-bd57b6477-wwqx6:30] |  |
| ingress-gateway | I04 | Envoy_balances_/v1_over_both_v1_pods | backends=2/2 requests=60 errors=0 max_dev=7% [v1-6dd77548b5-4f5rn:32 v1-6dd77548b5-tktdm:28] |  |
| perf | F01 | pod-to-pod same-node TCP_CRR | 12204 | op/s |
| perf | F01 | pod-to-pod same-node TCP_CRR p99 | 192 | us |
| perf | F01 | pod-to-pod same-node TCP_RR | 39523 | op/s |
| perf | F01 | pod-to-pod same-node TCP_RR p99 | 36 | us |
| perf | F01 | host-to-host same-node TCP_CRR | 12730 | op/s |
| perf | F01 | host-to-host same-node TCP_CRR p99 | 121 | us |
| perf | F01 | host-to-host same-node TCP_RR | 40835 | op/s |
| perf | F01 | host-to-host same-node TCP_RR p99 | 33 | us |
| perf | F01 | pod-to-pod other-node TCP_CRR | 4950 | op/s |
| perf | F01 | pod-to-pod other-node TCP_CRR p99 | 460 | us |
| perf | F01 | pod-to-pod other-node TCP_RR | 17591 | op/s |
| perf | F01 | pod-to-pod other-node TCP_RR p99 | 92 | us |
| perf | F01 | host-to-host other-node TCP_CRR | 5979 | op/s |
| perf | F01 | host-to-host other-node TCP_CRR p99 | 298 | us |
| perf | F01 | host-to-host other-node TCP_RR | 21808 | op/s |
| perf | F01 | host-to-host other-node TCP_RR p99 | 69 | us |
| perf | F01 | pod-to-pod same-node TCP_STREAM | 10058 | Mbit/s |
| perf | F01 | pod-to-pod same-node TCP_STREAM_MULTI | 42215 | Mbit/s |
| perf | F01 | host-to-host same-node TCP_STREAM | 25890 | Mbit/s |
| perf | F01 | host-to-host same-node TCP_STREAM_MULTI | 94818 | Mbit/s |
| perf | F01 | pod-to-pod other-node TCP_STREAM | 19437 | Mbit/s |
| perf | F01 | pod-to-pod other-node TCP_STREAM_MULTI | 22536 | Mbit/s |
| perf | F01 | host-to-host other-node TCP_STREAM | 20050 | Mbit/s |
| perf | F01 | host-to-host other-node TCP_STREAM_MULTI | 23332 | Mbit/s |
