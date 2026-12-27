# E2E check catalog

Generated from `e2e/suites/*.sh` by `e2e/tools/gen-catalog.py`. Do not edit by hand. Overview: `docs/e2e-explained.md`.
IDs match `results.tsv` / `report.md`. `$VAR` in a title is filled in at run time.

## 00-preflight

00-preflight: everything the other suites assume. Fix every FAIL here before running anything else.

| ID | Check |
|---|---|
| P01 | tool $t present |
| P01 | kube client |
| P01 | tool openssl present |
| P01 | cilium CLI |
| P01 | hubble CLI |
| P02 | API reachable |
| P02 | cluster-admin |
| P03 | platform |
| P03 | at least 2 schedulable nodes |
| P04 | Cilium DaemonSet in namespace $CILIUM_NS |
| P05 | features |
| P05 | kube-proxy replacement enabled |
| P10 | distribution |
| P10 | Isovalent operator (clife) ready |
| P10 | CiliumConfig |
| P06 | Gateway API CRDs |
| P06 | Gateway API CRDs are owned by the OpenShift Ingress Operator |
| P06 | GatewayClasses |
| P06 | Cilium Gateway API controller active |
| P08 | REGISTRY |
| P08 | L2 pool |
| P08 | L2 pool $L2_POOL_START-$L2_POOL_STOP does not contain node IPs |
| P08 | L2 pool does not contain node IPs |
| P08 | L2_NODES |
| P08 | node $n is in both L2_NODES and BGP_NODES |
| P08 | node $n (from L2_NODES/BGP_NODES) exists |
| P08 | BGP config complete |
| P08 | BGP pool $BGP_POOL_CIDR does not contain node IPs |
| P08 | BGP pool does not contain node IPs |
| P08 | BGP_PEERS format ip:asn |
| P08 | BGP config |
| P08 | existing LB IP pools |
| P09 | external client runs curl |
| P07 | image $i pulls and runs |

## 10-health

10-health: Cilium + platform health before any load. Every FAIL here makes later results meaningless.

| ID | Check |
|---|---|
| H00 | Cilium health |
| H01 | cilium agents ready |
| H01 | one agent per node |
| H01 | cilium-operator available |
| H01 | cilium-envoy ready (L7 proxy, Ingress, Gateway) |
| H01 | hubble-relay available |
| H01 | cilium pod restarts (total, baseline) |
| H02 | agent status on $n |
| H03 | cluster health from $n |
| H04 | KubeProxyReplacement active |
| H04 | routing / masquerading |
| H04 | configured MTU |
| H05 | no kube-proxy / OVN-K / SDN DaemonSets |
| H05 | CNO deployKubeProxy=false |
| H05 | cluster networkType |
| H06 | every CiliumNode has a pod CIDR |
| H06 | IPAM per node |
| H07 | clusteroperator network Available, not Degraded |
| H07 | multus DaemonSet ready |
| H07 | all clusteroperators healthy |
| H09 | cilium connectivity test |
| H09 | external tests excluded |

## 15-monitoring

15-monitoring: Cilium metrics are exposed, scraped by Prometheus with the labels the dashboards need, and (when deployed by monitoring/install.sh grafana) Grafana shows the 6 Cilium dashboards with data. Read-only except for one curl pod in namespace cil-e2e-monitoring.

| ID | Check |
|---|---|
| M00 | monitoring |
| M01 | agent metrics |
| M01 | operator metrics |
| M01 | hubble metrics |
| M02 | agent :9962 on $n |
| M02 | operator :9963 |
| M02 | hubble :9965 on $n |
| M02 | envoy :9964 on $n |
| M03 | Services with endpoints: cilium-agent cilium-operator hubble-metrics cilium-envoy |
| M03 | metrics Services with endpoints |
| M04 | ServiceMonitors |
| M04 | ServiceMonitors present |
| M04 | namespace labelled openshift.io/cluster-monitoring=true |
| M05 | Prometheus targets |
| M05 | targets up: $job |
| M07 | Grafana |
| M07 | Grafana healthy |
| M07 | datasource Prometheus reachable with its token |
| M07 | 6 Cilium dashboards provisioned |
| M09 | $title: panels with data |

