# Isovalent Networking for Kubernetes 1.19 (enterprise Cilium) on OpenShift 4.22 UPI, air-gapped: lab kit

Install Isovalent's supported, Red Hat-certified Cilium as the CNI of a disconnected OpenShift 4.22 cluster (9 VMs first, bare metal added later), then verify it end to end and monitor it.

## Branches

| Branch | Cilium | Use it when |
|---|---|---|
| `open-source` (same as `main`) | open-source Cilium 1.20.5, rendered from the upstream Helm chart | no subscription; community support only |
| **`isovalent`** (this one) | Isovalent Networking for Kubernetes 1.19.11-cee.1 (enterprise Cilium, Red Hat certified, installed by Isovalent's `clife` operator) | you have an Isovalent subscription |

Both branches share the E2E suite, the monitoring setup and the ACI guide. `git checkout open-source` switches the whole kit.

**What changes on this branch:** Cilium is installed and managed by Isovalent's `clife` operator through one `CiliumConfig`, with images pinned by digest from Isovalent's registry. Three features this design uses need Isovalent's approval first (see the gotchas). Gateway API works on OpenShift 4.22, because 1.19 accepts the v1.4.1 CRDs that 4.22 ships. **Nothing here has run against a real Isovalent install yet:** the scripts were tested with a stand-in bundle (`docs/isovalent-subscription.md`, last section).

## Repository layout

```
├── README.md                      you are here
├── AGENTS.md                      runbook for the agent that runs the verification on the bastion (CLAUDE.md points to it)
├── mirror/                        CONNECTED SIDE
│   ├── imageset-isovalent-1.19.11.yaml oc-mirror v2: clife operator 1.19.11-cee.1 (+ its 8 images), test images, FRR, Grafana
│   └── fetch-isovalent-packages.sh     refreshes the public Isovalent CLIs in packages/
├── packages/                      committed: Isovalent cilium CLI v0.20.3-cee.2 + hubble CLI v1.19.9-cee.1 (linux-amd64)
│   ├── unpack.sh                      run once on the bastion: verify sha256, unpack the tools
│   └── isovalent/                     YOUR subscription files (OpenShift bundle) — ignored by git, this repo is public
├── deploy/                        INSTALL AND DAY 2
│   ├── ciliumconfig-ocp422.yaml       the CiliumConfig: one config for every phase (OpenShift, KPR, L2 + BGP, Ingress, Gateway API, Hubble, metrics)
│   ├── render-isovalent-manifests.sh  day 0: CNO override + Isovalent's bundle + this CiliumConfig into <install-dir>/manifests (checks gates + mirrors)
│   ├── day2-apply-ciliumconfig.sh     day 2: diff / apply the CiliumConfig to a running cluster (--diff / --apply)
│   ├── inspect-clife-image.sh         read-only: chart version, default images and feature levels of YOUR operator image
│   └── ciliumconfig.py                helper (stdlib only) used by the three scripts above
├── examples/                      hand-run LoadBalancer smoke tests
├── e2e/                           END-TO-END VERIFICATION (start with AGENTS.md)
│   ├── run.sh                         runner: list | preflight | <suite> | all | report | teardown
│   ├── config.env.example             every setting (copy to config.env)
│   ├── suites/                        00-preflight … 80-perf, one file per suite
│   ├── lib/                           shared bash + python helper
│   └── tools/                         collect-debug.sh, gen-catalog.py, ovn-migration-inventory.sh
├── monitoring/                    Grafana dashboards (from the 1.19 enterprise chart), ServiceMonitors, Grafana installer
└── docs/
    ├── isovalent-subscription.md      what the subscription gives you and what this kit needs from it; Isovalent docs offline
    ├── migration.md                   OVN-Kubernetes → Isovalent, open-source Cilium → Isovalent
    ├── test-coverage.md               what is tested, pass criteria, where validated, known gaps
    ├── e2e-checks.md                  every check ID (generated)
    ├── aci-bgp-and-l2.md              Cisco ACI config for BGP from bare metal and for L2-announced VIPs
    ├── build-offline-html.sh          builds the Cilium docs below into an offline HTML site
    └── upstream/cilium-1.19.11/       offline copy of the open-source Cilium 1.19.11 documentation (sources)
```

**Carry across the gap:** the `oc-mirror` archive, this repository, and `packages/isovalent/` (your bundle, which git doesn't carry).

Run every command below from the repository root.

## Phase 0: from the subscription
Details are in `docs/isovalent-subscription.md`.
1. Registry login for `containers.isovalent.com`, in the auth file oc-mirror uses (next to your Red Hat pull secret).
2. Isovalent's **OpenShift manifests bundle** for 1.19 from their docs portal, placed in `packages/isovalent/`.
3. A support case to approve **L2Announcement**, **IngressController** and **GatewayAPI**, or decide to disable the ones you don't get. Then set `spec.enterprise.featureGate.approved` in `deploy/ciliumconfig-ocp422.yaml`.

## Phase 1: mirror
```bash
# connected side (needs registry.redhat.io, registry.connect.redhat.com and containers.isovalent.com credentials)
oc mirror -c mirror/imageset-isovalent-1.19.11.yaml file://isovalent-mirror --v2 --image-timeout 30m
# carry isovalent-mirror/ + this repo + packages/isovalent/ across, then on the bastion:
oc mirror -c mirror/imageset-isovalent-1.19.11.yaml --from file://isovalent-mirror docker://$REGISTRY --v2
./packages/unpack.sh
./deploy/inspect-clife-image.sh $REGISTRY/clife@sha256:bf6a5f4bf65ca2ade8de249f954fba2f1505db8357079ac20acd6ac12f0a7827
```
`inspect-clife-image.sh` reads your operator image's chart: the Cilium version, every default image (mirror anything it lists that isn't covered yet) and the feature maturity levels the checks use.

Use `--image-timeout 30m` on slow links: oc-mirror's default is 10 minutes per image with 4 in parallel, and large multi-arch images can't finish in that time.

Also mirror the full OCP 4.22 release payload as usual. `oc adm node-image create` (phase 3) needs nothing outside it.

## Phase 2: install on the 9 VMs (UPI)
1. `install-config.yaml`:
   - `networking.networkType: Cilium`
   - `clusterNetwork 10.128.0.0/14 hostPrefix 23`. This must match `deploy/ciliumconfig-ocp422.yaml`.
   - `platform: none: {}`. This makes adding bare metal in phase 3 straightforward.
   - **`imageDigestSources`**: the OCP release mirrors plus the ones oc-mirror wrote to `working-dir/cluster-resources/idms-oc-mirror.yaml` for `containers.isovalent.com`. Every enterprise image is pinned by digest, and this is how the nodes find them in your mirror.
2. Run `openshift-install create manifests --dir ~/ocp-install`, then:
   `API_INT=api-int.<cluster>.<domain> ./deploy/render-isovalent-manifests.sh ~/ocp-install`
   It writes nothing unless the feature gates are approved, every bundle image is digest-pinned, and every Isovalent repository has a digest mirror. It also prints spec keys that Isovalent's sample CiliumConfig sets and this kit doesn't; carry over what Isovalent requires.
3. Run `openshift-install create ignition-configs --dir ~/ocp-install` and boot as usual. The `clife` operator (host network) installs Cilium; nodes go Ready once the agents are up.
4. Quick checks: `./packages/cilium status -n cilium --wait`, `oc -n cilium get ciliumconfig`, `oc get co network`, and `oc get ds -A | grep -i proxy` (must return nothing). `./e2e/run.sh preflight` (`P10`) and `./e2e/run.sh health` do all of this and more.
5. LB smoke test without BGP (needs L2Announcement approved): see the header of `examples/phase2-l2-lb-test.yaml`.

## Phase 3: add bare metal and BGP
1. Network team: configure the leaf ports and L3Out per `docs/aci-bgp-and-l2.md`, which also covers Isovalent's own BGP and BFD.
2. Create the nodes config and ISO with `oc adm node-image create nodes-config.yaml`, boot the hosts, then run `oc adm node-image monitor --ip-addresses ...`.
3. The Cilium DaemonSet lands on the new nodes by itself.
4. BGP smoke test: label the nodes `lab.cilium.io/lb=bgp` and apply `examples/phase3-bgp-lb-test.yaml`, or go straight to `./e2e/run.sh lb-bgp`. Open-source BGP (`CiliumBGPClusterConfig`) is Stable in enterprise and needs no approval.

## Phase 4: verify end to end
`AGENTS.md` is the runbook, written so an agent on the disconnected bastion can follow it step by step. Coverage: `docs/test-coverage.md`.
```bash
cp e2e/config.env.example e2e/config.env      # fill in REGISTRY (test images), L2 pool, BGP peers (ASK the owners)
export RUN_ID=$(date +%Y%m%d)-e2e
./e2e/run.sh preflight && ./e2e/run.sh health  # then: monitoring churn sts services netpol routes lb-l2 lb-bgp gateway [perf]
./e2e/run.sh report                            # e2e/results/$RUN_ID/report.md
./e2e/run.sh teardown
```

## Phase 5: monitoring
The CiliumConfig enables Cilium, Hubble and Envoy metrics. The enterprise chart uses the same metrics Services as open-source, so `monitoring/` is unchanged apart from the 1.19 dashboards.
- `./monitoring/install.sh scrape` adds ServiceMonitors for the OpenShift platform Prometheus. Label the namespace first if the bundle doesn't: `oc label ns cilium openshift.io/cluster-monitoring=true`.
- `REGISTRY=... ./monitoring/install.sh grafana` deploys Grafana 13.3.1 with the six Cilium dashboards.
- `./e2e/run.sh monitoring` checks that every panel query returns data.

## Day 2
Edit `deploy/ciliumconfig-ocp422.yaml`, then `./deploy/day2-apply-ciliumconfig.sh` (diff), then `--apply` (human approval). The `clife` operator reconciles and rolls the pods. Upgrades within 1.19 come from Isovalent: mirror the new `clife` bundle and follow their upgrade notes.

## Gotchas
- **Feature gates, the one that bites first:** with the defaults (`strict: true`, empty `approved`), enabling L2 announcements (Beta), Cilium Ingress or Gateway API (Limited) stops the agent and operator from starting. On day 0 that means the cluster never comes up. The render and day-2 scripts refuse such a config. Get the approvals, or disable the features and use the Stable path (BGP for LoadBalancer, the OpenShift router for ingress).
- **Subscription content stays out of git:** the repo is public, so `packages/isovalent/` and Isovalent's docs are never committed.
- **Gateway API:** enabled here, because Cilium 1.19 needs only Gateway API v1.4 standard kinds and OpenShift 4.22 installs v1.4.1. Verified with open-source 1.19.11 against the v1.4.1 standard CRDs (`docs/test-coverage.md`, C). It still needs the `GatewayAPI` approval. Don't touch OpenShift's CRD admission policy.
- **Firewall between the VM and bare-metal segments:** UDP 8472 (VXLAN), TCP 4240 (health) plus ICMP, TCP 4244 (Hubble), TCP 9962-9965 (metrics), and TCP 179 from the bare-metal nodes to the leaves (`docs/aci-bgp-and-l2.md` §3.4).
- **MTU:** keep `MTU` in the CiliumConfig at the lowest underlay MTU of both segments.
- **NSX segments:** the IP Discovery/SpoofGuard profile can drop ARP replies for L2 VIPs; raise the ARP binding limit or exempt the pool range.
- **L2 announcements:** one node answers ARP per VIP, so there's no load spreading before traffic enters the cluster, and `externalTrafficPolicy: Local` is not supported.
- **Hubble UI** is off: the chart's built-in UI uses open-source images (mirror them first, see the imageset), and Isovalent's Hubble UI (Enterprise) is a separate product.
- **Migrating instead of installing:** see `docs/migration.md`. From OVN-Kubernetes it is a full CNI swap with node reboots. From this kit's open-source branch (1.20.5) it would be a downgrade to 1.19.
