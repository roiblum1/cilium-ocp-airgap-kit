#!/usr/bin/env bash
# Collect what a human (or Cilium/Red Hat support) needs to debug a failed suite. Read-only.
#   ./e2e/tools/collect-debug.sh [RUN_ID]     → e2e/results/<RUN_ID>/debug-<time>.tar.gz
# Uses `cilium sysdump` when the cilium CLI is available, and always adds a light-weight bundle.
set -uo pipefail
E2E_DIR=$(cd "$(dirname "$0")/.." && pwd); export E2E_DIR
# shellcheck source=../lib/common.sh
source "$E2E_DIR/lib/common.sh"
load_config
RUN_ID=${1:-${RUN_ID:-debug}}; init_run
OUT=$RUN_DIR/debug-$(date +%H%M%S); mkdir -p "$OUT"
log "collecting into $OUT"

run() { local f=$1; shift; "$@" > "$OUT/$f" 2>&1; }
run nodes.txt "$K" get nodes -o wide
run clusteroperators.txt "$K" get co
run cilium-pods.txt "$K" -n "$CILIUM_NS" get pods -o wide
run cilium-config.yaml "$K" -n "$CILIUM_NS" get cm cilium-config -o yaml
run cilium-crs.yaml "$K" get ciliumnodes,ciliumloadbalancerippools,ciliuml2announcementpolicies,ciliumbgpclusterconfigs,ciliumbgppeerconfigs,ciliumbgpadvertisements,ciliumbgpnodeconfigs,ciliumclusterwidenetworkpolicies -o yaml
run e2e-objects.txt bash -c "for ns in \$($K get ns -l $E2E_LABEL=true -o name | cut -d/ -f2); do echo \"== \$ns\"; $K -n \$ns get all,networkpolicy,ciliumnetworkpolicy,ciliumendpoints,ingress -o wide; $K -n \$ns get gateway,httproute -o yaml 2>/dev/null; done"
run e2e-events.txt bash -c "for ns in \$($K get ns -l $E2E_LABEL=true -o name | cut -d/ -f2); do echo \"== \$ns\"; $K -n \$ns get events --sort-by=.lastTimestamp | tail -50; done"
run leases.txt "$K" -n "$CILIUM_NS" get leases
run gateway-api.txt bash -c "$K get crd | grep gateway.networking; $K get gatewayclass -o yaml"
run operator.log "$K" -n "$CILIUM_NS" logs deploy/cilium-operator --tail=3000
for p in $("$K" -n "$CILIUM_NS" get pods -l k8s-app=cilium -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{"\n"}{end}' | tr ' ' ':'); do
  pod=${p%%:*} node=${p#*:}
  run "agent-$node.log" "$K" -n "$CILIUM_NS" logs "$pod" -c cilium-agent --tail=3000
  run "agent-$node-status.txt" "$K" -n "$CILIUM_NS" exec "$pod" -c cilium-agent -- cilium-dbg status --verbose
  run "agent-$node-services.txt" "$K" -n "$CILIUM_NS" exec "$pod" -c cilium-agent -- cilium-dbg service list
  run "agent-$node-endpoints.txt" "$K" -n "$CILIUM_NS" exec "$pod" -c cilium-agent -- cilium-dbg endpoint list
  run "agent-$node-bgp.txt" "$K" -n "$CILIUM_NS" exec "$pod" -c cilium-agent -- sh -c 'cilium-dbg bgp peers; cilium-dbg bgp routes advertised ipv4 unicast'
  run "agent-$node-drops.txt" "$K" -n "$CILIUM_NS" exec "$pod" -c cilium-agent -- hubble observe --verdict DROPPED --last 300 -o compact
done
for p in $("$K" -n "$CILIUM_NS" get pods -l k8s-app=cilium-envoy -o name 2>/dev/null); do run "envoy-${p#pod/}.log" "$K" -n "$CILIUM_NS" logs "$p" --tail=2000; done

if [[ -n $CILIUM_CLI ]]; then
  log "cilium sysdump (a few minutes)"
  "$CILIUM_CLI" sysdump -n "$CILIUM_NS" --output-filename "$OUT/cilium-sysdump" > "$OUT/sysdump.log" 2>&1 || log "sysdump failed, see $OUT/sysdump.log"
fi
tar -czf "$OUT.tar.gz" -C "$RUN_DIR" "$(basename "$OUT")" && rm -rf "$OUT"
log "bundle: $OUT.tar.gz"
