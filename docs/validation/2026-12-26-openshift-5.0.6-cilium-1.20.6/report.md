# Cilium E2E report: OpenShift 5.0.6 + Cilium 1.20.6, 2026-12-26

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

**113 PASS · 2 FAIL · 1 WARN · 4 SKIP · 19 INFO**

## Failures and warnings

| Suite | ID | Status | Check | Detail |
|---|---|---|---|---|
| health | H09 | FAIL | cilium connectivity test | rc=1 ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped: [cilium-test-1] 1 tests failed  — see artifacts/connectivity-test.log; failing tests:   ❌ Non-zero (3) restart count of ocp/cilium/hubble-relay-67fd86d474-chxhd (hubble-relay) must be investigated ❌ 1/63 tests failed (2/473 actions), 75 tests skipped, 9 scenarios skipped:  |
| ocp-routes | R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 23/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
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
| C90 | INFO | agent metrics (before, master-0.cluster.example) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 0.000052;endpoint_regeneration_time_stats_seconds scope=total status=success 6.248ms / 58.34ms / 401.1ms; |
| C01 | PASS | burst create: 40 pods Ready | 4.68s |
| C02 | PASS | every burst pod has a unique IP | 40 |
| C02 | PASS | one CiliumEndpoint per pod | 40 |
| C03 | PASS | burst delete: all pods gone | 4.56s |
| C03 | PASS | endpoints and IPs released after burst delete | released in 7.18s |
| C04 | PASS | soak cycles completed | up(s)=6.05 4.07 4.92 down(s)=6.74 6.04 6.77 |
| C04 | PASS | endpoints and IPs released after soak | released in 7.35s |
| C04 | INFO | CiliumIdentities in cluster | 165 (unused ones are garbage-collected after ~15 min) |
| C05 | PASS | network works at container start | 60/60 pods reached the ClusterIP on first try |
| C06 | PASS | rollout finished |  |
| C06 | PASS | zero failed requests during rollout | samples=189 ok=189 failed=0 failure_window=0s codes={'200': 189} |
| C07 | SKIP | density test | DENSITY_PODS_PER_NODE=0 |
| C90 | INFO | agent metrics (after, master-0.cluster.example) | api_limiter_wait_duration_seconds api_call=endpoint-create value=max 60.000000;api_limiter_wait_duration_seconds api_call=endpoint-create value=mean 0.000046;endpoint_regeneration_time_stats_seconds scope=total status=success 6.294ms / 60.88ms / 560.6ms; |
| C08 | PASS | no Cilium pod restarts during churn | total=11 |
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
| R00 | INFO | router access | ROUTER_IP <master-0-ip> |
| R01 | PASS | http://web-cil-e2e-routes.apps.cluster.example answers |  |
| R02 | PASS | https://secure-cil-e2e-routes.apps.cluster.example (edge) answers | after 3.79s |
| R03 | PASS | route roundrobin over 3 backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-6q469:30 web-bd57b6477-n8j6q:30 web-bd57b6477-pc79t:30] |
| R04 | WARN | router reaches pods with the OpenShift allow-from-ingress policy | 23/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05 |
| R05 | PASS | router reaches pods with fromEntities [host, remote-node] | 30/30 |

### ingress-gateway

| ID | Status | Check | Detail |
|---|---|---|---|
| I00 | INFO | Cilium Ingress address | <master-0-ip>:30843 (NodePort (no LB IP: set L2_POOL_* so the ingress service gets one)) |
| I01 | PASS | Ingress /v1 -> v1 | Hostname=v1-6dd77548b5-945nl |
| I01 | PASS | Ingress /v2 -> v2 | Hostname=v2-784ff4f869-954t4 |
| I02 | PASS | Ingress host b.e2e.lab.test -> v2 | Hostname=v2-784ff4f869-954t4 |
| I02 | PASS | unknown host -> 404 |  |
| I03 | PASS | Ingress TLS https://t.e2e.lab.test terminates and routes to v1 | Hostname=v1-6dd77548b5-945nl |
| I03 | PASS | http://t.e2e.lab.test redirects to https (TLS host) | http 301 |
| I04 | PASS | Envoy balances /v1 over both v1 pods | backends=2/2 requests=60 errors=0 max_dev=3% [v1-6dd77548b5-5fjqn:31 v1-6dd77548b5-945nl:29] |
| I05 | PASS | default-deny blocks Envoy -> backend | http 000 |
| I05 | PASS | fromEntities: [ingress] lets Envoy through again |  |
| G00 | SKIP | Gateway API | no usable GatewayClass: 'cilium' is missing/not Accepted (Cilium 1.20 needs Gateway API >= v1.6.1 CRDs; OpenShift 4.22 ships v1.4.1 — see AGENTS.md). Set GATEWAY_CLASS to test another implementation |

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

## Metrics

| Suite | ID | Metric | Value | Unit |
|---|---|---|---|---|
| churn | C01 | burst_create_wall | 4.68 | s |
| churn | C01 | burst_create_rate | 8.5 | pods/s |
| churn | C01 | create_to_scheduled_s | n=40 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C01 | scheduled_to_network_ready_s | n=40 p50=2.00s p90=2.00s p99=3.00s max=3.00s mean=1.90s |  |
| churn | C01 | scheduled_to_container_start_s | n=40 p50=2.00s p90=3.00s p99=3.00s max=3.00s mean=2.23s |  |
| churn | C01 | create_to_ready_s | n=40 p50=2.00s p90=3.00s p99=3.00s max=3.00s mean=2.23s |  |
| churn | C03 | burst_delete_wall | 4.56 | s |
| churn | C04 | soak_up | n=3 p50=4.92 p90=5.82 p99=6.03 max=6.05 mean=5.01 | s |
| churn | C04 | soak_down | n=3 p50=6.74 p90=6.76 p99=6.77 max=6.77 mean=6.52 | s |
| churn | C05 | job_wall | 18.18 | s |
| churn | C05 | create_to_scheduled_s | n=60 p50=0.00s p90=0.00s p99=0.00s max=0.00s mean=0.00s |  |
| churn | C05 | scheduled_to_network_ready_s | n=0 |  |
| churn | C05 | scheduled_to_container_start_s | n=60 p50=2.00s p90=3.00s p99=3.00s max=3.00s mean=2.20s |  |
| churn | C05 | create_to_ready_s | n=0 |  |
| churn | C06 | zero_failed_requests_during_rollout | samples=189 ok=189 failed=0 failure_window=0s codes={'200': 189} |  |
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
| netpol | N02 | policy_deny_propagation | 4.52 | s |
| netpol | N03 | policy_allow_propagation | 3.95 | s |
| ocp-routes | R03 | route_roundrobin_over_3_backends | backends=3/3 requests=90 errors=0 max_dev=0% [web-bd57b6477-6q469:30 web-bd57b6477-n8j6q:30 web-bd57b6477-pc79t:30] |  |
| ingress-gateway | I04 | Envoy_balances_/v1_over_both_v1_pods | backends=2/2 requests=60 errors=0 max_dev=3% [v1-6dd77548b5-5fjqn:31 v1-6dd77548b5-945nl:29] |  |
