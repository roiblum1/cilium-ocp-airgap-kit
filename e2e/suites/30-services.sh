# shellcheck shell=bash
# 30-services: east-west service load balancing done by Cilium's kube-proxy replacement.

suite_main() {
  local ns; ns=$(ns_name svc)
  cleanup_on_exit "$ns"
  # privileged PSA: V05 runs a hostNetwork pod
  ns_create "$ns" pod-security.kubernetes.io/enforce=privileged security.openshift.io/scc.podSecurityLabelSync=false
  local rep=$(( SCHED_COUNT < 3 ? 3 : SCHED_COUNT ))

  step "setup: $rep backends, client on every node"
  echo_deploy "$ns" be "$rep" | kapply >/dev/null
  svc "$ns" be be | kapply >/dev/null
  svc "$ns" be-aff be ClusterIP "  sessionAffinity: ClientIP" | kapply >/dev/null
  svc "$ns" be-local be ClusterIP "  internalTrafficPolicy: Local" | kapply >/dev/null
  svc "$ns" be-np be NodePort | kapply >/dev/null
  client_ds "$ns" client | kapply >/dev/null
  wait_ready "$ns" deploy/be 180 || fail V00 "backends Ready"
  wait_ready "$ns" ds/client 180 || fail V00 "clients Ready"
  local backends clients; backends=$(pods_wide "$ns" be); clients=$(pods_wide "$ns" client)
  info V00 "backends" "$(awk '{printf "%s@%s ", $1, $2}' <<<"$backends")"

  step "V01 ClusterIP distribution from every node"
  local c node all="$RUN_DIR/artifacts/svc-dist-all.txt" f
  : > "$all"
  while read -r c node _; do
    f="$RUN_DIR/artifacts/svc-dist-$node.txt"
    hits "$ns" "$c" "http://be.$ns.svc:8080/" "$LB_REQUESTS" > "$f"
    cat "$f" >> "$all"
    dist_check V01 "ClusterIP balances from $node" "$f" "$rep" 60
  done <<<"$clients"
  dist_check V01 "ClusterIP balances (all clients)" "$all" "$rep" 35

  step "V02 sessionAffinity: ClientIP"
  c=$(head -1 <<<"$clients" | awk '{print $1}')
  f="$RUN_DIR/artifacts/svc-affinity.txt"
  hits "$ns" "$c" "http://be-aff.$ns.svc:8080/" 40 > "$f"
  local distinct; distinct=$(grep '^Hostname=' "$f" | sort -u | wc -l | tr -d ' ')
  [[ $distinct == 1 && $(grep -c ERR "$f") == 0 ]] && pass V02 "all requests stick to one backend" "$(sort -u "$f" | tr '\n' ' ')" \
    || fail V02 "all requests stick to one backend" "distinct=$distinct errors=$(grep -c ERR "$f")"

  step "V03 internalTrafficPolicy: Local"
  local localbe ok=1 tested=0 got
  while read -r c node _; do
    localbe=$(awk -v n="$node" '$2==n {print "Hostname="$1}' <<<"$backends" | sort)
    [[ -z $localbe ]] && continue
    tested=$((tested+1))
    got=$(hits "$ns" "$c" "http://be-local.$ns.svc:8080/" 20 | sort -u)
    if [[ $(comm -13 <(echo "$localbe") <(echo "$got")) != "" ]]; then ok=0; log "node $node: got $(echo $got) expected subset of $(echo $localbe)"; fi
  done <<<"$clients"
  (( tested == 0 )) && skip V03 "internalTrafficPolicy Local" "no node has both a client and a backend" || {
    (( ok )) && pass V03 "only node-local backends answer" "$tested nodes checked" || fail V03 "only node-local backends answer"; }

  step "V04 NodePort (kube-proxy replacement) from outside the cluster"
  local np nip bad=""; np=$(jp svc be-np -n "$ns" -o jsonpath='{.spec.ports[0].nodePort}')
  for nip in $NODE_IPS; do
    ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code}' http://${nip#*=}:$np/" 2>/dev/null | grep -q 200 || bad+="${nip%%=*} "
  done
  [[ -z $bad ]] && pass V04 "NodePort $np answers on every node" || fail V04 "NodePort $np answers on every node" "no answer from: $bad (firewall? nodePort range 30000-32767 must be open from the client)"

  step "V05 host-network client -> ClusterIP (socket LB in the host namespace)"
  if [[ $IS_OCP == 1 ]]; then
    cat <<EOF | kapply >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: e2e-hostnetwork, namespace: $ns}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:openshift:scc:hostnetwork-v2"}
