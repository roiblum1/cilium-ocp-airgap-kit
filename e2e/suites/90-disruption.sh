# shellcheck shell=bash
# 90-disruption: traffic keeps flowing while Cilium pods restart and a node is drained (and optionally rebooted), plus a
# watch mode for a human-driven OpenShift/Cilium upgrade. Needs ALLOW_DISRUPTIVE=1. Optional (not in `all`).

DIS_NS="" DIS_DRAINED=""

dis_cleanup() {
  if [[ -n $DIS_DRAINED ]]; then log "uncordon $DIS_DRAINED"; "$K" adm uncordon "$DIS_DRAINED" >/dev/null 2>&1; fi
  if [[ $KEEP_NS == 1 ]]; then log "KEEP_NS=1: keeping $DIS_NS"; else ns_delete "$DIS_NS"; fi
}

# dis_verdict <ID> <title> <load file>: PASS = no failed request; WARN = failures, but the last samples succeed again;
# FAIL = traffic had not recovered at the end, or there were no samples
dis_verdict() {
  local id=$1 title=$2 f=$3 out
  out=$(python3 "$HELPERS" codes < "$f"); local rc=$?
  metric "$id" "${title// /_}" "$out"
  if [[ $out == "no samples" ]]; then fail "$id" "$title" "no samples (client lost?)"
  elif (( rc == 0 )); then pass "$id" "$title" "$out"
  elif tail -5 "$f" | awk '$2 !~ /^[23]/ {bad=1} END {exit bad}'; then warn "$id" "$title" "recovered, but $out"
  else fail "$id" "$title" "not recovered: $out"; fi
}

# dis_load_all <tag> <seconds>: one load loop from the client on every node (pids in DIS_PIDS, files in DIS_FILES)
dis_load_all() {
  local tag=$1 secs=$2 p n _ip
  DIS_PIDS=() DIS_FILES=()
  while read -r p n _ip; do
    [[ -n $p ]] || continue
    local lf="$RUN_DIR/artifacts/disruption-$tag-from-$n.txt"
    pod_load "$DIS_NS" "$p" "http://web.$DIS_NS.svc:8080/" "$secs" > "$lf" &
    DIS_PIDS+=($!) DIS_FILES+=("$n:$lf")
  done < <(pods_wide "$DIS_NS" client)
}
dis_wait_all() { local p; for p in "${DIS_PIDS[@]}"; do wait "$p"; done; }

agent_ready_on() { local p; p=$(cilium_pod_on "$1"); [[ -n $p && $p != "$2" ]] && pod_is_ready "$CILIUM_NS" "$p"; }
node_ready()     { [[ $(jp node "$1" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) == "$2" ]]; }
node_down()      { ! node_ready "$1" True; }
operator_ready() { [[ $(jp -n "$CILIUM_NS" deploy cilium-operator -o jsonpath='{.status.readyReplicas}' 2>/dev/null) == "$(jp -n "$CILIUM_NS" deploy cilium-operator -o jsonpath='{.spec.replicas}' 2>/dev/null)" ]]; }

