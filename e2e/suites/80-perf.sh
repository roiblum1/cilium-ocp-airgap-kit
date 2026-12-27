# shellcheck shell=bash
# 80-perf: `cilium connectivity perf` — netperf TCP_RR / TCP_CRR / TCP_STREAM, pod-to-pod and host-to-host,
# same node (F02) and across nodes (F03). Optional (not part of `all`): it loads the nodes for several minutes.

suite_main() {
  [[ -n $CILIUM_CLI ]] || { skip F00 "cilium connectivity perf" "cilium CLI not found"; return; }
  need_cilium || { skip F00 "cilium connectivity perf" "Cilium not present"; return; }
  local ns=cilium-test-perf dir="$RUN_DIR/artifacts/perf"
  mkdir -p "$dir"
  # cilium-cli deletes and recreates its test namespace ($ns-1), so it can't be prepared in advance: its labels
  # go through --namespace-labels, and on OpenShift the SCC grant is a ClusterRoleBinding to the namespace's
  # service-account group, which survives the namespace being recreated. Both carry $E2E_LABEL for teardown.
  local labels="$E2E_LABEL=true,e2e.cilium.io/run=$RUN_ID,pod-security.kubernetes.io/enforce=privileged,security.openshift.io/scc.podSecurityLabelSync=false"
  local crb="e2e-privileged-$ns-1"
  if [[ $IS_OCP == 1 ]]; then
    cat <<EOF | kapply >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: $crb, labels: {$E2E_LABEL: "true"}}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:openshift:scc:privileged"}
subjects: [{apiGroup: rbac.authorization.k8s.io, kind: Group, name: "system:serviceaccounts:$ns-1"}]
EOF
  fi
  step "cilium connectivity perf (${PERF_DURATION:-10s} x ${PERF_SAMPLES:-3} samples, TCP_RR + TCP_CRR + STREAM)"
  local out="$dir/perf.log" rc
  "$CILIUM_CLI" connectivity perf -n "$CILIUM_NS" --test-namespace "$ns" --namespace-labels "$labels" --performance-image "$(img netperf)" \
    --duration "${PERF_DURATION:-10s}" --samples "${PERF_SAMPLES:-3}" --crr --report-dir "$dir" > "$out" 2>&1; rc=$?
  if (( rc == 0 )); then pass F01 "cilium connectivity perf completed" "results: artifacts/perf/"
  else fail F01 "cilium connectivity perf completed" "rc=$rc — see artifacts/perf/perf.log"; fi
  # one metric per scenario, node placement and test (mean of the samples), and the pod-to-pod numbers as checks
  local means="$dir/means.tsv" name value unit place
  python3 "$HELPERS" perf < "$out" > "$means"
  while IFS=$'\t' read -r name value unit; do metric F01 "$name" "$value" "$unit"; done < "$means"
  val() { awk -F'\t' -v k="$1" -v u="$2" '$1 == k && $3 == u {print $2}' "$means"; }
  pod_numbers() { # pod_numbers <ID> <title> <same-node|other-node>
    local p="pod-to-pod $3" one many rr p99 crr
    one=$(val "$p TCP_STREAM" Mbit/s); many=$(val "$p TCP_STREAM_MULTI" Mbit/s)
    rr=$(val "$p TCP_RR" op/s); p99=$(val "$p TCP_RR p99" us); crr=$(val "$p TCP_CRR" op/s)
    if [[ -n $one && -n $many && -n $rr && -n $crr ]]; then
      pass "$1" "$2" "one stream $one Mbit/s, several streams $many Mbit/s, $rr requests/s on one connection (p99 $p99 us), $crr new connections/s"
    else fail "$1" "$2" "results missing (stream=${one:-none} multi=${many:-none} rr=${rr:-none} crr=${crr:-none}) — see artifacts/perf/perf.log"; fi
  }
  pod_numbers F02 "pod to pod on the same node measured" same-node
  if (( SCHED_COUNT >= 2 )); then pod_numbers F03 "pod to pod across nodes measured" other-node
  else skip F03 "pod to pod across nodes measured" "one schedulable node"; fi
  for place in same-node other-node; do
    info F04 "what the pod network costs, $place" "pods reach $(python3 - "$(val "pod-to-pod $place TCP_STREAM" Mbit/s)" "$(val "host-to-host $place TCP_STREAM" Mbit/s)" "$(val "pod-to-pod $place TCP_RR" op/s)" "$(val "host-to-host $place TCP_RR" op/s)" <<'EOF'
import sys
a = [float(x or 0) for x in sys.argv[1:]]
print("%.0f%% of the node's own single-stream bandwidth and %.0f%% of its request rate" % (100 * a[0] / a[1], 100 * a[2] / a[3]) if all(a) else "? (results missing)")
EOF
)"
  done
  if [[ $KEEP_NS == 1 ]]; then
    log "KEEP_NS=1: keeping namespace $ns-1 (and on OpenShift clusterrolebinding $crb); ./e2e/run.sh teardown removes both"
  else
    ns_delete "$ns-1"
    if [[ $IS_OCP == 1 ]]; then "$K" delete clusterrolebinding "$crb" --ignore-not-found >/dev/null 2>&1; fi
  fi
}
