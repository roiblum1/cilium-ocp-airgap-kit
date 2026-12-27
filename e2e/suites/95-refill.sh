# shellcheck shell=bash
# 95-refill: a node full of pods (500 by default) is drained and uncordoned, so all of them start on it at once. Every pod
# must come back with a working network. Needs ALLOW_DISRUPTIVE=1. Optional (not in `all`).

REF_NS="" REF_CORDONED=""

ref_cleanup() {
  if [[ -n $REF_CORDONED ]]; then log "uncordon $REF_CORDONED"; "$K" adm uncordon "$REF_CORDONED" >/dev/null 2>&1; fi
  if [[ $KEEP_NS == 1 ]]; then log "KEEP_NS=1: keeping $REF_NS"; else log "cleanup: $REF_NS"; ns_delete "$REF_NS"; fi
}

# refill_yaml <ns> <replicas> <kubernetes.io/hostname of the node>
# The pod's first action is DNS + TCP + HTTP to a ClusterIP. Only when that works does it serve its own page (how many
# tries it needed), so Ready means that traffic works out of the pod and into it.
refill_yaml() {
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: refill, namespace: $1}
spec:
  replicas: $2
  progressDeadlineSeconds: 3600
  selector: {matchLabels: {app: refill}}
  template:
    metadata: {labels: {app: refill}}
    spec:
      nodeSelector: {kubernetes.io/hostname: "$3"}
      terminationGracePeriodSeconds: 2
      containers:
      - name: c
        image: $(img busybox)
        command: [sh, -c, "mkdir -p /tmp/www; n=1; until wget -q -T 3 -O /dev/null http://web.$1.svc:8080/; do n=\$((n+1)); sleep 1; done; echo tries=\$n > /tmp/www/index.html; exec httpd -f -p 8080 -h /tmp/www"]
        readinessProbe: {httpGet: {path: /, port: 8080}, periodSeconds: 2, timeoutSeconds: 3}
        resources: {requests: {cpu: 1m, memory: 8Mi}}
$(secctx 8)
EOF
}

# not_on <hostname> <indent>: pod spec line that keeps a helper pod off the node under test
not_on() { printf '%*saffinity: {nodeAffinity: {requiredDuringSchedulingIgnoredDuringExecution: {nodeSelectorTerms: [{matchExpressions: [{key: kubernetes.io/hostname, operator: NotIn, values: ["%s"]}]}]}}}\n' "$2" '' "$1"; }

refill_ready()  { (( $(ready_count "$REF_NS" refill) >= $1 )); }
no_pods_on()    { [[ $(pods_wide "$REF_NS" refill | awk -v n="$1" '$2 == n' | wc -l) -eq 0 ]]; }
refill_state()  { "$K" -n "$REF_NS" get pods -l app=refill --no-headers 2>/dev/null | awk '{c[$3]++} END {for (s in c) printf "%s=%d ", s, c[s]}'; }
refill_events() {
  "$K" -n "$REF_NS" get events --field-selector type=Warning -o jsonpath='{range .items[*]}{.reason}{": "}{.message}{"\n"}{end}' 2>/dev/null |
    sed -E 's/refill-[a-z0-9-]+/POD/g; s/[0-9a-f-]{32,}/ID/g' | cut -c1-160 | sort | uniq -c | sort -rn | head -3 | tr '\n' ';'
}
ips_held()      { local o; o=$(cdbg "$1" status -o jsonpath='{range .ipam.allocations.*}{@}{"\n"}{end}' 2>/dev/null); [[ -n $o ]] || { echo "?"; return; }; grep -c "^$REF_NS/refill-" <<<"$o"; }
ips_gone()      { [[ $(ips_held "$1") == 0 ]]; }

# ref_released <ID> <title> <node>: no IP of a refill pod is still allocated on the node
ref_released() {
  need_cilium || return 0
  if wait_until 90 3 ips_gone "$3"; then pass "$1" "$2" "$3, $(ms2s "$WAITED_MS")s"
  else fail "$1" "$2" "$3: $(ips_held "$3") IPs still held after 90s for test pods that are gone; $(cdbg "$3" status -o jsonpath='{.ipam.status}' 2>/dev/null | sed 's/, *$//')"; return 1; fi
}

# multus_verdict <node> <restart counts before>: Multus runs the network plugin for every pod. If it dies halfway, pods wait
# and Cilium never hears that a pod is gone. Its pod may use podPidsLimit (4096) processes and threads, which many pod
# starts at the same moment can use up.
multus_verdict() {
  local after r pod why=""
  after=$(restart_counts openshift-multus app=multus); [[ -n $after ]] || return 0
  r=$(restarted "$2" "$after")
  if [[ -z $r ]]; then pass U07 "Multus did not restart"; return; fi
  pod=$("$K" -n openshift-multus get pods -l app=multus --field-selector "spec.nodeName=$1" -o jsonpath='{.items[0].metadata.name}')
  "$K" -n openshift-multus logs "$pod" -c kube-multus --previous > "$RUN_DIR/artifacts/refill-multus-$1.log" 2>/dev/null
  grep -q 'failed to create new OS thread' "$RUN_DIR/artifacts/refill-multus-$1.log" && why="; it ran out of threads (podPidsLimit=$("$K" get --raw "/api/v1/nodes/$1/proxy/configz" 2>/dev/null | grep -oE '"podPidsLimit":[0-9]+' | cut -d: -f2)), see docs/test-coverage.md, '500 pods per node'"
  fail U07 "Multus did not restart" "$r$why"
}

