# Cilium 1.20.6 (OSS) on OpenShift 5.0 / 4.22, UPI or single-node, air-gapped: lab kit

Install open-source Cilium as the CNI of a disconnected OpenShift cluster (UPI: VMs first, bare metal added later; or single-node OpenShift plus bare-metal workers), then verify it end to end and monitor it.

**Targets:** OpenShift 5.0 (Kubernetes 1.36, RHCOS 10) is the default; render checks pass on 5.0.6. OpenShift 4.22 (Kubernetes 1.35) still works: add `KUBE_VERSION=1.35.0` to the deploy scripts.

Open-source Cilium has no maintained OpenShift packaging past 1.15 (`isovalent/olm-for-cilium` stops at 1.15.1). This kit renders the upstream chart as day-0 manifests, the way that OLM package did. Neither Red Hat nor Isovalent supports this setup.

## Branches

| Branch | Cilium | Use it when |
|---|---|---|
| `open-source` (same as `main`) | open-source Cilium 1.20.5 for OpenShift 4.22, rendered from the upstream Helm chart | no subscription; community support only |
| `ocp-5.0` | open-source Cilium 1.20.6 for OpenShift 5.0 (and 4.22), plus a single-node overlay | same as `open-source`, on OpenShift 5.0 or SNO |
| `isovalent` | Isovalent Networking for Kubernetes 1.19.11-cee.1 (enterprise Cilium, Red Hat certified, installed by Isovalent's `clife` operator) | you have an Isovalent subscription |

Both branches share the E2E suite, the monitoring setup and the ACI guide. `git checkout isovalent` switches the whole kit.

## Repository layout

```
├── README.md                      you are here
├── AGENTS.md                      runbook for the agent that runs the verification on the bastion (CLAUDE.md points to it)
├── mirror/                        CONNECTED SIDE
│   ├── imageset-cilium.yaml           oc-mirror v2: 22 images (chart, connectivity test, FRR, Grafana)
│   ├── fetch-cilium-packages.sh       refreshes packages/ (only needed to bump versions)
│   └── mirror-signatures.py           carries sigstore signatures (.sig tags) of OpenShift/MCE images across the gap
├── packages/                      non-image packages, committed: Helm chart + linux-amd64 helm, cilium CLI, hubble CLI
│   └── unpack.sh                      run once on the bastion: verify sha256, unpack the tools
├── deploy/                        INSTALL AND DAY 2
│   ├── cilium-values-ocp.yaml         one values set for every phase (OpenShift, KPR, L2 + BGP, Ingress, Hubble, metrics)
│   ├── cilium-values-sno.yaml         overlay for single-node OpenShift (one operator replica), via EXTRA_VALUES=
│   ├── render-cilium-manifests.sh     day 0: CNO override + namespace + Cilium objects into <install-dir>/manifests
│   └── day2-apply-cilium.sh           day 2: re-render and apply to a running cluster (--diff / --apply)
├── examples/                      hand-run LoadBalancer smoke tests, hosted-cluster overlay
│   ├── phase2-l2-lb-test.yaml         L2 announcements (VM workers)
│   ├── phase3-bgp-lb-test.yaml        BGP (bare-metal workers)
│   └── hosted-cluster-values.yaml     overlay for a HyperShift hosted cluster (docs/hosted-clusters.md)
├── e2e/                           END-TO-END VERIFICATION (start with AGENTS.md)
│   ├── run.sh                         runner: list | preflight | <suite> | all | report | teardown
│   ├── config.env.example             every setting (copy to config.env)
│   ├── suites/                        00-preflight … 80-perf, one file per suite
│   ├── lib/                           shared bash + python helper
│   └── tools/                         collect-debug.sh, gen-catalog.py
├── monitoring/                    Grafana dashboards (official, from the chart), ServiceMonitors, Grafana installer
└── docs/
    ├── test-coverage.md               what is tested, pass criteria, where validated, known gaps
    ├── validation/                    results of runs on real clusters (OpenShift 5.0.6 + Cilium 1.20.6, 2026-12-26)
    ├── e2e-checks.md                  every check ID (generated)
    ├── aci-bgp-and-l2.md              Cisco ACI config for BGP from bare metal and for L2-announced VIPs
    ├── hosted-clusters.md             Cilium in a hosted cluster (MCE / HyperShift, Agent platform, disconnected)
    └── upstream/cilium-1.20.5/        offline copy of the Cilium 1.20.5 documentation (sources; valid for the 1.20.6 patch release)
```

**Carry across the gap:** the `oc-mirror` archive plus this repository. Everything that is not a container image is already in `packages/`.

Run every command below from the repository root.

## Phase 1: mirror
```bash
# connected side
oc mirror -c mirror/imageset-cilium.yaml file://cilium-mirror --v2
# carry cilium-mirror/ + this repo across, then on the bastion:
oc mirror -c mirror/imageset-cilium.yaml --from file://cilium-mirror docker://$REGISTRY --v2
./packages/unpack.sh
```
Also mirror the full OCP release payload as usual. `oc adm node-image create` (phase 3) needs nothing outside it.

No `oc-mirror` on the connected side (it is Linux-only, e.g. on a Mac)? `oc image mirror` copies the same list: map each `quay.io/cilium/<name>:<tag>` (and `ghcr.io/spiffe/...`, `docker.io/library/...`) to `$REGISTRY/<same path>:<tag>`.

## Phase 2: install (UPI)
1. `install-config.yaml`:
   - `networking.networkType: Cilium`
   - `clusterNetwork 10.128.0.0/14 hostPrefix 23`. This must match `deploy/cilium-values-ocp.yaml`.
   - `platform: none: {}`. This makes adding bare metal in phase 3 straightforward. With `platform: vsphere`, bare-metal workers are GA only from 4.22.13, and you must disable the vSphere CSI driver and clear the CCM `uninitialized` taint by hand.
2. Run `openshift-install create manifests --dir ~/ocp-install`, then:
   `REGISTRY=... API_INT=api-int.<cluster>.<domain> ./deploy/render-cilium-manifests.sh ~/ocp-install`
   Every image the script prints must start with `$REGISTRY`.
3. Run `openshift-install create ignition-configs --dir ~/ocp-install` and boot as usual. Nodes go Ready only once the Cilium agents are up.
4. Quick checks: `./packages/cilium status -n cilium --wait`, `oc get co network`, and `oc get ds -A | grep -i proxy` (must return nothing). `./e2e/run.sh health` does all of this and more, including `cilium connectivity test` with every image redirected to the mirror.
5. LB smoke test without BGP: see the header of `examples/phase2-l2-lb-test.yaml`.

### Phase 2, single-node OpenShift (bootstrap-in-place)
Same flow, with no bootstrap machine and no load balancer (`api`, `api-int` and `*.apps` all resolve to the node):
1. `install-config.yaml`: `controlPlane.replicas: 1`, `compute[0].replicas: 0`, `platform: none: {}`, `bootstrapInPlace.installationDisk: /dev/disk/by-path/...` (a stable path), plus the `networking` settings above.
2. `openshift-install create manifests`, then render with the overlay:
   `REGISTRY=... API_INT=api-int.<cluster>.<domain> EXTRA_VALUES=deploy/cilium-values-sno.yaml ./deploy/render-cilium-manifests.sh ~/ocp-install`
3. `openshift-install create single-node-ignition-config`, embed `bootstrap-in-place-for-live-iso.ign` into the RHCOS live ISO (`coreos-installer iso ignition embed`), and boot the node from it.
4. When workers join, go back to 2 operator replicas: `./deploy/day2-apply-cilium.sh --diff`, then `--apply`.

### Phase 2, hosted cluster (MCE / HyperShift)
A hosted cluster has no install-config and no day-0 manifests. Create the HostedCluster with `networkType: Other`, let the workers join (NotReady), then turn kube-proxy off in the guest and apply Cilium with `day2-apply-cilium.sh` and `examples/hosted-cluster-values.yaml` (`k8sServiceHost` = the per-worker kube-apiserver-proxy, `172.20.0.1:6443` by default). On OpenShift 5, also mirror the images' sigstore signatures (`mirror/mirror-signatures.py`) and let the discovery ISO find them. Step-by-step runbook: [`docs/hosted-clusters.md`](docs/hosted-clusters.md).

## Phase 3: add bare metal and BGP
1. Network team: configure the leaf ports and L3Out per `docs/aci-bgp-and-l2.md`. That doc also has the node-side bond/VLAN snippet for `nodes-config.yaml`.
2. Create the nodes config and ISO with `oc adm node-image create nodes-config.yaml`, boot the hosts, then run `oc adm node-image monitor --ip-addresses ...`. Approve the CSRs if there's no reverse DNS.
3. The Cilium DaemonSet lands on the new nodes by itself; no reinstall is needed.
4. BGP smoke test: label the nodes `lab.cilium.io/lb=bgp` and apply `examples/phase3-bgp-lb-test.yaml`. Its header lists the checks. Or go straight to `./e2e/run.sh lb-bgp`.

## Phase 4: verify end to end
`AGENTS.md` is the runbook, written so an agent on the disconnected bastion can follow it step by step. Coverage: `docs/test-coverage.md`. Results from a real OpenShift + Cilium cluster: `docs/validation/`.
```bash
cp e2e/config.env.example e2e/config.env      # fill in REGISTRY, L2 pool, BGP peers (ASK the owners)
export RUN_ID=$(date +%Y%m%d)-e2e
./e2e/run.sh preflight && ./e2e/run.sh health  # then: monitoring churn sts services netpol routes lb-l2 lb-bgp gateway [perf]
./e2e/run.sh report                            # e2e/results/$RUN_ID/report.md
./e2e/run.sh teardown
```
The suites need only `oc`, bash 4.4+, python3 and curl on the bastion, plus the mirrored images. The connectivity and perf tests also use `packages/cilium`.

## Phase 5: monitoring
The values file enables Cilium, Hubble and Envoy metrics.
- `./monitoring/install.sh scrape` adds ServiceMonitors for the OpenShift platform Prometheus.
- `REGISTRY=... ./monitoring/install.sh grafana` deploys Grafana 13.3.1 with the six official Cilium dashboards.
- `./e2e/run.sh monitoring` checks that every panel query returns data.

Details are in `monitoring/README.md`.

## Gotchas
- **Gateway API:** Cilium 1.20's Gateway API controller needs Gateway API CRDs v1.6.1 or newer. OpenShift 4.22 ships v1.4.1 (5.0 not re-checked yet) and its admission policy blocks replacing them, so the values keep `gatewayAPI.enabled: false` and enable **Cilium Ingress** (same Envoy) instead. See `AGENTS.md`, "Known limitations".
- **Firewall between the VM and bare-metal segments:** UDP 8472 (VXLAN), TCP 4240 (health) plus ICMP, TCP 4244 (Hubble), TCP 9962-9965 (metrics), and TCP 179 from the bare-metal nodes to the leaves. The full contract list is in `docs/aci-bgp-and-l2.md` §3.4.
- **MTU:** keep `MTU` in the values file at the lowest underlay MTU of both segments. If the VMs run at 1500 and the bare metal at 9000 and you let Cilium auto-detect, large pod packets between the two segments get dropped.
- **NSX segments:** if the VMs sit on NSX segments, the IP Discovery/SpoofGuard profile can drop ARP replies for the L2 VIPs. Raise the ARP binding limit or exempt the pool range.
- **L2 announcements:** one node answers ARP per VIP, so there's no load spreading before traffic enters the cluster, and `externalTrafficPolicy: Local` is not supported.
- **Day-2 lifecycle:** the day-0 manifests are applied once and not reconciled afterwards. Upgrade by rendering the same chart and values from ArgoCD, or with `./deploy/day2-apply-cilium.sh --diff` / `--apply`. That script keeps the existing Hubble TLS secrets, which a plain `helm template | oc apply` would regenerate on every run.