suite_main() {
  if [[ $ALLOW_DISRUPTIVE != 1 ]]; then
    skip D00 "disruption suite" "ALLOW_DISRUPTIVE=0: it restarts every Cilium pod and drains (DISRUPT_REBOOT=1: reboots) a node; needs a human's approval"
    return
  fi
  need_cilium || { skip D00 "disruption suite" "Cilium not present"; return; }
  (( SCHED_COUNT >= 2 )) || { skip D00 "disruption suite" "needs 2+ schedulable nodes (have $SCHED_COUNT)"; return; }
  DIS_NS=$(ns_name disrupt)
  local secs=${DISRUPT_LOAD_SECONDS:-90} n
  ns_create "$DIS_NS" pod-security.kubernetes.io/enforce=privileged security.openshift.io/scc.podSecurityLabelSync=false
  trap dis_cleanup EXIT
  local rep=$(( SCHED_COUNT * 2 )); (( rep < 4 )) && rep=4
  { echo_deploy "$DIS_NS" web "$rep"; echo "---"; svc "$DIS_NS" web web; echo "---"; client_ds "$DIS_NS" client; echo "---"
    printf 'apiVersion: policy/v1\nkind: PodDisruptionBudget\nmetadata: {name: web, namespace: %s}\nspec: {maxUnavailable: 1, selector: {matchLabels: {app: web}}}\n' "$DIS_NS"
  } | kapply >/dev/null
  wait_ready "$DIS_NS" deploy/web 300 && wait_ready "$DIS_NS" ds/client 300 \
    || { fail D00 "test workload Ready" "web/client not Ready after 300s"; return; }
  pass D00 "test workload Ready" "web x$rep (PDB maxUnavailable 1), one client per node"

  # ---------------------------------------------------------------- D01 agent restart, one node at a time
  step "D01 restart the Cilium agent on each node while every node sends traffic to a ClusterIP"
  local old t0
  for n in $SCHED_NODES; do
    old=$(cilium_pod_on "$n")
    dis_load_all "agent-$n" "$secs"
    sleep 5; t0=$(now_ms)
    "$K" -n "$CILIUM_NS" delete pod "$old" --wait=false >/dev/null
    if wait_until 300 3 agent_ready_on "$n" "$old"; then
      pass D01 "agent on $n Ready again" "$(ms2s $(( $(now_ms) - t0 )))s"; metric D01 "agent_restart_ready_$n" "$(ms2s $(( $(now_ms) - t0 )))" s
    else fail D01 "agent on $n Ready again" "not Ready after 300s"; fi
    dis_wait_all
    local e; for e in "${DIS_FILES[@]}"; do dis_verdict D01 "traffic from ${e%%:*} while the agent on $n restarts" "${e#*:}"; done
  done

  # ---------------------------------------------------------------- D02 operator restart
  step "D02 restart the Cilium operator; pods created meanwhile must get network and join the Service"
  t0=$(now_ms)
  "$K" -n "$CILIUM_NS" delete pod -l io.cilium/app=operator --wait=false >/dev/null
  "$K" -n "$DIS_NS" scale deploy/web --replicas=$(( rep + SCHED_COUNT )) >/dev/null
  if wait_until 300 3 operator_ready; then pass D02 "operator Ready again" "$(ms2s $(( $(now_ms) - t0 )))s"
  else fail D02 "operator Ready again" "not Ready after 300s"; fi
  if wait_ready "$DIS_NS" deploy/web 300; then
    local c; c=$(pods_wide "$DIS_NS" client | awk 'NR==1{print $1}')
    hits "$DIS_NS" "$c" "http://web.$DIS_NS.svc:8080/" "$LB_REQUESTS" > "$RUN_DIR/artifacts/disruption-operator-hits.txt"
    dist_check D02 "Service reaches all $(( rep + SCHED_COUNT )) backends after the operator restart" "$RUN_DIR/artifacts/disruption-operator-hits.txt" $(( rep + SCHED_COUNT )) 100
  else fail D02 "pods created during the operator restart become Ready" "web not Ready after 300s"; fi
  "$K" -n "$DIS_NS" scale deploy/web --replicas="$rep" >/dev/null; wait_ready "$DIS_NS" deploy/web 300

  # ---------------------------------------------------------------- D03 drain (+ D04 reboot)
  local target=$DISRUPT_NODE cp
  if [[ -z $target ]]; then
    for n in $WORKER_NODES; do cp=0; for c in $CP_NODES; do [[ $n == "$c" ]] && cp=1; done; (( cp )) || { target=$n; break; }; done
  fi
  if [[ -z $target ]]; then skip D03 "node drain" "no worker that is not also a control-plane node; set DISRUPT_NODE"
  else
    step "D03 drain $target while the other nodes send traffic"
    local cidr_before; cidr_before=$(jp ciliumnode "$target" -o jsonpath='{.spec.ipam.podCIDRs[0]}' 2>/dev/null)
    local lf="$RUN_DIR/artifacts/disruption-drain-load.txt" loader
    loader=$(pods_wide "$DIS_NS" client | awk -v t="$target" '$2 != t {print $1; exit}')
    pod_load "$DIS_NS" "$loader" "http://web.$DIS_NS.svc:8080/" "$DISRUPT_DRAIN_LOAD_SECONDS" > "$lf" & local lp=$!
    sleep 5; t0=$(now_ms); DIS_DRAINED=$target
    if "$K" adm drain "$target" --ignore-daemonsets --delete-emptydir-data --timeout=600s > "$RUN_DIR/artifacts/disruption-drain.log" 2>&1; then
      pass D03 "$target drained" "$(ms2s $(( $(now_ms) - t0 )))s"; metric D03 drain_seconds "$(ms2s $(( $(now_ms) - t0 )))" s
    else fail D03 "$target drained" "oc adm drain failed: $(tail -2 "$RUN_DIR/artifacts/disruption-drain.log" | tr '\n' ' ' | head -c 300)"; fi
    wait $lp
    dis_verdict D03 "traffic while $target drains" "$lf"
    local left; left=$(pods_wide "$DIS_NS" web | awk -v t="$target" '$2 == t' | wc -l | tr -d ' ')
    [[ $left == 0 ]] && wait_ready "$DIS_NS" deploy/web 300 && pass D03 "web pods moved off $target and Ready" "$(pods_wide "$DIS_NS" web | wc -l | tr -d ' ') pods" \
      || fail D03 "web pods moved off $target and Ready" "$left still on $target, or not Ready"

    if [[ $DISRUPT_REBOOT == 1 ]]; then
      step "D04 reboot $target"
      t0=$(now_ms)
      timeout 180 "$K" debug "node/$target" --to-namespace="$DIS_NS" -- chroot /host systemctl reboot > "$RUN_DIR/artifacts/disruption-reboot.log" 2>&1
      if wait_until 600 5 node_down "$target"; then
        if wait_until "$DISRUPT_REBOOT_TIMEOUT" 10 node_ready "$target" True; then
          pass D04 "$target back Ready after reboot" "$(ms2s $(( $(now_ms) - t0 )))s"; metric D04 reboot_to_ready "$(ms2s $(( $(now_ms) - t0 )))" s
          local t1; t1=$(now_ms)
          if wait_until 600 5 agent_ready_on "$target" ""; then pass D04 "Cilium agent Ready on $target" "$(ms2s $(( $(now_ms) - t1 )))s after the node"
          else fail D04 "Cilium agent Ready on $target" "not Ready 600s after the node"; fi
          local st; st=$(cdbg "$target" status --brief 2>&1 | head -1)
          [[ $st == OK ]] && pass D04 "cilium-dbg status on $target" "OK" || fail D04 "cilium-dbg status on $target" "$st"
          local cidr_after; cidr_after=$(jp ciliumnode "$target" -o jsonpath='{.spec.ipam.podCIDRs[0]}' 2>/dev/null)
          [[ $cidr_after == "$cidr_before" ]] && pass D04 "pod CIDR of $target unchanged" "$cidr_after" || warn D04 "pod CIDR of $target unchanged" "$cidr_before -> $cidr_after"
        else fail D04 "$target back Ready after reboot" "not Ready after ${DISRUPT_REBOOT_TIMEOUT}s"; fi
      else fail D04 "$target went down for the reboot" "never NotReady: $(tail -2 "$RUN_DIR/artifacts/disruption-reboot.log" | tr '\n' ' ' | head -c 300)"; fi
    else skip D04 "node reboot" "DISRUPT_REBOOT=0"; fi

    step "D05 uncordon $target; traffic to and from it works again"
    "$K" adm uncordon "$target" >/dev/null && DIS_DRAINED=""
    local back=""
    wait_until 300 5 node_ready "$target" True && wait_ready "$DIS_NS" ds/client 300 && back=$(pods_wide "$DIS_NS" client | awk -v t="$target" '$2 == t {print $1}')
    if [[ -z $back ]]; then fail D05 "client pod on $target Ready" "none after 300s"
    else
      local pin=web-pinned
      echo_deploy "$DIS_NS" "$pin" 1 | awk -v n="$target" '{print} /^    spec:$/ {print "      nodeName: " n}' | kapply >/dev/null
      if wait_ready "$DIS_NS" "deploy/$pin" 300; then
        local other; other=$(pods_wide "$DIS_NS" client | awk -v t="$target" '$2 != t {print $1; exit}')
        local pip; pip=$(pods_wide "$DIS_NS" "$pin" | awk '{print $3; exit}')
        local a b
        a=$(hits "$DIS_NS" "$back" "http://web.$DIS_NS.svc:8080/" 20 | grep -c '^Hostname=' || true)
        b=$(hits "$DIS_NS" "$other" "http://$pip:8080/" 20 | grep -c '^Hostname=' || true)
        [[ $a == 20 ]] && pass D05 "from $target to the ClusterIP" "20/20" || fail D05 "from $target to the ClusterIP" "$a/20"
        [[ $b == 20 ]] && pass D05 "from another node to a new pod on $target" "20/20" || fail D05 "from another node to a new pod on $target" "$b/20"
      else fail D05 "new pod on $target Ready" "not Ready after 300s"; fi
    fi
  fi

  # ---------------------------------------------------------------- D06 watch while a human changes the cluster
  if (( DISRUPT_WATCH_MINUTES > 0 )); then
    step "D06 watch: traffic from every node for $DISRUPT_WATCH_MINUTES min — start the upgrade / MachineConfigPool rollout now"
    local wf="$RUN_DIR/artifacts/disruption-watch-nodes.txt"
    ( end=$(( SECONDS + DISRUPT_WATCH_MINUTES * 60 )); while (( SECONDS < end )); do
        printf '%s %s\n' "$(date +%s)" "$(jp nodes -o jsonpath='{range .items[*]}{.metadata.name}={.status.conditions[?(@.type=="Ready")].status},{.spec.unschedulable} {end}' 2>/dev/null)"; sleep 30; done ) > "$wf" &
    local wp=$!
    dis_load_all watch $(( DISRUPT_WATCH_MINUTES * 60 ))
    dis_wait_all; wait "$wp"
    local e; for e in "${DIS_FILES[@]}"; do dis_verdict D06 "traffic from ${e%%:*} during the watch window" "${e#*:}"; done
    info D06 "node states during the watch" "$(awk '{$1=""; print}' "$wf" | tr ' ' '\n' | grep -v -E '=True,$|^$' | sort | uniq -c | tr '\n' ';' | head -c 300)"
  else skip D06 "watch during an upgrade" "DISRUPT_WATCH_MINUTES=0"; fi
}
