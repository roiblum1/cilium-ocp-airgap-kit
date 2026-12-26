# Cilium monitoring on OpenShift: metrics, Prometheus, Grafana dashboards

These are the **official dashboards that ship inside the Cilium 1.20.5 Helm chart** (`files/*/dashboards/`), copied unchanged:

| File | Dashboard | Fed by |
|---|---|---|
| `dashboards/cilium-dashboard.json` | Cilium Metrics (agent: API, BPF, datapath, endpoints, policy, conntrack, kvstore …) | agent `:9962` |
| `dashboards/cilium-operator-dashboard.json` | Cilium Operator | operator `:9963`. 6 of its 9 panels are AWS ENI/EC2 IPAM and stay empty with cluster-pool IPAM |
| `dashboards/hubble-dashboard.json` | Hubble Metrics and Monitoring (flows, drops, TCP, ICMP, DNS, HTTP) | hubble `:9965` |
| `dashboards/hubble-network-overview-namespace.json` | Hubble / Network Overview (Namespace) | hubble flow/drop/tcp/icmp, namespace labels |
| `dashboards/hubble-dns-namespace.json` | Hubble / DNS Overview (Namespace) | hubble dns, namespace labels |
| `dashboards/hubble-l7-http-metrics-by-workload.json` | Hubble L7 HTTP Metrics by Workload | hubble httpV2 |

All six use a `DS_PROMETHEUS` datasource variable. They work unchanged when imported in the UI and when provisioned from files, as `install.sh grafana` does.

## How the pieces fit

```
nodes (host network)                     namespace cilium                     openshift-monitoring          cilium-monitoring
cilium-agent :9962  ─┐                   Services cilium-agent,               prometheus-k8s (platform)      Grafana 13.3.1
cilium-operator :9963├─ day 0 (values) ─ cilium-operator, cilium-envoy, ──►   scrapes via ServiceMonitors ─► Thanos Querier ◄── datasource
cilium-envoy :9964   │                   hubble-metrics                       (day 2: install.sh scrape)     (SA token, cluster-monitoring-view)
hubble :9965        ─┘
```

1. **Metrics endpoints + Services (day 0).** `deploy/cilium-values-ocp.yaml` enables them (`prometheus.*`, `operator.prometheus.*`, `hubble.metrics.*`; Envoy metrics are on by default). On a cluster installed before this change, run `deploy/day2-apply-cilium.sh --diff`, then `--apply`. That restarts the Cilium pods, so get approval first.
2. **Scraping (day 2): `./monitoring/install.sh scrape`.** This applies `openshift/prometheus-rbac.yaml` (lets `openshift-monitoring/prometheus-k8s` read the endpoints in `cilium`) and `openshift/servicemonitors.yaml`. It relies on the namespace label `openshift.io/cluster-monitoring=true`, which `deploy/render-cilium-manifests.sh` sets. The ServiceMonitors are applied on day 2 rather than day 0 because their CRD does not exist yet during bootstrap.
3. **Grafana: `REGISTRY=<mirror> ./monitoring/install.sh grafana`.** OpenShift has no Grafana of its own. This deploys Grafana in namespace `cilium-monitoring` (Deployment, Service, Route). Its datasource is Thanos Querier, using a service-account token bound to `cluster-monitoring-view`. The 6 dashboards land in folder *Cilium*. The admin password is printed once and stored in secret `cilium-monitoring/grafana-admin`. Mirror the image first: `docker.io/grafana/grafana:13.3.1` is in `mirror/imageset-cilium.yaml`. It runs with update checks, news and plugin downloads off, so it never tries to reach the internet.
4. **Verify: `./e2e/run.sh monitoring`** (read-only). It checks the endpoints, Services, ServiceMonitors, that every target is up, and that the labels the dashboards filter on exist. If Grafana is deployed, it also checks the datasource and the dashboards, generates DNS + HTTP traffic through Cilium's proxies, and runs **every panel query** to count the panels that return data.

`./monitoring/install.sh uninstall` removes steps 2 and 3.

## Two things the upstream chart doesn't do for you (both handled here)

- **Dashboard labels.** The dashboards filter on `k8s_app="cilium"` (agent), `io_cilium_app="operator"` (operator) and `cluster` (Hubble). The chart's ServiceMonitors only add `node`, so on OpenShift those panels would stay empty. `openshift/servicemonitor-values.yaml` adds the missing relabelings. `servicemonitors.yaml` is rendered from the chart with that overlay; the regeneration command is in its header. `install.sh` fills in `cluster` from the infrastructure name, or from `CLUSTER_NAME`.
- **Namespace labels on Hubble metrics.** The two "(Namespace)" dashboards filter `hubble_flows_processed_total`, `hubble_drop_total`, `hubble_tcp_flags_total`, `hubble_icmp_total` and `hubble_dns_*` by `source_namespace`/`destination_namespace`. The values file enables those metrics with `labelsContext=source_namespace,destination_namespace`.

Hubble **DNS** and **HTTP** metrics only count flows that go through Cilium's DNS proxy or L7 proxy, i.e. pods selected by a CiliumNetworkPolicy with a `dns` or `http` rule. Without such policies those two dashboards stay empty. That is expected, not a defect.

## Isovalent Networking for Kubernetes 1.19

The enterprise chart (`isovalent/`) creates the same metrics Services, so `install.sh scrape`, `install.sh grafana` and `./e2e/run.sh monitoring` work unchanged; metrics are enabled in `isovalent/deploy/ciliumconfig-ocp422.yaml`. Isovalent's 1.19 chart ships the same six dashboards with one query difference: in `cilium-dashboard.json`, the policy-change failures panel filters on `outcome="failure"` (1.20) where 1.19 reports `outcome="fail"`. On 1.19 that panel stays empty unless you change the value. Label the `cilium` namespace with `openshift.io/cluster-monitoring=true` if Isovalent's bundle doesn't.

## Validation

All of this was run end to end on a 3-node minikube with Cilium 1.20.5 (same values, upstream images):
1. Metrics were enabled through `day2-apply-cilium.sh --apply`.
2. prometheus-operator scraped the ServiceMonitors from `servicemonitors.yaml`, the same CRDs OpenShift monitoring uses.
3. Grafana 13.3.1 was deployed by `install.sh grafana`.

`./e2e/run.sh monitoring`: all targets up, all three dashboard label checks pass, 6/6 dashboards provisioned. Panels with data after the suite's traffic step:

| Dashboard | Panels with data |
|---|---|
| Cilium Metrics | 48/70 |
| Cilium Operator | 3/9 (the other 6 are AWS ENI IPAM) |
| Hubble Metrics and Monitoring | 25/33 |
| Hubble / Network Overview (Namespace) | 6/8 |
| Hubble / DNS Overview (Namespace) | 3/4 |
| Hubble L7 HTTP Metrics by Workload | 9/11 |

Empty panels belong to events the test didn't cause: drops of certain kinds, errors, kvstore/clustermesh, other IPAM modes. What was *not* run is the OpenShift-specific path: the platform Prometheus, Thanos Querier with the service-account token, and the Route. The shared test cluster runs OVN-Kubernetes and does not allow cluster-scoped changes. `./e2e/run.sh monitoring` checks that path on the real cluster (M04–M09).

## Ports (firewall / ACI contracts)

Prometheus pods → every node: TCP **9962** (agent), **9963** (operator), **9964** (Envoy), **9965** (Hubble). See `docs/aci-bgp-and-l2.md` §3.4.