subjects: [{kind: ServiceAccount, name: default, namespace: $ns}]
EOF
  fi
  client_pod "$ns" hostclient | sed 's/^spec:/spec:\n  hostNetwork: true/' | kapply >/dev/null
  if wait_ready "$ns" hostclient 120; then
    f="$RUN_DIR/artifacts/svc-hostnet.txt"
    hits "$ns" hostclient "http://$(svc_ip "$ns" be):8080/" 60 > "$f"
    dist_check V05 "ClusterIP from a hostNetwork pod" "$f" "$rep" 70
  else fail V05 "hostNetwork client Ready" "$("$K" -n "$ns" get pod hostclient -o jsonpath='{.status.conditions}' | tail -c 300)"; fi

  step "V06 plain TCP through ClusterIP"
  c=$(head -1 <<<"$clients" | awk '{print $1}')
  got=$(kexec "$ns" "$c" sh -c "printf 'hello-tcp\n' | nc -w 3 be.$ns.svc 9090" 2>&1 | tr '\n' ' ')
  [[ $got == *hello-tcp* ]] && pass V06 "TCP echo via ClusterIP:9090" || fail V06 "TCP echo via ClusterIP:9090" "${got:0:200}"
  got=$(kexec "$ns" "$c" nslookup "kubernetes.default.svc.cluster.local" 2>&1 | grep -c '^Address' || true)
  (( got >= 1 )) && pass V06 "cluster DNS (UDP via the DNS ClusterIP)" || fail V06 "cluster DNS (UDP via the DNS ClusterIP)"

  step "V07 backend scale down/up under load (${LOAD_SECONDS}s)"
  local lf="$RUN_DIR/artifacts/svc-scale-load.txt" lp
  c=$(head -1 <<<"$clients" | awk '{print $1}')
  pod_load "$ns" "$c" "http://be.$ns.svc:8080/" "$LOAD_SECONDS" > "$lf" &
  lp=$!
  sleep 3; "$K" -n "$ns" scale deploy be --replicas=1 >/dev/null
  sleep $(( LOAD_SECONDS / 3 )); "$K" -n "$ns" scale deploy be --replicas="$rep" >/dev/null
  wait $lp
  load_check V07 "zero failed requests while backends scale" "$lf" 0
  wait_ready "$ns" deploy/be 120

  step "V08 service programming benchmark ($SVC_COUNT services)"
  local i yaml="" start last=$(( SVC_COUNT - 1 ))
  for (( i = 0; i < SVC_COUNT; i++ )); do yaml+=$(svc "$ns" "bench-$i" be)$'\n---\n'; done
  start=$(now_ms)
  printf '%s' "$yaml" | kapply >/dev/null
  if wait_until 300 0.5 kexec "$ns" "$c" curl -sf -m 1 -o /dev/null "http://bench-$last.$ns.svc:8080/"; then
    metric V08 svc_create_to_last_reachable "$(ms2s $(( $(now_ms) - start )))" s
    pass V08 "$SVC_COUNT services created and the last one reachable" "$(ms2s $(( $(now_ms) - start )))s"
  else fail V08 "$SVC_COUNT services created and the last one reachable" "bench-$last unreachable after 300s"; fi
  if need_cilium; then
    local n1=${SCHED_NODES%% *}
    local prog; prog=$(cdbg "$n1" service list 2>/dev/null | grep -c -F -f <("$K" -n "$ns" get svc -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.clusterIP}{"\n"}{end}' | awk '$1 ~ /^bench-/ {print $2":8080"}') || true)
    (( prog >= SVC_COUNT )) && pass V08 "services programmed in the BPF LB map ($n1)" "$prog ClusterIP frontends" || warn V08 "services programmed in the BPF LB map ($n1)" "$prog of $SVC_COUNT"
  fi
  start=$(now_ms)
  for (( i = 0; i < SVC_COUNT; i++ )); do echo "bench-$i"; done | xargs "$K" -n "$ns" delete svc --ignore-not-found >/dev/null 2>&1
  metric V08 svc_delete "$(ms2s $(( $(now_ms) - start )))" s
}
