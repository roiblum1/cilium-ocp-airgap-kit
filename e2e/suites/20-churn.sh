# shellcheck shell=bash
# 20-churn: pod churn benchmark. Burst create/delete, repeated cycles, IP/endpoint leak checks,
# network available at container start, and zero-error rollouts behind a ClusterIP.

burst_yaml() { # burst_yaml <ns> <replicas> <cycle-label>
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: burst, namespace: $1}
spec:
  replicas: $2
  selector: {matchLabels: {app: burst}}
  template:
    metadata: {labels: {app: burst, cycle: "$3"}}
    spec:
      terminationGracePeriodSeconds: 2
      topologySpreadConstraints:
      - {maxSkew: 1, topologyKey: kubernetes.io/hostname, whenUnsatisfiable: ScheduleAnyway, labelSelector: {matchLabels: {app: burst}}}
      containers:
      - name: c
        image: $(img busybox)
        command: [sh, -c, "trap 'exit 0' TERM; while true; do sleep 3600 & wait; done"]
        resources: {requests: {cpu: 1m, memory: 8Mi}}
$(secctx 8)
EOF
}

ready_count() { local r; r=$(jp deploy "$2" -n "$1" -o jsonpath='{.status.readyReplicas}' 2>/dev/null); echo "${r:-0}"; }
pod_count()   { "$K" -n "$1" get pods -l "app=$2" --no-headers 2>/dev/null | wc -l | tr -d ' '; }

# scale_and_time <ns> <deploy> <replicas> <timeout> → sets T_MS; returns 1 on timeout
scale_and_time() {
  local ns=$1 d=$2 want=$3 to=$4 start
  start=$(now_ms)
  "$K" -n "$ns" scale deploy "$d" --replicas="$want" >/dev/null
  if (( want > 0 )); then
    while (( $(ready_count "$ns" "$d") < want )); do (( $(now_ms) - start > to * 1000 )) && { T_MS=$(( $(now_ms) - start )); return 1; }; sleep 1; done
  else
    while (( $(pod_count "$ns" "$d") > 0 )); do (( $(now_ms) - start > to * 1000 )) && { T_MS=$(( $(now_ms) - start )); return 1; }; sleep 1; done
  fi
  T_MS=$(( $(now_ms) - start ))
}

# leaked <ns> → "ceps=<n> ipam=<n>" still owned by the namespace (should be 0 after all pods are gone)
leaked() {
  local ns=$1 n c=0
  for n in $ALL_NODES; do
    c=$(( c + $(cdbg "$n" status -o jsonpath='{range .ipam.allocations.*}{@}{"\n"}{end}' 2>/dev/null | grep -c "^$ns/" || true) ))
  done
  echo "ceps=$("$K" -n "$ns" get ciliumendpoints --no-headers 2>/dev/null | wc -l | tr -d ' ') ipam=$c"
}

leak_check() { # leak_check <ID> <ns> <title>
  local id=$1 ns=$2 title=$3 s r
  if ! need_cilium; then skip "$id" "$title" "Cilium not present"; return; fi
  s=$(now_ms)
  while :; do
    r=$(leaked "$ns")
    if [[ $r == "ceps=0 ipam=0" ]]; then pass "$id" "$title" "released in $(ms2s $(( $(now_ms) - s )))s"; return; fi
    if (( $(now_ms) - s > 90000 )); then fail "$id" "$title" "after 90s: $r (endpoints/IPs not released)"; return; fi
    sleep 3
  done
}

metrics_snapshot() { # metrics_snapshot <tag>
  need_cilium || return 0
  local n=${SCHED_NODES%% *}
  cdbg "$n" metrics list 2>/dev/null > "$RUN_DIR/artifacts/churn-metrics-$1-$n.txt"
  info C90 "agent metrics ($1, $n)" "$(grep -E 'endpoint_regeneration_time_stats_seconds .*scope=total |api_limiter_wait_duration_seconds .*endpoint-create value=(mean|max)' "$RUN_DIR/artifacts/churn-metrics-$1-$n.txt" | awk '{$1=$1; print}' | sed 's/cilium_//' | tr '\n' ';')"
}

