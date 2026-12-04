# Cilium documentation (offline copy)

`cilium-1.19.11/` is the `Documentation/` tree from [cilium/cilium](https://github.com/cilium/cilium) at tag `v1.19.11` (commit `0ea77482ba48d34b488a3c95c4eae5159ddfd069`). Isovalent Networking for Kubernetes 1.19.11-cee.1, which this branch installs, is built on that open-source release. The tree is copied unchanged, except that the `_api` symlink (pointing to `../api` in the Cilium source tree) is left out.

These are the **open-source** docs. Isovalent's own documentation (enterprise features, the `clife` operator, the OpenShift bundle, migrations) lives behind the customer login at docs.isovalent.com. It isn't copied here, because this repository is public. See [`../isovalent-subscription.md`](../isovalent-subscription.md), "Isovalent docs offline".

## Reading them offline

The files are Sphinx reStructuredText sources. GitHub and any editor show them, and agents can grep them, but Sphinx-only directives show up as raw text. For the real site:

- **Rendered HTML (recommended):** on the connected side run `./docs/build-offline-html.sh`. It builds this exact version with Cilium's own docs builder and writes `docs/upstream/cilium-1.19.11-html.tar.gz`. On the bastion, extract it and open `index.html`, or run `python3 -m http.server 8000 -d docs/upstream/cilium-1.19.11-html`. Search works offline.
- docs.cilium.io has no PDF/zip download (the Read the Docs downloads are disabled for the project; checked 2026-12-04).

Online: https://docs.cilium.io/en/v1.19/

## Useful pages for this kit

| Topic | Path |
|---|---|
| OpenShift install | `cilium-1.19.11/installation/k8s-install-openshift-okd.rst`, `requirements-openshift.rst` |
| Migrating a cluster to Cilium (node-by-node; needs a Linux-routing CNI, so not OVN-Kubernetes) | `cilium-1.19.11/installation/k8s-install-migration.rst` |
| Upgrade / rollback notes | `cilium-1.19.11/operations/upgrade.rst` |
| Kube-proxy replacement | `cilium-1.19.11/network/kubernetes/kubeproxy-free.rst` |
| L2 announcements | `cilium-1.19.11/network/l2-announcements.rst` |
| LB IPAM | `cilium-1.19.11/network/lb-ipam.rst` |
| BGP control plane | `cilium-1.19.11/network/bgp-control-plane/` |
| Ingress / Gateway API | `cilium-1.19.11/network/servicemesh/ingress.rst`, `network/servicemesh/gateway-api/gateway-api.rst` |
| Hubble | `cilium-1.19.11/observability/` |
| Helm values reference (also the CiliumConfig `spec`) | `cilium-1.19.11/helm-values.rst` |

Licensed under Apache License 2.0 by the Cilium Authors; see `cilium-1.19.11/LICENSE`.
