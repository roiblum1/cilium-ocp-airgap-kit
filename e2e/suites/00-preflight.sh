# shellcheck shell=bash
# 00-preflight: everything the other suites assume. Fix every FAIL here before running anything else.

suite_main() {
  local ns; ns=$(ns_name preflight)
  cleanup_on_exit "$ns"

  step "tools"
  local t
  for t in python3 curl awk sed; do
    if command -v "$t" >/dev/null; then pass P01 "tool $t present"; else fail P01 "tool $t present" "install $t on the bastion"; fi
  done
  pass P01 "kube client" "$K ($("$K" version --client 2>/dev/null | head -1))"
  command -v openssl >/dev/null && pass P01 "tool openssl present" || warn P01 "tool openssl present" "TLS Ingress/Gateway tests will be skipped"
  if [[ -n $CILIUM_CLI ]]; then pass P01 "cilium CLI" "$CILIUM_CLI ($("$CILIUM_CLI" version --client 2>/dev/null | head -1))"
  elif [[ -f $PKG/cilium-linux-amd64.tar.gz ]]; then warn P01 "cilium CLI" "bundled but not unpacked — run ./packages/unpack.sh"
  else warn P01 "cilium CLI" "not in PATH or $PKG — connectivity test/perf will be skipped"; fi
  [[ -n $HUBBLE_CLI ]] && info P01 "hubble CLI" "$HUBBLE_CLI" || info P01 "hubble CLI" "not found (suites use the hubble binary inside the agent pods instead)"

  step "cluster access"
  if "$K" get --raw /readyz >/dev/null 2>&1; then pass P02 "API reachable"; else fail P02 "API reachable" "log in first (oc login ...)"; return; fi
  if [[ $("$K" auth can-i '*' '*' --all-namespaces 2>/dev/null) == yes ]]; then pass P02 "cluster-admin"
  else warn P02 "cluster-admin" "some suites create cluster-scoped Cilium objects and label nodes"; fi
  info P03 "platform" "openshift=$IS_OCP k8s=$K8S_SERVER nodes=$(wc -w <<<"$ALL_NODES") schedulable=$SCHED_COUNT"
  if (( SCHED_COUNT >= 2 )); then pass P03 "at least 2 schedulable nodes" "$SCHED_NODES"
  else fail P03 "at least 2 schedulable nodes" "cross-node tests need 2+ (have: $SCHED_NODES)"; fi

  step "cilium"
  if need_cilium; then
    pass P04 "Cilium DaemonSet in namespace $CILIUM_NS" "version $CILIUM_VERSION"
    info P05 "features" "kpr=${CFG_kube_proxy_replacement:-?} routing=${CFG_routing_mode:-?}/${CFG_tunnel_protocol:-} l2=${CFG_enable_l2_announcements:-false} bgp=${CFG_enable_bgp_control_plane:-false} ingress=${CFG_enable_ingress_controller:-false} gatewayAPI=${CFG_enable_gateway_api:-false} hubble=${CFG_enable_hubble:-false} l7proxy=${CFG_enable_l7_proxy:-?}"
    [[ ${CFG_kube_proxy_replacement:-} == true ]] && pass P05 "kube-proxy replacement enabled" || fail P05 "kube-proxy replacement enabled" "kube-proxy-replacement=${CFG_kube_proxy_replacement:-unset}"
    if [[ $CILIUM_VERSION == *-cee* ]]; then
      info P10 "distribution" "Isovalent Networking for Kubernetes $CILIUM_VERSION (enterprise)"
      local clife cc rdy
      clife=$("$K" -n "$CILIUM_NS" get deploy -o name 2>/dev/null | grep -m1 clife || true)
      if [[ -n $clife ]]; then
        rdy=$("$K" -n "$CILIUM_NS" get "$clife" -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null)
        [[ ${rdy%/*} == "${rdy#*/}" && -n ${rdy%/*} ]] && pass P10 "Isovalent operator (clife) ready" "${clife#*/} $rdy" \
          || fail P10 "Isovalent operator (clife) ready" "${clife#*/} ready=$rdy — config changes are not reconciled ($K -n $CILIUM_NS logs $clife)"
      else warn P10 "Isovalent operator (clife) ready" "no clife Deployment in $CILIUM_NS — CiliumConfig changes are not reconciled"; fi
      cc=$("$K" -n "$CILIUM_NS" get ciliumconfig -o jsonpath='{range .items[*]}{.metadata.name}{" approved="}{.spec.enterprise.featureGate.approved}{" strict="}{.spec.enterprise.featureGate.strict}{"\n"}{end}' 2>/dev/null)
      info P10 "CiliumConfig" "${cc:-none found}"
    else
      info P10 "distribution" "open-source Cilium $CILIUM_VERSION"
    fi
  else
    fail P04 "Cilium DaemonSet in namespace $CILIUM_NS" "not found — set CILIUM_NS, or this cluster does not run Cilium (Cilium-specific checks will SKIP)"
  fi

  step "Gateway API"
  local crds; crds=$("$K" get crd -o custom-columns='N:.metadata.name,V:.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version,C:.metadata.annotations.gateway\.networking\.k8s\.io/channel,S:.spec.versions[*].name' --no-headers 2>/dev/null | grep 'gateway.networking.k8s.io' | awk '{print $1"("$2","$3",served:"$4")"}' | sed 's/.gateway.networking.k8s.io//' | tr '\n' ' ')
  info P06 "Gateway API CRDs" "${crds:-none}"
  if "$K" get validatingadmissionpolicy openshift-ingress-operator-gatewayapi-crd-admission >/dev/null 2>&1; then
    info P06 "Gateway API CRDs are owned by the OpenShift Ingress Operator" "admission policy blocks installing/upgrading any gateway.networking.k8s.io CRD"
  fi
  local gcs; gcs=$("$K" get gatewayclass -o jsonpath='{range .items[*]}{.metadata.name}={.spec.controllerName}/Accepted:{.status.conditions[?(@.type=="Accepted")].status} {end}' 2>/dev/null)
  info P06 "GatewayClasses" "${gcs:-none}"
  if need_cilium && [[ ${CFG_enable_gateway_api:-} == true ]]; then
    local gerr; gerr=$("$K" -n "$CILIUM_NS" logs deploy/cilium-operator 2>/dev/null | grep 'Required GatewayAPI resources are not found' | tail -1 | sed 's/.*error="//; s/"$//; s/customresourcedefinitions.apiextensions.k8s.io //g; s/\\"//g; s/\\n/; /g')
    if [[ -n $gerr ]]; then
      local need="Cilium 1.19 (incl. Isovalent 1.19) needs GatewayClass/Gateway/HTTPRoute/GRPCRoute v1 + ReferenceGrant v1beta1 (Gateway API v1.4 standard); 1.20 needs >= v1.6.1 incl. TLSRoute v1 and ReferenceGrant v1"
      warn P06 "Cilium Gateway API controller active" "operator disabled it: $gerr — $need (see AGENTS.md: Known limitations)"
    elif "$K" get gatewayclass cilium >/dev/null 2>&1; then pass P06 "Cilium Gateway API controller active" "GatewayClass cilium exists"
    else warn P06 "Cilium Gateway API controller active" "no GatewayClass cilium (operator may need a restart after CRDs were installed)"; fi
  fi

  step "config sanity"
  [[ -n $REGISTRY ]] && info P08 "REGISTRY" "$REGISTRY" || warn P08 "REGISTRY" "empty: images are pulled from upstream registries (fails in a disconnected cluster)"
  local n ip bad=""
  if [[ -n $L2_POOL_START || -n $L2_POOL_STOP ]]; then
    if [[ -z $L2_POOL_START || -z $L2_POOL_STOP ]]; then fail P08 "L2 pool" "set both L2_POOL_START and L2_POOL_STOP"
    else
      for n in $NODE_IPS; do ip=${n#*=}; python3 "$HELPERS" in-range "$ip" "$L2_POOL_START" "$L2_POOL_STOP" 2>/dev/null && bad+="$n "; done
      [[ -z $bad ]] && pass P08 "L2 pool $L2_POOL_START-$L2_POOL_STOP does not contain node IPs" || fail P08 "L2 pool does not contain node IPs" "overlaps: $bad"
    fi
  else skip P08 "L2 pool" "L2_POOL_START/STOP empty: lb-l2 suite and LB-based ingress tests will SKIP"; fi
  if [[ -n $L2_POOL_START && -z $L2_NODES && -n $BGP_NODES ]]; then
    warn P08 "L2_NODES" "empty: using all workers except BGP_NODES — set L2_NODES to the VM workers explicitly"
  fi
  for n in ${L2_NODES//,/ }; do [[ ",$BGP_NODES," == *",$n,"* ]] && warn P08 "node $n is in both L2_NODES and BGP_NODES" "it may answer ARP for VM-subnet VIPs from the bare-metal segment"; done
  for n in ${L2_NODES//,/ } ${BGP_NODES//,/ }; do
    "$K" get node "$n" >/dev/null 2>&1 || fail P08 "node $n (from L2_NODES/BGP_NODES) exists"
  done
  if [[ -n $BGP_NODES || -n $BGP_PEERS || -n $BGP_POOL_CIDR ]]; then
    if [[ -z $BGP_NODES || -z $BGP_PEERS || -z $BGP_POOL_CIDR ]]; then fail P08 "BGP config complete" "need BGP_NODES, BGP_PEERS and BGP_POOL_CIDR"
    else
      bad=""; for n in $NODE_IPS; do python3 "$HELPERS" in-cidr "${n#*=}" "$BGP_POOL_CIDR" && bad+="$n "; done
      [[ -z $bad ]] && pass P08 "BGP pool $BGP_POOL_CIDR does not contain node IPs" || fail P08 "BGP pool does not contain node IPs" "$bad"
      [[ $BGP_PEERS =~ ^([0-9.]+:[0-9]+,?)+$ ]] && pass P08 "BGP_PEERS format ip:asn" || fail P08 "BGP_PEERS format ip:asn" "got '$BGP_PEERS'"
    fi
  else skip P08 "BGP config" "BGP_* empty: lb-bgp suite will SKIP"; fi
  local other; other=$("$K" get ciliumloadbalancerippools -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}' 2>/dev/null)
  [[ -n $other ]] && info P08 "existing LB IP pools" "$other (a pool without serviceSelector also hands IPs to the test services)"

  step "external client (EXT_SH=$EXT_SH)"
  if out=$(ext_sh 'curl --version | head -1' 2>&1); then pass P09 "external client runs curl" "$out"
  else fail P09 "external client runs curl" "$out — fix EXT_SH"; fi

  step "images (pull test from $( [[ -n $REGISTRY ]] && echo "$REGISTRY" || echo upstream ))"
  ns_create "$ns"
  local i
  for i in echo curl busybox netperf; do
    cat <<EOF | kapply >/dev/null
apiVersion: v1
kind: Pod
metadata: {name: pull-$i, namespace: $ns}
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: $(img "$i")
    command: [sh, -c, "exit 0"]
$(secctx 4)
EOF
  done
  for i in echo curl busybox netperf; do
    local phase="" reason="" s=$SECONDS
    while (( SECONDS - s < 240 )); do
      phase=$("$K" -n "$ns" get pod "pull-$i" -o jsonpath='{.status.phase}' 2>/dev/null)
      reason=$("$K" -n "$ns" get pod "pull-$i" -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}' 2>/dev/null)
      [[ $phase == Succeeded || $phase == Failed || $reason == ErrImagePull || $reason == ImagePullBackOff || $reason == InvalidImageName ]] && break
      sleep 3
    done
    if [[ $phase == Succeeded ]]; then pass P07 "image $i pulls and runs" "$(img "$i")"
    elif [[ $i == netperf ]]; then warn P07 "image $i pulls and runs" "$(img "$i") phase=$phase $reason (only the perf suite needs it)"
    else fail P07 "image $i pulls and runs" "$(img "$i") phase=$phase $reason"; fi
  done
  cp "$RUN_DIR/discovered.env" "$RUN_DIR/artifacts/discovered.env" 2>/dev/null
}
