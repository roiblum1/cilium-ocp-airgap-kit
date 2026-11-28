# shellcheck shell=bash
# 25-statefulset: StatefulSet networking — start-up, stable per-pod DNS, pod replacement, scale, rolling update under load.

sts_yaml() { # sts_yaml <ns> <name> <replicas> <version>
  local ns=$1 name=$2 rep=$3 ver=$4
  cat <<EOF
apiVersion: v1
kind: Service
metadata: {name: $name-hl, namespace: $ns}
spec:
  clusterIP: None
  selector: {app: $name}
  ports: [{name: http, port: 8080, targetPort: 8080}]
---
apiVersion: v1
kind: Service
metadata: {name: $name, namespace: $ns}
spec:
  selector: {app: $name}
  ports: [{name: http, port: 8080, targetPort: 8080}]
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: $name, namespace: $ns}
spec:
  serviceName: $name-hl
  replicas: $rep
  podManagementPolicy: Parallel
  selector: {matchLabels: {app: $name}}
  template:
    metadata: {labels: {app: $name}}
    spec:
      terminationGracePeriodSeconds: 20
      containers:
      - name: echo
        image: $(img echo)
        env: [{name: VERSION, value: "$ver"}]
        ports: [{containerPort: 8080, name: http}]
        readinessProbe: {httpGet: {path: /, port: 8080}, periodSeconds: 2, failureThreshold: 1}
        lifecycle: {preStop: {exec: {command: [sh, -c, "sleep 5"]}}}
$(secctx 8)
EOF
}

sts_ready() { local r; r=$(jp sts "$2" -n "$1" -o jsonpath='{.status.readyReplicas}' 2>/dev/null); echo "${r:-0}"; }

