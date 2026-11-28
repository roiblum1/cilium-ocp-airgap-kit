# shellcheck shell=bash
# 80-perf: `cilium connectivity perf` — netperf TCP_RR / TCP_CRR / TCP_STREAM, pod-to-pod and host-to-host,
# same node and across nodes. Optional (not part of `all`): it loads the nodes for several minutes.

suite_main() {
  [[ -n $CILIUM_CLI ]] || { skip F00 "cilium connectivity perf" "cilium CLI not found"; return; }
  need_cilium || { skip F00 "cilium connectivity perf" "Cilium not present"; return; }
  local ns=cilium-test-perf dir="$RUN_DIR/artifacts/perf"
  mkdir -p "$dir"
  ns_create "$ns-1" pod-security.kubernetes.io/enforce=privileged security.openshift.io/scc.podSecurityLabelSync=false
  if [[ $IS_OCP == 1 ]]; then
    cat <<EOF | kapply >/dev/null
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: e2e-privileged, namespace: $ns-1}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: "system:openshift:scc:privileged"}
subjects: [{apiGroup: rbac.authorization.k8s.io, kind: Group, name: "system:serviceaccounts:$ns-1"}]
EOF
  fi
  step "cilium connectivity perf (${PERF_DURATION:-10s} x ${PERF_SAMPLES:-3} samples, TCP_RR + TCP_CRR + STREAM)"
  local out="$dir/perf.log" rc
  "$CILIUM_CLI" connectivity perf -n "$CILIUM_NS" --test-namespace "$ns" --performance-image "$(img netperf)" \
    --duration "${PERF_DURATION:-10s}" --samples "${PERF_SAMPLES:-3}" --crr --report-dir "$dir" > "$out" 2>&1; rc=$?
  if (( rc == 0 )); then pass F01 "cilium connectivity perf completed" "results: artifacts/perf/"
  else fail F01 "cilium connectivity perf completed" "rc=$rc — see artifacts/perf/perf.log"; fi
  # keep the summary tables in the report
  grep -E '^\s*(📋|\||[A-Za-z-]+ +\|)' "$out" | head -60 > "$dir/summary.txt"
  local line; while IFS= read -r line; do [[ -n ${line// /} ]] && metric F01 perf "$line"; done < <(grep -E 'TCP_(RR|CRR|STREAM)|UDP_' "$out" | head -40)
  ns_delete "$ns-1"
}
