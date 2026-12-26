# Using your Isovalent subscription with this kit

The `isovalent/` folder installs **Isovalent Networking for Kubernetes 1.19.11-cee.1**, Isovalent's supported enterprise Cilium, Red Hat certified for OpenShift. Most of what it needs is public. Four things come only with the subscription, and the kit stops with a clear message if one is missing.

## What you need from the subscription

| # | What | Where you get it | Where it goes | Used by |
|---|---|---|---|---|
| 1 | **Registry login for `containers.isovalent.com`** (every Cilium image) | Isovalent customer portal / your Isovalent contact | the auth file oc-mirror uses on the connected side: `podman login containers.isovalent.com --authfile ~/.config/containers/auth.json` | `oc mirror` with `isovalent/mirror/imageset-isovalent-1.19.11.yaml` |
| 2 | **OpenShift manifests bundle** for 1.19 (namespace, CRDs, RBAC, the `clife` operator, a sample `CiliumConfig`) | Isovalent docs portal, "Install on Red Hat OpenShift" (customer login) | `isovalent/packages/bundle/` (ignored by git), carried across with the repo | `isovalent/deploy/render-isovalent-manifests.sh` (day 0) |
| 3 | **Feature approvals** for what this design uses beyond "Stable" | a support case with Isovalent | `spec.enterprise.featureGate.approved` in `isovalent/deploy/ciliumconfig-ocp422.yaml` | the chart refuses to start the agent without them |
| 4 | **Support** for migrations and anything not covered here | Isovalent support | | `docs/migration.md` |

You also need your **Red Hat pull secret** (you already have it for OpenShift): `registry.redhat.io` serves the certified-operator catalog and `registry.connect.redhat.com` serves the `clife` operator bundle.

### Feature approvals (item 3): why the default config doesn't boot

The enterprise chart grades every feature (Stable, Limited, Beta, Alpha). With the default `enterprise.featureGate.strict: true`, the **agent and operator refuse to start** when a feature above "Stable" is enabled without being listed in `enterprise.featureGate.approved`. This kit's design uses three such features (levels from the 1.19 chart):

| Feature | Level | Setting | Why the kit uses it | Stable alternative |
|---|---|---|---|---|
| `L2Announcement` | Beta | `l2announcements.enabled` | LoadBalancer VIPs on the VM workers (phase 2) | BGP from the VMs too, or no LoadBalancer on the VMs |
| `IngressController` | Limited | `ingressController.enabled` | Cilium Ingress (Envoy) for north-south | the OpenShift router |
| `GatewayAPI` | Limited | `gatewayAPI.enabled` | Cilium Gateway API (works with OpenShift 4.22's v1.4.1 CRDs) | OpenShift's own Gateway API (Ingress Operator + OpenShift Service Mesh) |
| `BFD` (optional) | Limited | `enterprise.bfd.enabled` | sub-second BGP failover towards ACI | BGP hold timers (what the kit uses) |

Ask Isovalent to approve the ones you want, then list them, for example `approved: [L2Announcement, IngressController, GatewayAPI]`. Until then `isovalent/deploy/render-isovalent-manifests.sh` and `isovalent/deploy/day2-apply-ciliumconfig.sh` stop before writing anything. Your build may grade features differently: after mirroring, run `./isovalent/deploy/inspect-clife-image.sh $REGISTRY/clife@sha256:...`. It reads the levels from your operator image into `isovalent/packages/bundle/feature-maturity.tsv`, and both scripts use that file instead of the built-in table.

Setting `strict: false` only turns the refusal into a warning. It runs a configuration Isovalent hasn't approved, so don't use it as a shortcut.

## Isovalent docs offline

- docs.isovalent.com is customer-only (Read the Docs for Business behind single sign-on). I found no public PDF or offline export (searched 2026-12-04).
- Ways to get them into the air-gapped site:
  1. After logging in, check the docs' version/flyout menu for **Downloads**. Read the Docs offers PDF/HTML/ePub per project when the owner enables it.
  2. Ask your Isovalent contact for an offline copy of the 1.19 docs for a disconnected site.
  3. Save the pages you need as PDF from the browser: Install on Red Hat OpenShift, feature gates / maturity, BGP (open-source and enterprise), upgrade, migration from OVN-Kubernetes.
- **Never commit them here.** This repository is public. Keep them on the bastion, or in `isovalent/packages/bundle/` (git ignores it).
- What is offline in this repo: the open-source **1.19.11** docs, the base of enterprise 1.19 (`docs/upstream/`, plus `docs/build-offline-html.sh` for a browsable HTML version).

## Public facts this kit relies on (checked 2026-12-04)

| Fact | Source |
|---|---|
| OpenShift operator: package **`clife`** in `registry.redhat.io/redhat/certified-operator-index`, channel `1.19` (default), latest bundle `clife.v1.19.11-cee.1` (2026-12-03), certified for OpenShift 4.14-4.22 and 5.0 | Red Hat certified catalog API |
| Its 8 images (`containers.isovalent.com/*`, pinned by digest) | the bundle's `relatedImages`, listed in `isovalent/mirror/imageset-isovalent-1.19.11.yaml` |
| `CiliumConfig` is `cilium.io/v1alpha1`; its `spec` is Helm values of the enterprise chart embedded in the operator image (`/manifests`) | the public `quay.io/isovalent/clife:v1.19.3-pre.1` image |
| Feature maturity levels and the strict feature gate | `templates/enterprise_features_validate.yaml` in that chart |
| CLIs: `cilium` v0.20.3-cee.2 (github.com/isovalent/cilium-cli-releases), `hubble` v1.19.9-cee.1 (github.com/isovalent/hubble-releases) | public GitHub releases |
| `quay.io/isovalent/*-ubi` is public but stops at v1.19.9-cee.1 (operator: 1.18); 1.19.11 is only on `containers.isovalent.com` | `skopeo list-tags` |
| Cilium 1.19 Gateway API: required GatewayClass/Gateway/HTTPRoute/GRPCRoute v1 + ReferenceGrant v1beta1; TLSRoute optional | `operator/pkg/gateway-api/cell.go` at v1.19.11, and a run of open-source 1.19.11 against the v1.4.1 standard CRDs (`docs/test-coverage.md`, D) |

All of this came from public sources. **Nothing in `isovalent/` was run against a real Isovalent install** (the Gateway API check used open-source 1.19.11). The day-0 and day-2 scripts were tested against a stand-in bundle, and `inspect-clife-image.sh` against the public 1.19 pre-release operator image. Expect to adjust details once you have the real bundle; the render script prints what differs (for example spec keys the bundle sets that this kit doesn't).