refill_node() { # refill_node <node>
  local node=$1 a="$RUN_DIR/artifacts" t0 r0 m0 host max on net used="" size="" n free name rest
  host=$(jp node "$node" -o jsonpath='{.metadata.labels.kubernetes\.io/hostname}')

  # ------------------------------------------------------------ how many pods fit
  max=$(jp node "$node" -o jsonpath='{.status.allocatable.pods}')
  on=$("$K" get pods -A --field-selector "spec.nodeName=$node,status.phase!=Succeeded,status.phase!=Failed" --no-headers 2>/dev/null | wc -l | tr -d ' ')
  n=$(( (REFILL_PODS_PER_NODE < max ? REFILL_PODS_PER_NODE : max) - on )); free=$n
  if need_cilium; then
    net=$(cdbg "$node" status -o jsonpath='{.ipam.status}' 2>/dev/null)            # "17/510 allocated from 10.128.0.0/23"
    if [[ $net =~ ([0-9]+)/([0-9]+)\ allocated ]]; then used=${BASH_REMATCH[1]} size=${BASH_REMATCH[2]}; free=$(( size - used )); fi
  fi
  (( free < n )) && n=$free
  if (( n < 1 )); then fail U01 "$node can hold $REFILL_PODS_PER_NODE pods" "no room for test pods (maxPods=$max, $on pods there, pod IPs ${used:-?}/${size:-?} used)"; return
  elif (( n + on >= REFILL_PODS_PER_NODE )); then pass U01 "$node can hold $REFILL_PODS_PER_NODE pods" "maxPods=$max, pod IPs=${size:-?}: $n test pods + $on already there"
  else warn U01 "$node can hold $REFILL_PODS_PER_NODE pods" "no: maxPods=$max, pod IPs ${used:-?}/${size:-?} used. Testing with $((n + on)) pods instead ($n test pods + $on already there); see docs/test-coverage.md, '500 pods per node'"; fi

  r0=$(need_cilium && restart_counts "$CILIUM_NS"); m0=$(restart_counts openshift-multus app=multus)

  # ------------------------------------------------------------ fill the node
  step "U02 fill $node with $n pods"
  { echo_deploy "$REF_NS" web 2 | sed "/^    spec:\$/r "<(not_on "$host" 6); echo ---; svc "$REF_NS" web web; echo ---
    client_pod "$REF_NS" loader | sed "/^spec:\$/r "<(not_on "$host" 2); } | kapply >/dev/null
  if ! { wait_ready "$REF_NS" deploy/web 180 && wait_ready "$REF_NS" loader 180; }; then fail U02 "$node filled: $n pods Ready" "the web server or the client on another node is not Ready"; return; fi
  refill_yaml "$REF_NS" "$n" "$host" | kapply >/dev/null
  if wait_until "$REFILL_TIMEOUT" 2 refill_ready "$n"; then
    pass U02 "$node filled: $n pods Ready" "$(ms2s "$WAITED_MS")s"; metric U02 "fill_seconds_$node" "$(ms2s "$WAITED_MS")" s
  else fail U02 "$node filled: $n pods Ready" "$(ready_count "$REF_NS" refill)/$n after ${REFILL_TIMEOUT}s: $(refill_state) $(refill_events)"; return; fi

  # ------------------------------------------------------------ drain, with traffic between the other nodes
  step "U03 drain $node"
  local lf="$a/refill-load-$node.txt" lp
  kexec "$REF_NS" loader sh -c "while [ ! -f /tmp/stop ]; do c=\$(curl -s -o /dev/null -m 2 -w '%{http_code}' 'http://web.$REF_NS.svc:8080/'); echo \"\$(date +%s) \$c\"; sleep 0.2; done" > "$lf" &
  lp=$!
  t0=$(now_ms); REF_CORDONED=$node
  if "$K" adm drain "$node" --ignore-daemonsets --delete-emptydir-data --timeout=900s > "$a/refill-drain-$node.log" 2>&1 && wait_until 120 2 no_pods_on "$node"; then
    pass U03 "$node drained: all $n test pods left it" "$(ms2s $(( $(now_ms) - t0 )))s"; metric U03 "drain_seconds_$node" "$(ms2s $(( $(now_ms) - t0 )))" s
  else fail U03 "$node drained: all $n test pods left it" "$(tail -2 "$a/refill-drain-$node.log" | tr '\n' ' ' | head -c 300)"; fi
  ref_released U03 "IPs of the drained pods released" "$node"

  # ------------------------------------------------------------ uncordon: every pod starts at once
  step "U04 uncordon $node: $n pods start at once"
  "$K" adm uncordon "$node" >/dev/null && REF_CORDONED=""
  if wait_until "$REFILL_TIMEOUT" 2 refill_ready "$n"; then
    pass U04 "all $n pods are back on $node and Ready after the uncordon" "$(ms2s "$WAITED_MS")s"
    metric U04 "refill_seconds_$node" "$(ms2s "$WAITED_MS")" s
    metric U04 "refill_rate_$node" "$(python3 -c "print(f'{$n/($WAITED_MS/1000):.1f}')")" pods/s
  else fail U04 "all $n pods are back on $node and Ready after the uncordon" "$(ready_count "$REF_NS" refill)/$n after ${REFILL_TIMEOUT}s: $(refill_state) $(refill_events)"; fi
  "$K" -n "$REF_NS" get pods -l app=refill -o json > "$a/refill-pods-$node.json"
  python3 "$HELPERS" podlat < "$a/refill-pods-$node.json" | grep '^scheduled_' | while read -r name rest; do metric U04 "${name}_$node" "$rest"; done

  # ------------------------------------------------------------ does the network of every pod really work?
  step "U05 reach every pod from another node"
  pods_wide "$REF_NS" refill | awk '{print $3}' > "$a/refill-ips-$node.txt"
  # shellcheck disable=SC2016
  "$K" -n "$REF_NS" exec -i loader -- sh -c 'while read -r ip; do r=$(curl -s -m 3 "http://$ip:8080/"); echo "$ip ${r:-ERR}"; done' < "$a/refill-ips-$node.txt" > "$a/refill-reach-$node.txt"
  local ok uniq retried worst
  ok=$(grep -c ' tries=' "$a/refill-reach-$node.txt" || true)
  uniq=$(awk 'NF == 2 {print $1}' "$a/refill-reach-$node.txt" | sort -u | wc -l | tr -d ' ')
  if (( ok == n && uniq == n )); then pass U05 "every pod has its own IP and answers from another node" "$ok/$n"
  else fail U05 "every pod has its own IP and answers from another node" "$ok/$n answered, $uniq different IPs"; fi
  read -r retried worst < <(sed -n 's/.*tries=//p' "$a/refill-reach-$node.txt" | awk '$1 > 1 {r++} $1 > m {m=$1} END {print r+0, m+0}')
  if (( retried == 0 && ok > 0 )); then pass U05 "the network worked at the first try in every pod" "$ok pods"
  else warn U05 "the network worked at the first try in every pod" "$retried pods had to retry (up to $worst tries, about 1 s apart)"; fi

  kexec "$REF_NS" loader touch /tmp/stop; wait $lp
  load_verdict U06 "traffic between the other nodes while $node drains and refills" "$lf"
  if need_cilium; then
    local r1; r1=$(restarted "$r0" "$(restart_counts "$CILIUM_NS")")
    if [[ -z $r1 ]]; then pass U07 "no Cilium container restarted"; else fail U07 "no Cilium container restarted" "$r1"; fi
    info U07 "pod IPs in use when $node is full" "$(cdbg "$node" status -o jsonpath='{.ipam.status}' 2>/dev/null | sed 's/, *$//')"
  fi
  "$K" -n "$REF_NS" scale deploy/refill --replicas=0 >/dev/null
  wait_until "$REFILL_TIMEOUT" 2 no_pods_on "$node"
  if ! ref_released U08 "IPs released after the test pods are gone" "$node"; then
    # Cilium's own clean-up: 10 min for an IP that no pod came to use, two rounds 5 min apart for an endpoint without a pod
    if wait_until 900 15 ips_gone "$node"; then info U08 "late clean-up by Cilium" "all IPs free $(ms2s $(( WAITED_MS + 90000 )))s after the pods were gone"
    else fail U08 "late clean-up by Cilium" "$(ips_held "$node") IPs still held 16 min after the pods were gone: they are lost until the agent restarts"; fi
  fi
  multus_verdict "$node" "$m0"
}

suite_main() {
  if [[ $ALLOW_DISRUPTIVE != 1 ]]; then skip U00 "refill a drained node" "ALLOW_DISRUPTIVE=0: it fills a node with pods and drains it; needs a human's approval"; return; fi
  (( SCHED_COUNT >= 2 )) || { skip U00 "refill a drained node" "needs 2+ schedulable nodes (have $SCHED_COUNT)"; return; }
  local nodes=${REFILL_NODES//,/ } n
  [[ $nodes == all ]] && nodes=$WORKER_NODES
  [[ -n $nodes ]] || nodes=$(disrupt_target)
  [[ -n $nodes ]] || { skip U00 "refill a drained node" "no worker that is not also a control-plane node; set REFILL_NODES"; return; }
  REF_NS=$(ns_name refill)
  trap ref_cleanup EXIT
  for n in $nodes; do
    ns_create "$REF_NS"
    refill_node "$n"
    [[ $KEEP_NS == 1 && $nodes != *" "* ]] || ns_delete_wait "$REF_NS"
  done
}
