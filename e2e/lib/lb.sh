# shellcheck shell=bash
# LoadBalancer infrastructure shared by 50-lb-l2, 60-lb-bgp and 70-ingress-gateway.
# Pools/policies are cluster objects named e2e-*, labelled $E2E_LABEL=true; they stay until `run.sh teardown`.
# Services opt in with the label lb.cilium.io/mode=l2 or lb.cilium.io/mode=bgp (same labels as phase2/phase3 files).

L2_NODE_LABEL="e2e.cilium.io/l2"
BGP_NODE_LABEL="e2e.cilium.io/bgp"

# L2 candidates: L2_NODES, else schedulable workers minus the BGP (bare-metal) nodes — a bare-metal node
# winning the lease would answer ARP for a VM-subnet VIP on the wrong segment.
l2_nodes() {
  local n=${L2_NODES:-}
  if [[ -z $n ]]; then
    n=$(comm -12 <(tr ' ' '\n' <<<"$SCHED_NODES" | sort) <(tr ' ' '\n' <<<"$WORKER_NODES" | sort) | grep -v -x -F -f <(tr ',' '\n' <<<"${BGP_NODES:-}" | grep . || echo '#none#') | tr '\n' ' ')
    [[ -z ${n// /} ]] && n=$SCHED_NODES
  fi
  echo "${n//,/ }"
}

pool_ok() { # pool_ok <name> → 0 unless the pool reports a conflict
  [[ $("$K" get ciliumloadbalancerippool "$1" -o jsonpath='{.status.conditions[?(@.type=="cilium.io/PoolConflict")].status}' 2>/dev/null) != True ]]
}

# ensure_l2 → 0 when L2 announcements are usable; prints why not otherwise
ensure_l2() {
  need_cilium || { echo "Cilium not present"; return 1; }
  [[ ${CFG_enable_l2_announcements:-} == true ]] || { echo "l2announcements.enabled=false in cilium-config"; return 1; }
  [[ -n $L2_POOL_START && -n $L2_POOL_STOP ]] || { echo "L2_POOL_START/L2_POOL_STOP not set"; return 1; }
  label_nodes "$L2_NODE_LABEL=true" "$(l2_nodes | tr ' ' ',')"
  cat <<EOF | kapply >/dev/null || { echo "could not apply L2 pool/policy"; return 1; }
apiVersion: cilium.io/v2
kind: CiliumLoadBalancerIPPool
metadata: {name: e2e-l2-pool, labels: {$E2E_LABEL: "true"}}
spec:
  blocks: [{start: "$L2_POOL_START", stop: "$L2_POOL_STOP"}]
  serviceSelector: {matchLabels: {lb.cilium.io/mode: l2}}
---
apiVersion: cilium.io/v2alpha1
kind: CiliumL2AnnouncementPolicy
metadata: {name: e2e-l2, labels: {$E2E_LABEL: "true"}}
spec:
  serviceSelector: {matchLabels: {lb.cilium.io/mode: l2}}
  nodeSelector: {matchLabels: {$L2_NODE_LABEL: "true"}}
$( [[ -n $L2_INTERFACES ]] && printf '  interfaces: ["%s"]\n' "$L2_INTERFACES" )
  loadBalancerIPs: true
  externalIPs: false
EOF
  sleep 2
  pool_ok e2e-l2-pool || { echo "pool e2e-l2-pool conflicts with another pool (phase2 lab-l2-pool with the same range?) — delete one of them"; return 1; }
}

bgp_peer_list() { tr ',' '\n' <<<"$BGP_PEERS" | grep .; }   # ip:asn per line

ensure_bgp() {
  need_cilium || { echo "Cilium not present"; return 1; }
  [[ ${CFG_enable_bgp_control_plane:-} == true ]] || { echo "bgpControlPlane.enabled=false in cilium-config"; return 1; }
  [[ -n $BGP_NODES && -n $BGP_PEERS && -n $BGP_POOL_CIDR ]] || { echo "BGP_NODES/BGP_PEERS/BGP_POOL_CIDR not set"; return 1; }
  local other; other=$("$K" get ciliumbgpclusterconfigs -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null | grep -v '^e2e-bgp$' | tr '\n' ' ')
  [[ -z ${other// /} ]] || { echo "other CiliumBGPClusterConfig present ($other) — two configs selecting one node conflict; delete it (e.g. phase3 lab-bgp) first"; return 1; }
  label_nodes "$BGP_NODE_LABEL=true" "$BGP_NODES"
  local secns=${CFG_bgp_secrets_namespace:-kube-system} auth="" peers="" ip asn i=0
  if [[ -n $BGP_PASSWORD ]]; then
    "$K" -n "$secns" create secret generic e2e-bgp-auth --from-literal=password="$BGP_PASSWORD" --dry-run=client -o yaml \
      | "$K" label --local -f - "$E2E_LABEL=true" -o yaml | kapply >/dev/null
    auth="  authSecretRef: e2e-bgp-auth"
  fi
  while IFS=: read -r ip asn; do
    i=$((i+1))
    peers+="    - {name: peer-$i, peerASN: $asn, peerAddress: \"$ip\", peerConfigRef: {name: e2e-bgp-peer}}
"
  done < <(bgp_peer_list)
  cat <<EOF | kapply >/dev/null || { echo "could not apply BGP objects"; return 1; }
apiVersion: cilium.io/v2
kind: CiliumLoadBalancerIPPool
metadata: {name: e2e-bgp-pool, labels: {$E2E_LABEL: "true"}}
spec:
  allowFirstLastIPs: "No"      # never hand out the network/broadcast address of the CIDR
  blocks: [{cidr: "$BGP_POOL_CIDR"}]
  serviceSelector: {matchLabels: {lb.cilium.io/mode: bgp}}
---
apiVersion: cilium.io/v2
kind: CiliumBGPClusterConfig
metadata: {name: e2e-bgp, labels: {$E2E_LABEL: "true"}}
spec:
  nodeSelector: {matchLabels: {$BGP_NODE_LABEL: "true"}}
  bgpInstances:
  - name: e2e
    localASN: $BGP_LOCAL_ASN
    peers:
${peers%$'\n'}
---
apiVersion: cilium.io/v2
kind: CiliumBGPPeerConfig
metadata: {name: e2e-bgp-peer, labels: {$E2E_LABEL: "true"}}
spec:
$auth
  timers: {holdTimeSeconds: $BGP_HOLD_TIME, keepAliveTimeSeconds: $BGP_KEEPALIVE}
  gracefulRestart: {enabled: true, restartTimeSeconds: 15}
  families:
  - afi: ipv4
    safi: unicast
    advertisements: {matchLabels: {advertise: e2e-bgp}}
---
apiVersion: cilium.io/v2
kind: CiliumBGPAdvertisement
metadata: {name: e2e-bgp-lb, labels: {$E2E_LABEL: "true", advertise: e2e-bgp}}
spec:
  advertisements:
  - advertisementType: Service
    service: {addresses: [LoadBalancerIP]}
    selector: {matchLabels: {lb.cilium.io/mode: bgp}}
EOF
  sleep 2
  pool_ok e2e-bgp-pool || { echo "pool e2e-bgp-pool conflicts with another pool"; return 1; }
}

# peer_state <node> <peer-ip> → established|active|idle|... from CiliumBGPNodeConfig status
peer_state() {
  "$K" get ciliumbgpnodeconfig "$1" -o jsonpath="{.status.bgpInstances[*].peers[?(@.peerAddress==\"$2\")].peeringState}" 2>/dev/null
}
all_established() { local n ip _a; for n in ${BGP_NODES//,/ }; do while IFS=: read -r ip _a; do [[ $(peer_state "$n" "$ip") == established ]] || return 1; done < <(bgp_peer_list); done; }
peers_summary() { local n ip _a s=""; for n in ${BGP_NODES//,/ }; do while IFS=: read -r ip _a; do s+="$n->$ip:$(peer_state "$n" "$ip") "; done < <(bgp_peer_list); done; echo "${s:-none}"; }

# lb_svc <ns> <name> <app> <l2|bgp> [externalTrafficPolicy]
lb_svc() {
  local cls; [[ $4 == l2 ]] && cls=io.cilium/l2-announcer || cls=io.cilium/bgp-control-plane
  cat <<EOF
apiVersion: v1
kind: Service
metadata: {name: $2, namespace: $1, labels: {lb.cilium.io/mode: $4}}
spec:
  type: LoadBalancer
  loadBalancerClass: $cls
  externalTrafficPolicy: ${5:-Cluster}
  selector: {app: $3}
  ports: [{name: http, port: 80, targetPort: 8080}]
EOF
}

wait_lb_ip() { # wait_lb_ip <ns> <svc> [timeout] → prints IP
  local s=$SECONDS ip=""
  while (( SECONDS - s < ${3:-60} )); do ip=$(lb_ip "$1" "$2"); [[ -n $ip ]] && { echo "$ip"; return 0; }; sleep 1; done
  return 1
}

# recovered <load-file> → 0 if the last 5 samples are all 2xx/3xx
recovered() { tail -5 "$1" | awk '$2 !~ /^[23]/ {bad=1} END {exit bad}'; }
