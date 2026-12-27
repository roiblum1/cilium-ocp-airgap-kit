# shellcheck shell=bash
# 33-conntrack: every test pod opens 20 TCP connections to other pods and keeps them open. Checks that all are established,
# that Cilium's connection-tracking table has each one on both nodes, and that none breaks while they stay open.

# What each pod runs: a TCP echo server on 9090, the client connections, and its own state on http 8080. A broken
# connection is never reopened, so it is missing from the next snapshot.
conn_script() {
  cat <<'EOF'
W=/tmp/www; mkdir -p $W /tmp/c; : > /tmp/feed; echo ok > $W/ok
httpd -p 8080 -h $W
tcpsvd -c 5000 0 9090 cat &
until wget -q -T 3 -O /tmp/peers "http://ctl.$NS.svc:8080/peers" 2>/dev/null && grep -q "^$POD_IP " /tmp/peers; do sleep 2; done
# the next $CONNS pods after this one in the list, which wraps around and alternates between the nodes
awk -v me="$POD_IP" -v n="$CONNS" '{ip[NR]=$1; if ($1==me) at=NR} END {for (i=1; c<n; i++) {p=(at+i-1)%NR+1; if (p!=at) {print ip[p]; c++}}}' /tmp/peers > /tmp/mine
i=0
while read -r ip; do i=$((i+1)); tail -n +1 -f /tmp/feed 2>/dev/null | nc "$ip" 9090 > /tmp/c/$i & done < /tmp/mine
n=0
while :; do
  n=$((n+1)); echo "$n" >> /tmp/feed; sleep 3
  { wc -l /tmp/c/* | awk -v s="$n" '$2!="total" {if (m=="" || $1<m) m=$1} END {print "sent=" s " echoed_min=" m+0}'
    awk '$3 ~ /:2382$/ && $4=="01" {print $2, $3}' /proc/net/tcp; } > $W/state.tmp
  mv $W/state.tmp $W/state
done
EOF
}

conn_yaml() { # conn_yaml <ns> <replicas> <connections per pod>
  cat <<EOF
apiVersion: v1
kind: Pod
metadata: {name: ctl, namespace: $1, labels: {app: ctl}}
spec:
  terminationGracePeriodSeconds: 1
  containers:
  - name: c
    image: $(img busybox)
    command: [sh, -c, "mkdir -p /tmp/www; echo ok > /tmp/www/ok; exec httpd -f -p 8080 -h /tmp/www"]
    readinessProbe: {httpGet: {path: /ok, port: 8080}, periodSeconds: 2}
$(secctx 4)
---
$(svc "$1" ctl ctl)
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: conn, namespace: $1}
spec:
  replicas: $2
  selector: {matchLabels: {app: conn}}
  template:
    metadata: {labels: {app: conn}}
    spec:
      terminationGracePeriodSeconds: 1
      topologySpreadConstraints:
      - {maxSkew: 1, topologyKey: kubernetes.io/hostname, whenUnsatisfiable: ScheduleAnyway, labelSelector: {matchLabels: {app: conn}}}
      containers:
      - name: c
        image: $(img busybox)
        env:
        - {name: NS, value: "$1"}
        - {name: CONNS, value: "$3"}
        - {name: POD_IP, valueFrom: {fieldRef: {fieldPath: status.podIP}}}
        command:
        - sh
        - -c
        - |
$(conn_script | sed 's/^/          /')
        readinessProbe: {httpGet: {path: /ok, port: 8080}, periodSeconds: 3}
        resources: {requests: {cpu: 5m, memory: 24Mi}}
$(secctx 8)
EOF
}

# ct_states <ns> <file>: every pod's own list of established connections
ct_states() {
  kexec "$1" ctl sh -c 'while read -r ip node; do echo "POD $ip $node"; wget -q -T 5 -O - "http://$ip:8080/state" 2>/dev/null || echo UNREACHABLE; done < /tmp/www/peers' > "$2"
}
# ct_tables <file>: the test connections in every node's Cilium conntrack table
ct_tables() {
  local n
  for n in $ALL_NODES; do echo "NODE $n"; cdbg "$n" bpf ct list global 2>/dev/null | grep -E '^TCP .*:9090 '; done > "$1"
}
ct_established() { ct_states "$1" "$2"; python3 "$HELPERS" ct-pods --conns "$3" "$2"; }
ct_tracked()     { ct_tables "$2"; python3 "$HELPERS" ct-table "$1" "$2"; }

suite_main() {
  local ns; ns=$(ns_name conntrack)
  cleanup_on_exit "$ns"
  ns_create "$ns"
  local total=$(( CONNTRACK_PODS_PER_NODE * SCHED_COUNT )) c=$CONNTRACK_CONNS_PER_POD a="$RUN_DIR/artifacts" out
  (( total >= 2 )) || { fail T00 "test pods Ready" "needs at least 2 pods (CONNTRACK_PODS_PER_NODE x nodes = $total)"; return; }

  step "T01 $total pods, $c TCP connections from each to other pods"
  conn_yaml "$ns" "$total" "$c" | kapply >/dev/null
  if wait_ready "$ns" ctl 180 && wait_ready "$ns" deploy/conn $(( 180 + total )); then pass T00 "test pods Ready" "$total pods on $SCHED_COUNT nodes"
  else fail T00 "test pods Ready" "$(ready_count "$ns" conn)/$total"; return; fi
  # one "ip node" line per pod, alternating between the nodes: the pods read it and connect to the ones after them
  pods_wide "$ns" conn | awk '{printf "%06d %s %s\n", k[$2]++, $3, $2}' | sort | awk '{print $2, $3}' > "$a/conntrack-peers.txt"
  "$K" -n "$ns" exec -i ctl -- sh -c 'cat > /tmp/www/peers.tmp && mv /tmp/www/peers.tmp /tmp/www/peers' < "$a/conntrack-peers.txt"
  if wait_until $(( 60 + total )) 3 ct_established "$ns" "$a/conntrack-pods-1.txt" "$c"; then
    out=$(python3 "$HELPERS" ct-pods --conns "$c" "$a/conntrack-pods-1.txt")
    pass T01 "every pod holds $c established TCP connections" "$out, after $(ms2s "$WAITED_MS")s"
  else
    fail T01 "every pod holds $c established TCP connections" "$(python3 "$HELPERS" ct-pods --conns "$c" "$a/conntrack-pods-1.txt")"; fi

  if need_cilium; then
    step "T02 the same connections in Cilium's connection-tracking tables"
    if out=$(ct_tracked "$a/conntrack-pods-1.txt" "$a/conntrack-table-1.txt"); then pass T02 "Cilium tracks every connection on the client's and the server's node" "$out"
    else fail T02 "Cilium tracks every connection on the client's and the server's node" "$out"; fi
    local n used max
    for n in $SCHED_NODES; do
      used=$(cdbg "$n" bpf ct list global 2>/dev/null | grep -c '^TCP ' || true)
      max=$(cdbg "$n" status --verbose 2>/dev/null | awk '/^ *TCP connection tracking/ {print $NF}')
      info T05 "TCP conntrack table on $n" "$used entries, room for ${max:-?}"
      metric T05 "ct_tcp_entries_$n" "$used" "of ${max:-?}"
    done
  else skip T02 "Cilium tracks every connection" "Cilium not present"; fi

  step "T03 keep them open for ${CONNTRACK_HOLD_SECONDS}s with a little traffic on each"
  sleep "$CONNTRACK_HOLD_SECONDS"
  ct_states "$ns" "$a/conntrack-pods-2.txt"
  if out=$(python3 "$HELPERS" ct-kept "$a/conntrack-pods-1.txt" "$a/conntrack-pods-2.txt"); then pass T03 "no connection broke in ${CONNTRACK_HOLD_SECONDS}s and data still flows" "$out"
  else fail T03 "no connection broke in ${CONNTRACK_HOLD_SECONDS}s and data still flows" "$out"; fi

  if ! need_cilium; then return; fi
  if [[ $ALLOW_DISRUPTIVE != 1 ]]; then skip T04 "connections survive a Cilium agent restart" "ALLOW_DISRUPTIVE=0"; return; fi
  local node=${SCHED_NODES%% *} old; old=$(cilium_pod_on "$node")
  step "T04 restart the Cilium agent on $node while the connections are open"
  "$K" -n "$CILIUM_NS" delete pod "$old" --wait=false >/dev/null
  if ! wait_until 300 3 agent_ready_on "$node" "$old"; then fail T04 "connections survive a Cilium agent restart" "agent on $node not Ready after 300s"; return; fi
  sleep 15
  ct_states "$ns" "$a/conntrack-pods-3.txt"
  if out=$(python3 "$HELPERS" ct-kept "$a/conntrack-pods-2.txt" "$a/conntrack-pods-3.txt"); then pass T04 "connections survive a Cilium agent restart" "$node: $out"
  else fail T04 "connections survive a Cilium agent restart" "$node: $out"; fi
  if out=$(ct_tracked "$a/conntrack-pods-3.txt" "$a/conntrack-table-3.txt"); then pass T04 "still in the conntrack tables after the agent restart" "$out"
  else fail T04 "still in the conntrack tables after the agent restart" "$out"; fi
}
