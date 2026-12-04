#!/usr/bin/env bash
# Read-only: before migrating a cluster from OVN-Kubernetes to Isovalent, list what the cluster uses that
# OVN-Kubernetes provides and Cilium does not (or does differently). See docs/migration.md.
#
#   ./e2e/tools/ovn-migration-inventory.sh            # prints a report; exit 0 = nothing found, 1 = items to plan for
#
# Changes nothing. Needs `oc` logged in with read access to the whole cluster.
set -uo pipefail
K=${KUBECTL:-$(command -v oc || command -v kubectl)}
found=0
row() { printf '%-44s %s\n' "$1" "$2"; }
hit() { found=1; row "$1" "$2"; }

echo "== network"
row "networkType" "$("$K" get network.config cluster -o jsonpath='{.spec.networkType}')"
row "clusterNetwork (pod CIDR; Cilium needs a NEW one)" "$("$K" get network.config cluster -o jsonpath='{range .spec.clusterNetwork[*]}{.cidr}/{.hostPrefix} {end}')"
row "serviceNetwork" "$("$K" get network.config cluster -o jsonpath='{.spec.serviceNetwork}')"
row "OVN gateway mode / ipsec" "$("$K" get network.operator cluster -o jsonpath='routingViaHost={.spec.defaultNetwork.ovnKubernetesConfig.gatewayConfig.routingViaHost} ipsec={.spec.defaultNetwork.ovnKubernetesConfig.ipsecConfig.mode}')"

echo; echo "== OVN-Kubernetes custom resources in use (each needs a Cilium/Isovalent equivalent or goes away)"
for crd in $("$K" get crd -o name 2>/dev/null | sed 's#.*/##' | grep -E '\.k8s\.ovn\.org$' | sort); do
  n=$("$K" get "$crd" -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
  (( n > 0 )) && hit "${crd%%.*}" "$n object(s)   e.g. $("$K" get "$crd" -A --no-headers 2>/dev/null | head -3 | awk '{print $1"/"$2}' | tr '\n' ' ')"
done

echo; echo "== policy"
for r in adminnetworkpolicies baselineadminnetworkpolicies; do
  n=$("$K" get "$r" --no-headers 2>/dev/null | wc -l | tr -d ' ')
  (( n > 0 )) && hit "$r (OVN implements them; check Isovalent policy tiers)" "$n object(s)"
done
n=$("$K" get networkpolicy -A --no-headers 2>/dev/null | wc -l | tr -d ' '); row "NetworkPolicies (kept; Cilium enforces them)" "$n"
rp=$("$K" get networkpolicy -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{" "}{.spec.ingress[*].from[*].namespaceSelector.matchLabels}{"\n"}{end}' 2>/dev/null \
     | grep -E 'policy-group.network.openshift.io/ingress|network.openshift.io/policy-group' | awk '{print $1}' | tr '\n' ' ')
[[ -n $rp ]] && hit "allow-from-router policies (break on Cilium, R04)" "$rp -> add fromEntities: [host, remote-node] (R05)"
ipb=$("$K" get networkpolicy -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{" "}{.spec.ingress[*].from[*].ipBlock.cidr}{" "}{.spec.egress[*].to[*].ipBlock.cidr}{"\n"}{end}' 2>/dev/null | awk 'NF>1{print $1}' | tr '\n' ' ')
[[ -n $ipb ]] && hit "NetworkPolicies with ipBlock (check pod-CIDR ranges)" "$ipb"

echo; echo "== multicast, secondary networks, VMs"
mc=$("$K" get ns -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.metadata.annotations.k8s\.ovn\.org/multicast-enabled}{"\n"}{end}' 2>/dev/null | awk '$2=="true"{print $1}' | tr '\n' ' ')
[[ -n $mc ]] && hit "namespaces with OVN multicast enabled" "$mc"
nad=$("$K" get network-attachment-definitions -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{" "}{.spec.config}{"\n"}{end}' 2>/dev/null | grep -E 'ovn-k8s-cni-overlay' | awk '{print $1}' | tr '\n' ' ')
[[ -n $nad ]] && hit "NADs of type ovn-k8s-cni-overlay (layer2/localnet)" "$nad"
vmi=$("$K" get vmi -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
(( vmi > 0 )) && hit "running VMs (OpenShift Virtualization)" "$vmi — plan VM networking with Isovalent first"
smcp=$("$K" get smcp,istio -A --no-headers 2>/dev/null | wc -l | tr -d ' ')
(( smcp > 0 )) && row "service mesh control planes" "$smcp — keep socketLB.hostNamespaceOnly: true"

echo; echo "== cluster health (migrate only from a healthy cluster)"
deg=$("$K" get co --no-headers 2>/dev/null | awk '$3!="True" || $5=="True"{print $1}' | tr '\n' ' ')
[[ -n $deg ]] && hit "cluster operators not Available or Degraded" "$deg" || row "cluster operators" "all Available, none Degraded"
nr=$("$K" get nodes --no-headers 2>/dev/null | awk '$2!="Ready"{print $1}' | tr '\n' ' ')
[[ -n $nr ]] && hit "nodes not Ready" "$nr" || row "nodes" "all Ready"
mcp=$("$K" get mcp --no-headers 2>/dev/null | awk '$3!="True"{print $1}' | tr '\n' ' ')
[[ -n $mcp ]] && hit "MachineConfigPools not Updated" "$mcp"

echo
(( found )) && { echo "RESULT: items above need a plan before migrating (docs/migration.md)."; exit 1; }
echo "RESULT: nothing OVN-specific found."
