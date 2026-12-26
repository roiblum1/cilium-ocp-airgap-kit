# Moving an existing cluster to Isovalent

Two paths, very different in size:

| From | Size of the change | Who supports it |
|---|---|---|
| **OVN-Kubernetes** (OpenShift's default) | CNI replacement: new pod CIDR, **every node reboots, every pod restarts** | Isovalent (their doc, behind the customer login). Red Hat documents only OpenShift SDN → OVN-Kubernetes |
| **Open-source Cilium** (this kit's open-source install) | distribution swap: same datapath, CRDs and pod CIDR; agents roll like an upgrade, no reboots | Isovalent, **but only to the same or a newer minor version** |

Whichever path you take, open a case with Isovalent before touching a cluster that matters, and rehearse on a lab cluster first.

## A. OVN-Kubernetes → Isovalent (in place)

Isovalent's procedure: docs.isovalent.com, operations guide, "Migrating from OVN-Kubernetes" (customer login; **follow it for 1.19**). The open-source node-by-node "live" migration (`docs/upstream/cilium-1.19.11/installation/k8s-install-migration.rst`) does **not** apply: it needs a CNI that routes through the Linux stack (Flannel, Calico), and OVN-Kubernetes uses Open vSwitch.

### 1. Inventory: what stops working

```bash
./e2e/tools/ovn-migration-inventory.sh     # read-only; exit 1 = items to plan for
```

| Area | What to do |
|---|---|
| **Pod CIDR** | Cilium needs a new range that does not overlap OVN's. Every pod gets a new address: update firewalls, ACI contracts, `ipBlock` rules and allowlists that name the old range. |
| **OVN-only resources** | EgressIP, EgressFirewall, EgressQoS, EgressService, UserDefinedNetwork / ClusterUserDefinedNetwork, multicast (namespace annotation), `ovn-k8s-cni-overlay` secondary networks (layer2/localnet, used by OpenShift Virtualization). Replace them with Cilium/Isovalent features (for example Isovalent Egress Gateway) or drop them. |
| **AdminNetworkPolicy / BaselineAdminNetworkPolicy** | OVN-Kubernetes implements them. Check with Isovalent how 1.19's policy tiers cover them. |
| **Router NetworkPolicies** (`R04`) | The OpenShift-documented "allow from openshift-ingress" policy blocks the router on Cilium. Add a CiliumNetworkPolicy with `fromEntities: [host, remote-node]` (`R05`) **before** migrating. |
| **Service Mesh, OpenShift Virtualization, sandboxed containers** | keep `socketLB.hostNamespaceOnly: true` (already set in `isovalent/deploy/ciliumconfig-ocp422.yaml`). |
| **Feature approvals** | Have L2 announcements / Ingress / Gateway API approved first (`isovalent/docs/subscription.md`), or disable them; otherwise the agents won't start mid-migration. |
| **Health** | Only migrate a healthy cluster: all cluster operators Available and not Degraded, all nodes Ready, all MachineConfigPools Updated. |

### 2. Baseline: run the E2E suite on OVN-Kubernetes

The suite runs on OVN-Kubernetes too; the Cilium-specific checks SKIP. One run before and one after gives you two reports to compare:

```bash
RUN_ID=$(date +%Y%m%d)-before-ovn ./e2e/run.sh preflight     # then: churn sts services netpol routes
```

### 3. The procedure, in outline

This is the sequence from Cisco's validated design (FlashStack, OpenShift 4.18 bare metal, Isovalent 1.17). It is shown so you know what to expect; **use Isovalent's 1.19 document for the actual commands.**

1. Take the Cluster Network Operator out of CVO management (CVO override) and scale it to 0.
2. Pause the `master` and `worker` MachineConfigPools.
3. Patch `network.config` and `network.operator`: `networkType: Cilium`, the **new** cluster network, `deployKubeProxy: false`.
4. Apply Isovalent's manifests and the CiliumConfig. During the transition Cilium also attaches to OVN's `br-ex` bridge (`devices: br-ex,<nic>`) and runs next to Multus (`cni.exclusive: false`, `cni.confPath: /var/run/multus/cni/net.d`).
5. Point Multus's readiness indicator at Cilium's CNI config and restart the Multus DaemonSet.
6. Restart the API server pods and the MachineConfig operator and controller, scale the CNO back to 1, remove the CVO override.
7. **Unpause the pools: every node drains and reboots in turn.** The cluster is degraded until the last one is back. Several pools, unpaused one after another, reduce the impact.
8. Remove the `br-ex` device setting, restart Cilium, verify, then delete `openshift-ovn-kubernetes`.

Cisco's text has a typo in the step-8 cleanup: its `sed` matches `br-ex,ens5` where the config used `br-ex,eno5`.

### 4. After

```bash
RUN_ID=$(date +%Y%m%d)-after-isovalent ./e2e/run.sh preflight   # then health, netpol, services, routes, sts, churn, lb-*, gateway
```

Compare the two `report.md` files. `P10` confirms the enterprise build and the `clife` operator.

## B. Open-source Cilium → Isovalent

Enterprise is open-source Cilium plus enterprise features, so the pod network does not change: same eBPF datapath, same CRDs, same pod CIDR, LB pools and BGP objects keep working. The agents restart one node at a time, as in an upgrade; Cilium's L7 proxy connections reset when its Envoy restarts.

Two things decide whether you can do it:

1. **Version: same or newer minor only.** This kit's open-source install is **1.20.6**; Isovalent's newest release is **1.19.11-cee.1** (2026-12-04). Going from 1.20 to 1.19 is a downgrade, which Cilium supports only in limited cases (`operations/upgrade.rst`, rollback notes). Options:
   - Not installed yet, or can be rebuilt: install Isovalent 1.19 at day 0 with `isovalent/` (the clean path).
   - Running open-source 1.20 and must keep it: wait for Isovalent 1.20, then swap with Isovalent support's procedure.
2. **Ownership.** The open-source install applied rendered manifests once; Isovalent's `clife` operator manages everything through a CiliumConfig and Helm. The operator has to adopt the existing objects. Get the steps for a manifest-installed cluster from Isovalent support. For a sense of the shape, Project Syn's OpenShift guide (an OLM/GitOps install, not this kit's) switched the release, relabelled the cluster-scoped objects for the enterprise Helm release, and removed the old install's leftovers.

Carry the open-source values over only through `isovalent/deploy/ciliumconfig-ocp422.yaml`, which already has them, and get the feature approvals first: copied as-is, L2 announcements, Cilium Ingress and Gateway API stop the agents from starting.

## Sources

- Cisco CVD, FlashStack with Red Hat OpenShift (OVN-Kubernetes → Isovalent section): https://www.cisco.com/c/en/us/td/docs/unified_computing/ucs/UCS_CVDs/flashstack_ocp_baremetal_ucs_amd_imm.html
- Isovalent: https://docs.isovalent.com/operations-guide/migrating/ovn-kubernetes.html (customer login)
- Project Syn, Upgrade Cilium OSS to Cilium Enterprise (OpenShift 4): https://hub.syn.tools/cilium/how-tos/openshift4/upgrade-cilium-oss-to-cilium-enterprise.html
- Red Hat, no migration from third-party CNIs to OVN-Kubernetes: https://issues.redhat.com/browse/OCPBUGS-39568