## 20-churn

20-churn: pod churn benchmark. Burst create/delete, repeated cycles, IP/endpoint leak checks, network available at container start, and zero-error rollouts behind a ClusterIP.

| ID | Check |
|---|---|
| C90 | agent metrics ($1, $n) |
| C00 | scale |
| C01 | burst create: $total pods Ready |
| C02 | every burst pod has a unique IP |
| C02 | one CiliumEndpoint per pod |
| C03 | burst delete: all pods gone |
| C04 | soak cycles completed |
| C04 | CiliumIdentities in cluster |
| C05 | network works at container start |
| C06 | rollout finished |
| C06 | zero failed requests during rollout |
| C07 | density: $dt pods Ready |
| C07 | IPAM at density |
| C07 | density test |
| C08 | no Cilium pod restarts during churn |
| C09 | no level=error lines in agent logs during churn |

## 25-statefulset

25-statefulset: StatefulSet networking — start-up, stable per-pod DNS, pod replacement, scale, rolling update under load.

| ID | Check |
|---|---|
| S01 | all $STS_REPLICAS StatefulSet pods Ready |
| S02 | <pod>.<headless-svc> reaches exactly that pod |
| S03 | headless service returns one A record per ready pod |
| S04 | $victim recreated and Ready |
| S04 | DNS name follows the new pod |
| S05 | ClusterIP balances only over the 2 remaining pods |
| S05 | scaled back to $STS_REPLICAS |
| S05 | ClusterIP balances over all $STS_REPLICAS pods again |
| S06 | rolling update finished |
| S06 | zero failed requests during StatefulSet rolling update |
| S07 | PVC data survives pod replacement |
| S07 | data-0 Ready again after delete |
| S07 | PVC-backed pod Ready |
| S07 | PVC-backed StatefulSet |

## 30-services

30-services: east-west service load balancing done by Cilium's kube-proxy replacement.

| ID | Check |
|---|---|
| V00 | backends Ready |
| V00 | clients Ready |
| V00 | backends |
| V01 | ClusterIP balances from $node |
| V01 | ClusterIP balances (all clients) |
| V02 | all requests stick to one backend |
| V03 | internalTrafficPolicy Local |
| V03 | only node-local backends answer |
| V04 | NodePort $np answers on every node |
| V05 | ClusterIP from a hostNetwork pod |
| V05 | hostNetwork client Ready |
| V06 | TCP echo via ClusterIP:9090 |
| V06 | cluster DNS (UDP via the DNS ClusterIP) |
| V07 | zero failed requests while backends scale |
| V08 | $SVC_COUNT services created and the last one reachable |
| V08 | services programmed in the BPF LB map ($n1) |

## 33-conntrack

33-conntrack: every test pod opens 20 TCP connections to other pods and keeps them open. Checks that all are established, that Cilium's connection-tracking table has each one on both nodes, and that none breaks while they stay open.

| ID | Check |
|---|---|
| T00 | test pods Ready |
| T01 | every pod holds $c established TCP connections |
| T02 | Cilium tracks every connection on the client's and the server's node |
| T05 | TCP conntrack table on $n |
| T02 | Cilium tracks every connection |
| T03 | no connection broke in ${CONNTRACK_HOLD_SECONDS}s and data still flows |
| T04 | connections survive a Cilium agent restart |
| T04 | still in the conntrack tables after the agent restart |

## 35-netpol

35-netpol: Kubernetes NetworkPolicy (any CNI) + CiliumNetworkPolicy L7/FQDN/deny (Cilium only). Every "blocked" expectation is checked both via the ClusterIP and the pod IP.