suite_main() {
  local ns; ns=$(ns_name churn)
  cleanup_on_exit "$ns"
  ns_create "$ns"

  local total=$(( CHURN_PODS_PER_NODE * SCHED_COUNT )) to r0 t0
  to=$(( 120 + total ))
  r0=$(need_cilium && cilium_restarts || echo 0); t0=$(date -u +%s)
  info C00 "scale" "$CHURN_PODS_PER_NODE pods/node x $SCHED_COUNT nodes = $total pods per burst"
  metrics_snapshot before

  step "C01 burst create ($total pods)"
  burst_yaml "$ns" 0 0 | kapply >/dev/null
  if scale_and_time "$ns" burst "$total" "$to"; then
    pass C01 "burst create: $total pods Ready" "$(ms2s "$T_MS")s"
    metric C01 burst_create_wall "$(ms2s "$T_MS")" s
    metric C01 burst_create_rate "$(python3 -c "print(f'{$total/($T_MS/1000):.1f}')")" pods/s
  else fail C01 "burst create: $total pods Ready" "only $(ready_count "$ns" burst)/$total after ${to}s"; fi
  "$K" -n "$ns" get pods -l app=burst -o json > "$RUN_DIR/artifacts/churn-burst-pods.json"
  python3 "$HELPERS" podlat < "$RUN_DIR/artifacts/churn-burst-pods.json" | while read -r name rest; do metric C01 "$name" "$rest"; done
  local ips uniq; ips=$("$K" -n "$ns" get pods -l app=burst -o jsonpath='{range .items[*]}{.status.podIP}{"\n"}{end}' | grep -c . || true)
  uniq=$("$K" -n "$ns" get pods -l app=burst -o jsonpath='{range .items[*]}{.status.podIP}{"\n"}{end}' | grep . | sort -u | wc -l | tr -d ' ')
  [[ $ips == "$total" && $uniq == "$total" ]] && pass C02 "every burst pod has a unique IP" "$uniq" || fail C02 "every burst pod has a unique IP" "with-ip=$ips unique=$uniq expected=$total"
  if need_cilium; then
    local ceps; ceps=$("$K" -n "$ns" get ciliumendpoints --no-headers 2>/dev/null | wc -l | tr -d ' ')
    [[ $ceps == "$total" ]] && pass C02 "one CiliumEndpoint per pod" "$ceps" || fail C02 "one CiliumEndpoint per pod" "ceps=$ceps pods=$total"
  fi

  step "C03 burst delete"
  if scale_and_time "$ns" burst 0 "$to"; then pass C03 "burst delete: all pods gone" "$(ms2s "$T_MS")s"; metric C03 burst_delete_wall "$(ms2s "$T_MS")" s
  else fail C03 "burst delete: all pods gone" "$(pod_count "$ns" burst) left after ${to}s"; fi
  leak_check C03 "$ns" "endpoints and IPs released after burst delete"

  step "C04 soak: $CHURN_CYCLES cycles (new identity each cycle)"
  local i up=() down=() ok=1
  for (( i = 1; i <= CHURN_CYCLES; i++ )); do
    burst_yaml "$ns" 0 "$i" | kapply >/dev/null
    if scale_and_time "$ns" burst "$total" "$to"; then up+=("$(ms2s "$T_MS")"); else ok=0; up+=("timeout"); fi
    if scale_and_time "$ns" burst 0 "$to"; then down+=("$(ms2s "$T_MS")"); else ok=0; down+=("timeout"); fi
    log "cycle $i: up ${up[-1]}s down ${down[-1]}s"
  done
  (( ok )) && pass C04 "soak cycles completed" "up(s)=${up[*]} down(s)=${down[*]}" || fail C04 "soak cycles completed" "up(s)=${up[*]} down(s)=${down[*]}"
  metric C04 soak_up "$(printf '%s\n' "${up[@]}" | grep -v timeout | python3 "$HELPERS" stats)" s
  metric C04 soak_down "$(printf '%s\n' "${down[@]}" | grep -v timeout | python3 "$HELPERS" stats)" s
  leak_check C04 "$ns" "endpoints and IPs released after soak"
  need_cilium && info C04 "CiliumIdentities in cluster" "$("$K" get ciliumidentities --no-headers 2>/dev/null | wc -l | tr -d ' ') (unused ones are garbage-collected after ~15 min)"
  "$K" -n "$ns" delete deploy burst --wait=false >/dev/null

  step "C05 network ready at container start ($JOB_PODS short-lived pods, no retries)"
  echo_deploy "$ns" target 2 | kapply >/dev/null; svc "$ns" target target | kapply >/dev/null
  wait_ready "$ns" deploy/target 180
  cat <<EOF | kapply >/dev/null
apiVersion: batch/v1
kind: Job
metadata: {name: netready, namespace: $ns}
spec:
  completions: $JOB_PODS
  parallelism: $JOB_PARALLELISM
  backoffLimit: $JOB_PODS
  template:
    metadata: {labels: {app: netready}}
    spec:
      restartPolicy: Never
      terminationGracePeriodSeconds: 1
      containers:
      - name: c
        image: $(img curl)
        # first thing the container does: DNS lookup + TCP + HTTP through a ClusterIP. No retries.
        command: [sh, -c, "curl -sf -o /dev/null -m 5 http://target.$ns.svc:8080/ || { echo NETFAIL; exit 1; }"]
$(secctx 8)
EOF
  local jstart; jstart=$(now_ms)
  local succ=0 failed=0
  while (( $(now_ms) - jstart < (120 + JOB_PODS * 3) * 1000 )); do
    succ=$(jp job netready -n "$ns" -o jsonpath='{.status.succeeded}'); failed=$(jp job netready -n "$ns" -o jsonpath='{.status.failed}')
    succ=${succ:-0}; failed=${failed:-0}
    (( succ >= JOB_PODS || failed >= JOB_PODS )) && break
    sleep 2
  done
  metric C05 job_wall "$(ms2s $(( $(now_ms) - jstart )))" s
  "$K" -n "$ns" get pods -l app=netready -o json > "$RUN_DIR/artifacts/churn-netready-pods.json"
  python3 "$HELPERS" podlat < "$RUN_DIR/artifacts/churn-netready-pods.json" | while read -r name rest; do metric C05 "$name" "$rest"; done
  if (( failed == 0 && succ >= JOB_PODS )); then pass C05 "network works at container start" "$succ/$JOB_PODS pods reached the ClusterIP on first try"
  else fail C05 "network works at container start" "succeeded=$succ failed=$failed (each failure = a pod whose first connection failed)"; fi

  step "C06 rolling restart under load (ClusterIP, ${LOAD_SECONDS}s)"
  echo_deploy "$ns" web 4 | kapply >/dev/null; svc "$ns" web web | kapply >/dev/null
  client_pod "$ns" loader | kapply >/dev/null
  wait_ready "$ns" deploy/web 180; wait_ready "$ns" loader 120
  local lf="$RUN_DIR/artifacts/churn-rollout-load.txt"
  pod_load "$ns" loader "http://web.$ns.svc:8080/" "$LOAD_SECONDS" > "$lf" &
  local lp=$!
  sleep 3; "$K" -n "$ns" rollout restart deploy/web >/dev/null
  wait_ready "$ns" deploy/web 180 && pass C06 "rollout finished" || fail C06 "rollout finished"
  wait $lp
  load_check C06 "zero failed requests during rollout" "$lf" 0

  if (( DENSITY_PODS_PER_NODE > 0 )); then
    step "C07 density: $DENSITY_PODS_PER_NODE pods/node"
    local dt=$(( DENSITY_PODS_PER_NODE * SCHED_COUNT ))
    burst_yaml "$ns" 0 density | kapply >/dev/null
    if scale_and_time "$ns" burst "$dt" $(( 300 + dt )); then pass C07 "density: $dt pods Ready" "$(ms2s "$T_MS")s"; metric C07 density_create_wall "$(ms2s "$T_MS")" s
    else fail C07 "density: $dt pods Ready" "$(ready_count "$ns" burst)/$dt — check maxPods and IPAM (cilium-dbg status) per node"; fi
    info C07 "IPAM at density" "$(for n in $SCHED_NODES; do printf '%s=%s; ' "$n" "$(cdbg "$n" status -o jsonpath='{.ipam.status}' 2>/dev/null | sed 's/, *$//')"; done)"
    scale_and_time "$ns" burst 0 $(( 300 + dt )) && metric C07 density_delete_wall "$(ms2s "$T_MS")" s
    leak_check C07 "$ns" "endpoints and IPs released after density test"
  else skip C07 "density test" "DENSITY_PODS_PER_NODE=0"; fi

  step "agent stability"
  metrics_snapshot after
  if need_cilium; then
    local r1; r1=$(cilium_restarts)
    (( r1 == r0 )) && pass C08 "no Cilium pod restarts during churn" "total=$r1" || fail C08 "no Cilium pod restarts during churn" "restarts went $r0 -> $r1"
    local e; e=$(cilium_errors_since "$(( $(date -u +%s) - t0 + 5 ))s")
    (( e == 0 )) && pass C09 "no level=error lines in agent logs during churn" || warn C09 "no level=error lines in agent logs during churn" "$e lines — see 'oc -n $CILIUM_NS logs ds/cilium | grep level=error'"
  fi
}
