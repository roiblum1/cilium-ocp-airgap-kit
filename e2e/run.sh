#!/usr/bin/env bash
# Cilium E2E verification runner.
#
#   ./e2e/run.sh list                 show suites
#   ./e2e/run.sh preflight            always run this first
#   ./e2e/run.sh all                  every suite except perf, conformance, disruption and refill, in order
#   ./e2e/run.sh churn netpol         selected suites (names or numbers)
#   ./e2e/run.sh report               rebuild results/<RUN_ID>/report.md
#   ./e2e/run.sh teardown             delete everything the suites created (namespaces, pools, BGP objects, node labels)
#
# RUN_ID=<id> groups several invocations into one results directory (default: new timestamp per invocation).
# Exit code: 0 = no FAIL in this invocation, 1 = at least one FAIL, 2 = could not run.
set -uo pipefail
E2E_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export E2E_DIR
(( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )) || { echo "bash >= 4.4 required (have $BASH_VERSION)"; exit 2; }
# shellcheck source=lib/common.sh
source "$E2E_DIR/lib/common.sh"

SUITES=(
  "00-preflight|preflight|tools, access, images, config sanity, feature detection"
  "10-health|health|Cilium/OpenShift health, kube-proxy replacement, cilium connectivity test"
  "15-monitoring|monitoring|metrics endpoints, Prometheus targets + dashboard labels, Grafana dashboards with data"
  "20-churn|churn|pod burst create/delete, soak cycles, IP/endpoint leaks, network-ready-at-start, rollout under load"
  "25-statefulset|sts|StatefulSet start-up, stable DNS, pod replacement, scale, rolling update under load"
  "30-services|services|ClusterIP balancing, affinity, traffic policies, NodePort, host-network, service programming bench"
  "33-conntrack|conntrack|20 open TCP connections per pod: established, tracked by Cilium on both nodes, none breaks"
  "35-netpol|netpol|NetworkPolicy + CiliumNetworkPolicy (L3/L4/L7/FQDN), policy propagation time, Hubble drops"
  "40-ocp-routes|routes|OpenShift Routes through the default router: HTTP, edge, passthrough, re-encrypt, route options, router + NetworkPolicy"
  "45-capture|capture|tcpdump on a node through oc debug: pod traffic, VXLAN, pcap file"
  "50-lb-l2|lb-l2|LoadBalancer via L2 announcements: IPAM, ARP leader, reachability, balancing, failover"
  "60-lb-bgp|lb-bgp|LoadBalancer via BGP: sessions, advertisements, reachability, ECMP, failover"
  "70-ingress-gateway|gateway|Cilium Ingress (Envoy) and Gateway API routes, TLS, splits, rewrites"
  "80-perf|perf|cilium connectivity perf (throughput/latency), pods on the same node and across nodes, optional"
  "85-conformance|conformance|OpenShift conformance: openshift-tests from the release (default suite openshift/network/third-party), optional"
  "90-disruption|disruption|agent/operator restart, node drain (+ reboot), watch during an upgrade, all with traffic; ALLOW_DISRUPTIVE=1, optional"
  "95-refill|refill|a node full of pods (500) is drained and uncordoned, every pod must come back with network; ALLOW_DISRUPTIVE=1, optional"
)

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; echo; list; }
list() { local s; printf '%-20s %-10s %s\n' SUITE ALIAS WHAT; for s in "${SUITES[@]}"; do IFS='|' read -r f a d <<<"$s"; printf '%-20s %-10s %s\n' "$f" "$a" "$d"; done; }
resolve() { local s f a; for s in "${SUITES[@]}"; do IFS='|' read -r f a _ <<<"$s"; [[ $1 == "$f" || $1 == "$a" || $1 == "${f%%-*}" ]] && { echo "$f"; return 0; }; done; return 1; }

run_suite() {
  local f=$1 before
  SUITE=${f#*-}; export SUITE
  before=$(grep -c $'\tFAIL\t' "$RESULTS" || true)
  step "suite $f  (log: $RUN_DIR/logs/$f.log)"
  ( set +e; source "$E2E_DIR/lib/common.sh"; load_config; discover
    # shellcheck disable=SC1090
    source "$E2E_DIR/suites/$f.sh"; suite_main ) 2>&1 | tee -a "$RUN_DIR/logs/$f.log"
  local after; after=$(grep -c $'\tFAIL\t' "$RESULTS" || true)
  (( after > before )) && FAILED_SUITES+=("$f")
  return 0
}

teardown() {
  step "teardown (namespaces ${E2E_PREFIX}-*, e2e-labelled cluster objects, node labels)"
  local nss; nss=$("$K" get ns -l "$E2E_LABEL=true" -o name 2>/dev/null)
  [[ -n $nss ]] && { log "deleting: $(echo $nss)"; "$K" delete $nss --wait=false; }
  local kind
  for kind in ciliumloadbalancerippools ciliuml2announcementpolicies ciliumbgpclusterconfigs ciliumbgppeerconfigs \
              ciliumbgpadvertisements ciliumnetworkpolicies ciliumclusterwidenetworkpolicies; do
    "$K" get "$kind" >/dev/null 2>&1 && "$K" delete "$kind" -A -l "$E2E_LABEL=true" --ignore-not-found 2>/dev/null
  done
  "$K" delete secret -n kube-system -l "$E2E_LABEL=true" --ignore-not-found >/dev/null 2>&1
  "$K" delete clusterrolebinding -l "$E2E_LABEL=true" --ignore-not-found >/dev/null 2>&1   # perf SCC grant (OpenShift)
  local key; for key in lab.cilium.io/lb e2e.cilium.io/l2 e2e.cilium.io/bgp; do
    "$K" get nodes -l "$key" -o name 2>/dev/null | xargs -r -I{} "$K" label {} "$key-" >/dev/null
  done
  log "teardown requested; namespaces finish deleting in the background"
}

main() {
  [[ $# -gt 0 ]] || { usage; exit 0; }
  case $1 in -h|--help|help) usage; exit 0;; list) list; exit 0;; esac
  load_config; init_run
  log "run $RUN_ID  results: $RUN_DIR"
  FAILED_SUITES=()
  case $1 in
    teardown) teardown; exit 0;;
    report) python3 "$HELPERS" report "$RUN_DIR"; exit 0;;
    all) set -- 00 10 15 20 25 30 33 35 40 45 50 60 70;;
  esac
  local a f
  for a in "$@"; do
    f=$(resolve "$a") || die "unknown suite '$a' (see: $0 list)"
    run_suite "$f"
  done
  python3 "$HELPERS" report "$RUN_DIR" >/dev/null
  step "summary"
  awk -F'\t' 'NR>1 {c[$3]++} END {printf "PASS=%d FAIL=%d WARN=%d SKIP=%d INFO=%d\n", c["PASS"], c["FAIL"], c["WARN"], c["SKIP"], c["INFO"]}' "$RESULTS"
  log "report: $RUN_DIR/report.md"
  if (( ${#FAILED_SUITES[@]} )); then log "suites with FAIL: ${FAILED_SUITES[*]}"; exit 1; fi
  exit 0
}
main "$@"