| ID | Check |
|---|---|
| N01 | baseline allowed->server |
| N01 | baseline denied->server |
| N01 | baseline outsider->server |
| N02 | deny: allowed->server (svc) |
| N02 | deny: allowed->server (pod IP) |
| N02 | deny: outsider->server |
| N03 | allow: allowed->server (svc) |
| N03 | allow: allowed->server (pod IP) |
| N03 | allow: denied->server (wrong pod label) |
| N03 | allow: outsider->server (wrong namespace) |
| N04 | TCP 9090 blocked while 8080 allowed |
| N05 | egress: allowed->server by name (DNS + 8080 allowed) |
| N05 | egress: allowed->otherserver blocked |
| N05 | DNS still resolves under egress policy |
| N06 | CiliumNetworkPolicy tests (L7, FQDN, deny, Hubble) |
| N06 | L7: GET /allowed/x -> 200 |
| N06 | L7: GET /denied -> 403 from Envoy |
| N06 | L7: POST /allowed/x -> 403 |
| N06 | L7 policy: outsider still blocked at L3 |
| N07 | deny: outsider blocked despite allow-all |
| N07 | deny: allowed client unaffected |
| N08 | hubble observe shows policy drops |
| N09 | toFQDNs egress |
| N09 | toFQDNs: $fq:$EXT_TARGET_PORT allowed |
| N09 | toFQDNs: in-cluster server not in policy -> blocked |

## 40-ocp-routes

40-ocp-routes: OpenShift Routes through the default IngressController (HAProxy router) with Cilium as CNI: HTTP, edge, passthrough and re-encrypt TLS, route options, and the router -> NetworkPolicy interaction that differs from OVN-Kubernetes.

| ID | Check |
|---|---|
| R06 | second backend Ready |
| R06 | edge with Redirect: http goes to https |
| R06 | edge with Allow: http and https both answer |
| R06 | edge with None: https answers, http does not |
| R07 | edge with its own certificate: the router serves that certificate |
| R08 | passthrough: the client gets the pod's own certificate |
| R09 | re-encrypt: answers over TLS on both sides |
| R09 | re-encrypt: a pod certificate the route doesn't trust is refused |
| R08 | TLS backend Ready |
| R07 | routes with certificates (R07, R08, R09) |
| R10 | path routing: / and /alt reach different Services |
| R11 | weighted split 80/20 |
| R12 | sticky sessions |
| R13 | IP allow-list: a client that is not on the list is refused |
| R13 | IP allow-list: a client on the list gets in |
| R14 | client address the pod sees |
| R00 | OpenShift Routes |
| R00 | apps domain discovered |
| R00 | router access |
| R01 | http://$host answers |
| R02 | https://$shost (edge) answers |
| R03 | route roundrobin over $rep backends |
| R04 | a pod reaches the route before any policy |
| R04 | router reaches pods with the OpenShift allow-from-ingress policy |
| R05 | router reaches pods with fromEntities [host, remote-node] |

## 45-capture

45-capture: can a person debug with tcpdump on a node? Runs tcpdump through `oc debug node/<node>` and checks that pod traffic is visible: between nodes, on one node, inside the VXLAN tunnel, and as a pcap file for Wireshark.

| ID | Check |
|---|---|
| K00 | tcpdump through oc debug node |
| K01 | oc debug node/$n has tcpdump |
| K01 | tcpdump on the node itself, after chroot /host |
| K00 | test pods Ready |
| K00 | captures started |
| K02 | pod to pod across nodes, on the client's node ($a) |
| K02 | pod to pod across nodes, on the server's node ($b) |
| K02 | pod to pod across nodes |
| K03 | pod to pod on one node ($a) |
| K04 | pod packets inside the VXLAN tunnel (UDP $port) |
| K04 | pod packets inside the VXLAN tunnel |
| K05 | what a request to a Service looks like in a capture |
| K06 | capture saved as a pcap file on the bastion |

## 50-lb-l2

50-lb-l2: Service type LoadBalancer without BGP — LB-IPAM + L2 announcements (ARP) on the VM workers.