suite_main() {
  local ns; ns=$(ns_name sts) name=web
  cleanup_on_exit "$ns"
  ns_create "$ns"
  client_pod "$ns" client | kapply >/dev/null
  wait_ready "$ns" client 120

  step "S01 create StatefulSet ($STS_REPLICAS replicas, Parallel)"
  local start; start=$(now_ms)
  sts_yaml "$ns" "$name" "$STS_REPLICAS" 1 | kapply >/dev/null
  if wait_until 300 1 bash -c "[[ \$($K -n $ns get sts $name -o jsonpath='{.status.readyReplicas}') == $STS_REPLICAS ]]"; then
    pass S01 "all $STS_REPLICAS StatefulSet pods Ready" "$(ms2s $(( $(now_ms) - start )))s"; metric S01 sts_create_wall "$(ms2s $(( $(now_ms) - start )))" s
  else fail S01 "all $STS_REPLICAS StatefulSet pods Ready" "$(sts_ready "$ns" "$name")/$STS_REPLICAS after 300s"; fi
  "$K" -n "$ns" get pods -l "app=$name" -o json | python3 "$HELPERS" podlat | while read -r m rest; do metric S01 "$m" "$rest"; done

  step "S02 stable per-pod DNS names"
  local i bad="" r
  for (( i = 0; i < STS_REPLICAS; i++ )); do
    r=$(kexec "$ns" client curl -s -m 3 "http://$name-$i.$name-hl.$ns.svc.cluster.local:8080/" | grep -m1 '^Hostname=')
    [[ $r == "Hostname=$name-$i" ]] || bad+="$name-$i->${r:-none} "
  done
  [[ -z $bad ]] && pass S02 "<pod>.<headless-svc> reaches exactly that pod" "$STS_REPLICAS/$STS_REPLICAS" || fail S02 "<pod>.<headless-svc> reaches exactly that pod" "$bad"
  local recs; recs=$(kexec "$ns" client nslookup "$name-hl.$ns.svc.cluster.local" 2>/dev/null | awk '/^Name:/ {n=1; next} n && /^Address/ {c++} END {print c+0}')
  [[ $recs == "$STS_REPLICAS" ]] && pass S03 "headless service returns one A record per ready pod" "$recs" || fail S03 "headless service returns one A record per ready pod" "got $recs want $STS_REPLICAS"

  step "S04 replace a pod (same name, new sandbox)"
  local victim="$name-1" oldip newip
  oldip=$(jp pod "$victim" -n "$ns" -o jsonpath='{.status.podIP}')
  start=$(now_ms)
  "$K" -n "$ns" delete pod "$victim" --wait=false >/dev/null
  wait_until 30 0.5 bash -c "[[ \$($K -n $ns get pod $victim -o jsonpath='{.status.podIP}' 2>/dev/null) != $oldip ]]"
  if wait_until 180 1 pod_is_ready "$ns" "$victim"; then
    metric S04 pod_replace_ready "$(ms2s $(( $(now_ms) - start )))" s
    newip=$(jp pod "$victim" -n "$ns" -o jsonpath='{.status.podIP}')
    pass S04 "$victim recreated and Ready" "ip $oldip -> $newip"
    if wait_until 60 1 bash -c "$K -n $ns exec client -- curl -s -m 2 http://$victim.$name-hl.$ns.svc.cluster.local:8080/ | grep -q '^Hostname=$victim'"; then
      pass S04 "DNS name follows the new pod" "reachable by name $(ms2s $(( $(now_ms) - start )))s after delete"
      metric S04 pod_replace_reachable_by_name "$(ms2s $(( $(now_ms) - start )))" s
    else fail S04 "DNS name follows the new pod" "not reachable by name 60s after Ready"; fi
  else fail S04 "$victim recreated and Ready" "not Ready 180s after delete: $("$K" -n "$ns" get pod "$victim" -o jsonpath='{.status.phase} {.status.containerStatuses[0].state}' 2>&1 | head -c 200)"; fi

  step "S05 scale down / up"
  "$K" -n "$ns" scale sts "$name" --replicas=2 >/dev/null
  wait_until 120 1 bash -c "[[ \$($K -n $ns get pods -l app=$name --no-headers 2>/dev/null | wc -l) -eq 2 ]]"
  local f="$RUN_DIR/artifacts/sts-scaled-down.txt"
  hits "$ns" client "http://$name.$ns.svc:8080/" 60 > "$f"
  dist_check S05 "ClusterIP balances only over the 2 remaining pods" "$f" 2 60
  "$K" -n "$ns" scale sts "$name" --replicas="$STS_REPLICAS" >/dev/null
  start=$(now_ms)
  wait_until 300 1 bash -c "[[ \$($K -n $ns get sts $name -o jsonpath='{.status.readyReplicas}') == $STS_REPLICAS ]]" \
    && pass S05 "scaled back to $STS_REPLICAS" "$(ms2s $(( $(now_ms) - start )))s" || fail S05 "scaled back to $STS_REPLICAS"
  hits "$ns" client "http://$name.$ns.svc:8080/" "$LB_REQUESTS" > "$f"
  dist_check S05 "ClusterIP balances over all $STS_REPLICAS pods again" "$f" "$STS_REPLICAS" 60

  step "S06 rolling update under load (${LOAD_SECONDS}s)"
  local lf="$RUN_DIR/artifacts/sts-rolling-load.txt"
  pod_load "$ns" client "http://$name.$ns.svc:8080/" "$LOAD_SECONDS" > "$lf" &
  local lp=$!
  sleep 3
  "$K" -n "$ns" set env "sts/$name" VERSION=2 >/dev/null
  "$K" -n "$ns" rollout status "sts/$name" --timeout=300s >/dev/null && pass S06 "rolling update finished" || fail S06 "rolling update finished"
  wait $lp
  load_check S06 "zero failed requests during StatefulSet rolling update" "$lf" 0

  if [[ -n $STS_STORAGE_CLASS ]]; then
    step "S07 PVC-backed StatefulSet ($STS_STORAGE_CLASS)"
    cat <<EOF | kapply >/dev/null
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: data, namespace: $ns}
spec:
  serviceName: data
  replicas: 1
  selector: {matchLabels: {app: data}}
  template:
    metadata: {labels: {app: data}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: c
        image: $(img busybox)
        command: [sh, -c, "date >> /data/boots; trap 'exit 0' TERM; while true; do sleep 3600 & wait; done"]
        volumeMounts: [{name: data, mountPath: /data}]
$(secctx 8)
  volumeClaimTemplates:
  - metadata: {name: data}
    spec: {accessModes: [ReadWriteOnce], storageClassName: $STS_STORAGE_CLASS, resources: {requests: {storage: 1Gi}}}
EOF
    if wait_until 300 2 pod_is_ready "$ns" data-0; then
      "$K" -n "$ns" delete pod data-0 >/dev/null
      if wait_until 300 2 pod_is_ready "$ns" data-0; then
        local boots; boots=$(kexec "$ns" data-0 sh -c 'wc -l < /data/boots' 2>/dev/null)
        [[ $boots -ge 2 ]] && pass S07 "PVC data survives pod replacement" "boots=$boots" || fail S07 "PVC data survives pod replacement" "boots=$boots"
      else fail S07 "data-0 Ready again after delete"; fi
    else fail S07 "PVC-backed pod Ready" "check the StorageClass / PVC events"; fi
  else skip S07 "PVC-backed StatefulSet" "STS_STORAGE_CLASS empty"; fi
}
