# shellcheck shell=bash
# 10-health: Cilium + platform health before any load. Every FAIL here makes later results meaningless.

suite_main() {
  if ! need_cilium; then skip H00 "Cilium health" "Cilium not found in namespace $CILIUM_NS"; ocp_health; return; fi

  step "Cilium components"
  local d r
  d=$(jp ds cilium -n "$CILIUM_NS" -o jsonpath='{.status.desiredNumberScheduled}'); r=$(jp ds cilium -n "$CILIUM_NS" -o jsonpath='{.status.numberReady}')
  [[ $d == "$r" && $d -gt 0 ]] && pass H01 "cilium agents ready" "$r/$d" || fail H01 "cilium agents ready" "$r/$d"
  [[ $d == "$(wc -w <<<"$ALL_NODES")" ]] && pass H01 "one agent per node" "$d" || warn H01 "one agent per node" "agents=$d nodes=$(wc -w <<<"$ALL_NODES")"
  check H01 "cilium-operator available" "$K" -n "$CILIUM_NS" rollout status deploy/cilium-operator --timeout=60s
  kq get ds cilium-envoy -n "$CILIUM_NS" && check H01 "cilium-envoy ready (L7 proxy, Ingress, Gateway)" "$K" -n "$CILIUM_NS" rollout status ds/cilium-envoy --timeout=60s
  kq get deploy hubble-relay -n "$CILIUM_NS" && check H01 "hubble-relay available" "$K" -n "$CILIUM_NS" rollout status deploy/hubble-relay --timeout=60s
  info H01 "cilium pod restarts (total, baseline)" "$(cilium_restarts)"

  step "per-node agent status"
  local n st hl kpr
  for n in $ALL_NODES; do
    st=$(cdbg "$n" status --brief 2>&1 | tail -1)
    [[ $st == OK ]] && pass H02 "agent status on $n" || fail H02 "agent status on $n" "$st"
    hl=$(cdbg "$n" status --verbose 2>/dev/null | grep -m1 'Cluster health:' | awk '{print $3}')
    [[ -n $hl && ${hl%/*} == "${hl#*/}" ]] && pass H03 "cluster health from $n" "$hl reachable" || fail H03 "cluster health from $n" "${hl:-unknown} reachable (check UDP 8472 + TCP 4240 + ICMP between nodes)"
  done
  n=${SCHED_NODES%% *}
  kpr=$(cdbg "$n" status 2>/dev/null | grep -m1 -E '^KubeProxyReplacement:' | sed 's/^KubeProxyReplacement:[[:space:]]*//')
  [[ $kpr == True* ]] && pass H04 "KubeProxyReplacement active" "$kpr" || fail H04 "KubeProxyReplacement active" "${kpr:-unknown}"
  info H04 "routing / masquerading" "$(cdbg "$n" status 2>/dev/null | grep -E '^(Routing|Masquerading|Host Routing):' | tr -s ' ' | tr '\n' ';')"
  [[ -n ${CFG_mtu:-} ]] && info H04 "configured MTU" "$CFG_mtu"

  step "kube-proxy must be gone"
  local kp; kp=$("$K" get ds -A --no-headers 2>/dev/null | grep -i -E 'kube-proxy|ovnkube|openshift-sdn' | awk '{print $1"/"$2}' | tr '\n' ' ')
  [[ -z $kp ]] && pass H05 "no kube-proxy / OVN-K / SDN DaemonSets" || fail H05 "no kube-proxy / OVN-K / SDN DaemonSets" "$kp"
  if [[ $IS_OCP == 1 ]]; then
    local dkp; dkp=$(jp network.operator.openshift.io cluster -o jsonpath='{.spec.deployKubeProxy}' 2>/dev/null)
    [[ $dkp == false ]] && pass H05 "CNO deployKubeProxy=false" || fail H05 "CNO deployKubeProxy=false" "got '${dkp}'"
    local nt topo; nt=$(jp network.config.openshift.io cluster -o jsonpath='{.status.networkType}')
    topo=$(jp infrastructure.config.openshift.io cluster -o jsonpath='{.status.controlPlaneTopology}' 2>/dev/null)
    if [[ $nt == Cilium ]]; then pass H05 "cluster networkType" "$nt"
    # a HyperShift hosted cluster (control plane External) is created with networkType Other: HostedCluster has no Cilium value
    elif [[ $nt == Other && $topo == External && ${HAS_CILIUM:-0} == 1 ]]; then pass H05 "cluster networkType" "Other (hosted cluster, Cilium DaemonSet running)"
    else warn H05 "cluster networkType" "$nt"; fi
  fi

  step "IPAM"
  local cn missing=""
  for n in $ALL_NODES; do
    cn=$(jp ciliumnode "$n" -o jsonpath='{.spec.ipam.podCIDRs[0]}' 2>/dev/null)
    [[ -n $cn ]] || missing+="$n "
  done
  [[ -z $missing ]] && pass H06 "every CiliumNode has a pod CIDR" || fail H06 "every CiliumNode has a pod CIDR" "missing: $missing"
  info H06 "IPAM per node" "$(for n in $ALL_NODES; do printf '%s=%s; ' "$n" "$(cdbg "$n" status -o jsonpath='{.ipam.status}' 2>/dev/null | sed 's/, *$//')"; done)"

  ocp_health
  connectivity_test
}

ocp_health() {
  [[ $IS_OCP == 1 ]] || return 0
  step "OpenShift"
  local a dg
  a=$(jp co network -o jsonpath='{.status.conditions[?(@.type=="Available")].status}'); dg=$(jp co network -o jsonpath='{.status.conditions[?(@.type=="Degraded")].status}')
  [[ $a == True && $dg == False ]] && pass H07 "clusteroperator network Available, not Degraded" || fail H07 "clusteroperator network Available, not Degraded" "Available=$a Degraded=$dg"
  check H07 "multus DaemonSet ready" "$K" -n openshift-multus rollout status ds/multus --timeout=60s
  local bad; bad=$("$K" get co -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.conditions[?(@.type=="Available")].status}{" "}{.status.conditions[?(@.type=="Degraded")].status}{"\n"}{end}' | awk '$2!="True" || $3=="True" {print $1}' | tr '\n' ' ')
  [[ -z $bad ]] && pass H07 "all clusteroperators healthy" || warn H07 "all clusteroperators healthy" "unhealthy: $bad"
}

# cilium connectivity test with every image redirected to the mirror.
connectivity_test() {
  [[ $RUN_CONNECTIVITY_TEST == 1 ]] || { skip H09 "cilium connectivity test" "RUN_CONNECTIVITY_TEST=0"; return; }
  [[ -n $CILIUM_CLI ]] || { skip H09 "cilium connectivity test" "cilium CLI not found"; return; }
  step "cilium connectivity test (10-30 min)"
  local ns=cilium-test-1 m="" t
  [[ -n $REGISTRY ]] && m="${REGISTRY%/}/"
  # cilium-cli v0.20 also runs its CCNP tests in <prefix>-ccnp1 and <prefix>-ccnp2. On OpenShift their pods need the
  # same privileged SCC, or the client-ccnp Deployment never gets a pod and the whole test times out.
  # Pre-created through ns_create, they carry the e2e label, so `run.sh teardown` removes them too.
  local test_nss=("$ns" "${ns%-1}-ccnp1" "${ns%-1}-ccnp2")
  for t in "${test_nss[@]}"; do
    ns_create "$t" pod-security.kubernetes.io/enforce=privileged security.openshift.io/scc.podSecurityLabelSync=false
    [[ $IS_OCP == 1 ]] || continue
    cat <<EOF | kapply >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: e2e-privileged, namespace: $t}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:openshift:scc:privileged"}
subjects: [{apiGroup: rbac.authorization.k8s.io, kind: Group, name: "system:serviceaccounts:$t"}]
EOF
  done
  local args=(connectivity test -n "$CILIUM_NS" --test-namespace "${ns%-1}" --junit-file "$RUN_DIR/artifacts/connectivity-junit.xml" --timeout 60m)
  if [[ -n $m ]]; then
    args+=(--curl-image "${m}cilium/alpine-curl:v1.10.0" --json-mock-image "${m}cilium/json-mock:v1.4.1"
           --dns-test-server-image "${m}coredns/coredns:v1.15.0" --test-conn-disrupt-image "${m}cilium/test-connection-disruption:v0.0.18"
           --frr-image "${m}frrouting/frr:10.7.1" --socat-image "${m}alpine/socat:1.8.1.3"
           --echo-image "${m}k8s-staging-gateway-api/echo-advanced:v20251204-v1.4.1")
  fi
  if [[ -n $CT_EXTERNAL_TARGET ]]; then
    args+=(--external-target "$CT_EXTERNAL_TARGET" --external-other-target "$CT_EXTERNAL_TARGET")
    [[ -n $CT_EXTERNAL_IP ]] && args+=(--external-ip "$CT_EXTERNAL_IP")
    [[ -n $CT_EXTERNAL_OTHER_IP ]] && args+=(--external-other-ip "$CT_EXTERNAL_OTHER_IP")
    [[ -n $CT_EXTERNAL_CIDR ]] && args+=(--external-cidr "$CT_EXTERNAL_CIDR")
  else
    # no internet: drop every test that needs a target outside the cluster
    args+=(--test '!/pod-to-world' --test '!/pod-to-cidr' --test '!world' --test '!fqdn' --test '!cidr' --test '!external')
    info H09 "external tests excluded" "set CT_EXTERNAL_TARGET (+ CT_EXTERNAL_IP/OTHER_IP/CIDR) to an internal target to include them"
  fi
  log "$CILIUM_CLI ${args[*]}"
  local out="$RUN_DIR/artifacts/connectivity-test.log" rc
  "$CILIUM_CLI" "${args[@]}" > "$out" 2>&1; rc=$?
  local sumline; sumline=$(grep -E 'tests? (\([0-9]+ actions\) )?successful|tests failed|Test Report' "$out" | tail -2 | tr '\n' ' ')
  if (( rc == 0 )); then pass H09 "cilium connectivity test" "$sumline"
  else fail H09 "cilium connectivity test" "rc=$rc $sumline — see artifacts/connectivity-test.log; failing tests: $(grep -E '^\s*❌|\[=\] .*FAIL|Test \[.*\] .*failed|^timeout reached|^Error' "$out" | head -5 | tr '\n' ' ')"; fi
  ns_delete "${test_nss[@]}"
}