| ID | Check |
|---|---|
| L00 | L2 LoadBalancer |
| L00 | L2 setup |
| L01 | LoadBalancer IP assigned from e2e-l2-pool |
| L01 | LoadBalancer IP inside the pool |
| L01 | LoadBalancer IP assigned |
| L02 | one announcing node holds the lease |
| L03 | external client -> L2 VIP balances over all backends |
| L03 | external client reaches http://$ip/ |
| L03 | source IP seen by backends (externalTrafficPolicy=Cluster → SNAT for remote backends) |
| L04 | ARP from the client |
| L04 | exactly one MAC answers ARP for $ip |
| L04 | ARP check |
| L05 | lease moved to another node |
| L05 | traffic recovered after VIP moved (gratuitous ARP picked up) |
| L05 | traffic recovered after VIP moved |
| L06 | traffic recovered after agent restart on holder |
| L06 | agent restart failover |

## 60-lb-bgp

60-lb-bgp: Service type LoadBalancer advertised over BGP from the bare-metal nodes to the ToR / ACI leaves. Network side must be configured first: docs/aci-bgp-and-l2.md.

| ID | Check |
|---|---|
| B00 | BGP LoadBalancer |
| B00 | BGP setup |
| B01 | CiliumBGPNodeConfig exists for every BGP node |
| B02 | every node <-> peer session Established |
| B03 | LoadBalancer IP from e2e-bgp-pool |
| B03 | LoadBalancer IP inside $BGP_POOL_CIDR |
| B03 | LoadBalancer IP assigned |
| B04 | every BGP node advertises $ip/32 (externalTrafficPolicy=Cluster) |
| B04 | every BGP node advertises $ip/32 |
| B04 | peer has a route to $ip (BGP_PEER_SHOW) |
| B04 | peer-side route check |
| B05 | external client -> BGP VIP balances over all backends |
| B05 | external client reaches http://$ip/ |
| B06 | fabric spreads VIP traffic over several BGP nodes (ECMP) |
| B06 | ECMP |
| B07 | eTP=Local advertisement follows backend placement |
| B07 | client source IP preserved with eTP=Local |
| B07 | eTP=Local service got an IP |
| B08 | BGP node failover |
| B08 | traffic continues via the remaining BGP nodes |
| B08 | $victim re-established after relabel |
| B09 | no failed requests while the agent restarts (graceful restart keeps routes) |
| B09 | sessions back after agent restart |
| B09 | graceful restart under agent restart |

## 70-ingress-gateway

70-ingress-gateway: north-south L7 through Envoy. Part A  Cilium Ingress (networking.k8s.io/v1 Ingress, ingressClassName cilium)  — works without Gateway API CRDs Part B  Gateway API (GatewayClass from GATEWAY_CLASS, or "cilium" when Accepted) — HTTPRoute matches, filters, splits, TLS, ReferenceGrant

| ID | Check |
|---|---|
| I00 | Ingress |
| I00 | Cilium Ingress address |
| I01 | Ingress reachable |
| I01 | Ingress /v1 -> v1 |
| I01 | Ingress /v2 -> v2 |
| I02 | Ingress host $hb -> v2 |
| I02 | unknown host -> 404 |
| I03 | Ingress TLS https://$ht terminates and routes to v1 |
| I03 | http://$ht redirects to https (TLS host) |
| I03 | Ingress TLS |
| I04 | Envoy balances /v1 over both v1 pods |
| I05 | default-deny blocks Envoy -> backend |
| I05 | fromEntities: [ingress] lets Envoy through again |
| G00 | Gateway API |
| G00 | GatewayClass $cls Accepted |
| G01 | Gateway Programmed with an address |
| G02 | HTTPRoute Accepted + ResolvedRefs |
| G03 | PathPrefix /v1 -> v1 |
| G03 | PathPrefix /v2 -> v2 |
| G03 | header x-canary:true -> v2 |
| G03 | no header -> v1 |
| G03 | unmatched path -> 404 |
| G04 | 80/20 split within ±10 points |
| G05 | RequestHeaderModifier adds x-e2e |
| G05 | ResponseHeaderModifier adds x-e2e-resp |
| G05 | URLRewrite /old -> /new |
| G05 | RequestRedirect -> 301 https |
| G06 | https://s.$HOSTNAME_SUFFIX terminates TLS -> v2 |
| G06 | HTTPS listener |
| G07 | without ReferenceGrant: ResolvedRefs=False (RefNotPermitted) |
| G07 | without ReferenceGrant: RefNotPermitted |
| G07 | with ReferenceGrant: route reaches the other namespace |

