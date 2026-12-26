# shellcheck shell=bash
# 80-perf: `cilium connectivity perf` — netperf TCP_RR / TCP_CRR / TCP_STREAM, pod-to-pod and host-to-host,
# same node and across nodes. Optional (not part of `all`): it loads the nodes for several minutes.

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
  # keep the summary tables in the report
  grep -E '^\s*(📋|\||[A-Za-z-]+ +\|)' "$out" | head -60 > "$dir/summary.txt"
  local line; while IFS= read -r line; do [[ -n ${line// /} ]] && metric F01 perf "$line"; done < <(grep -E 'TCP_(RR|CRR|STREAM)|UDP_' "$out" | head -40)
  if [[ $KEEP_NS == 1 ]]; then
    log "KEEP_NS=1: keeping namespace $ns-1 (and on OpenShift clusterrolebinding $crb); ./e2e/run.sh teardown removes both"
  else
    ns_delete "$ns-1"
    if [[ $IS_OCP == 1 ]]; then "$K" delete clusterrolebinding "$crb" --ignore-not-found >/dev/null 2>&1; fi
  fi
}