## 80-perf

80-perf: `cilium connectivity perf` — netperf TCP_RR / TCP_CRR / TCP_STREAM, pod-to-pod and host-to-host, same node (F02) and across nodes (F03). Optional (not part of `all`): it loads the nodes for several minutes.

| ID | Check |
|---|---|
| F00 | cilium connectivity perf |
| F01 | cilium connectivity perf completed |
| F02 | pod to pod on the same node measured |
| F03 | pod to pod across nodes measured |
| F04 | what the pod network costs, $place |

## 85-conformance

85-conformance: OpenShift's own conformance tests (openshift-tests from the release's tests image), run in a pod in the cluster. Default suite openshift/network/third-party, the one meant for third-party CNI plugins. Optional (not in `all`).

| ID | Check |
|---|---|
| X00 | OpenShift conformance |
| X00 | tests image |
| X00 | disconnected inputs |
| X01 | openshift-tests runner pod created |
| X01 | openshift-tests runner pod starts |
| X01 | openshift-tests lists the suite's tests |
| X01 | openshift-tests workaround |
| X02 | openshift-tests run |
| X02 | openshift-tests $CONFORMANCE_SUITE completed |
| X02 | openshift-tests results |
| X02 | openshift-tests $CONFORMANCE_SUITE completed without failures |
| X03 | no [sig-network] test failed |

## 90-disruption

90-disruption: traffic keeps flowing while Cilium pods restart and a node is drained (and optionally rebooted), plus a watch mode for a human-driven OpenShift/Cilium upgrade. Needs ALLOW_DISRUPTIVE=1. Optional (not in `all`).

| ID | Check |
|---|---|
| D00 | disruption suite |
| D00 | test workload Ready |
| D01 | agent on $n Ready again |
| D01 | traffic from ${e%%:*} while the agent on $n restarts |
| D02 | operator Ready again |
| D02 | Service reaches all $(( rep + SCHED_COUNT )) backends after the operator restart |
| D02 | pods created during the operator restart become Ready |
| D03 | node drain |
| D03 | $target drained |
| D03 | traffic while $target drains |
| D03 | web pods moved off $target and Ready |
| D04 | $target back Ready after reboot |
| D04 | Cilium agent Ready on $target |
| D04 | cilium-dbg status on $target |
| D04 | pod CIDR of $target unchanged |
| D04 | $target went down for the reboot |
| D04 | node reboot |
| D05 | client pod on $target Ready |
| D05 | from $target to the ClusterIP |
| D05 | from another node to a new pod on $target |
| D05 | new pod on $target Ready |
| D06 | traffic from ${e%%:*} during the watch window |
| D06 | node states during the watch |
| D06 | watch during an upgrade |

## 95-refill

95-refill: a node full of pods (500 by default) is drained and uncordoned, so all of them start on it at once. Every pod must come back with a working network. Needs ALLOW_DISRUPTIVE=1. Optional (not in `all`).

| ID | Check |
|---|---|
| U07 | Multus did not restart |
| U01 | $node can hold $REFILL_PODS_PER_NODE pods |
| U02 | $node filled: $n pods Ready |
| U03 | $node drained: all $n test pods left it |
| U03 | IPs of the drained pods released |
| U04 | all $n pods are back on $node and Ready after the uncordon |
| U05 | every pod has its own IP and answers from another node |
| U05 | the network worked at the first try in every pod |
| U06 | traffic between the other nodes while $node drains and refills |
| U07 | no Cilium container restarted |
| U07 | pod IPs in use when $node is full |
| U08 | IPs released after the test pods are gone |
| U08 | late clean-up by Cilium |
| U00 | refill a drained node |

