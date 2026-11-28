# shellcheck shell=bash
# 50-lb-l2: Service type LoadBalancer without BGP — LB-IPAM + L2 announcements (ARP) on the VM workers.
source "$E2E_DIR/lib/lb.sh"

lease_holder() { jp lease "cilium-l2announce-$1.$2" -n "$CILIUM_NS" -o jsonpath='{.spec.holderIdentity}' 2>/dev/null; }

suite_main() {
  local why; why=$(ensure_l2) || { skip L00 "L2 LoadBalancer" "$why"; return; }
  local ns; ns=$(ns_name lb-l2)
  cleanup_on_exit "$ns"
  ns_create "$ns"
  local rep=$(( SCHED_COUNT < 3 ? 3 : SCHED_COUNT )) nodes; nodes=$(l2_nodes)
  info L00 "L2 setup" "pool $L2_POOL_START-$L2_POOL_STOP, announcing nodes: $nodes"
  echo_deploy "$ns" web "$rep" | kapply >/dev/null
  lb_svc "$ns" web web l2 | kapply >/dev/null
  wait_ready "$ns" deploy/web 180

  step "L01 IP allocation"
  local ip t0; t0=$(now_ms)
  if ip=$(wait_lb_ip "$ns" web 60); then
    metric L01 lb_ip_assign "$(ms2s $(( $(now_ms) - t0 )))" s
    python3 "$HELPERS" in-range "$ip" "$L2_POOL_START" "$L2_POOL_STOP" && pass L01 "LoadBalancer IP assigned from e2e-l2-pool" "$ip" || fail L01 "LoadBalancer IP inside the pool" "$ip"
  else fail L01 "LoadBalancer IP assigned" "no IP after 60s: $("$K" -n "$ns" get svc web -o jsonpath='{.status.conditions}')"; return; fi

  step "L02 ARP leader election"
  local holder=""; wait_until 30 1 bash -c "[[ -n \$($K -n $CILIUM_NS get lease cilium-l2announce-$ns.web -o jsonpath='{.spec.holderIdentity}' 2>/dev/null) ]]"
  holder=$(lease_holder "$ns" web)
  [[ -n $holder && " $nodes " == *" $holder "* ]] && pass L02 "one announcing node holds the lease" "$holder" || fail L02 "one announcing node holds the lease" "holder='${holder}' allowed: $nodes"

  step "L03 reachability and balancing from the external client"
  local f="$RUN_DIR/artifacts/l2-dist.txt"
  t0=$(now_ms)
  if wait_until 30 1 ext_sh "curl -sf -m 2 -o /dev/null http://$ip/"; then
    metric L03 first_external_success "$(ms2s $(( $(now_ms) - t0 )))" s
    ext_hits "http://$ip/" "$LB_REQUESTS" > "$f"
    dist_check L03 "external client -> L2 VIP balances over all backends" "$f" "$rep" 60
  else fail L03 "external client reaches http://$ip/" "check the client is on (or routed to) the VM segment; NSX/ACI may drop ARP replies for the VIP (docs/aci-bgp-and-l2.md)"; return; fi
  local srcips; srcips=$(ext_sh "for i in 1 2 3 4 5 6; do curl -s -m 2 http://$ip/ | grep -m1 '^IP='; done" | sort -u | tr '\n' ' ')
  info L03 "source IP seen by backends (externalTrafficPolicy=Cluster → SNAT for remote backends)" "$srcips"

  step "L04 ARP replies come from one MAC"
  if ext_sh "command -v arping" >/dev/null 2>&1; then
    local dev macs; dev=$(ext_sh "ip route get $ip" 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -1)
    macs=$(ext_sh "arping -c 3 -I $dev $ip 2>/dev/null" | grep -o -i -E '([0-9a-f]{2}:){5}[0-9a-f]{2}' | sort -u | tr '\n' ' ')
    if [[ -z $macs ]]; then info L04 "ARP from the client" "no ARP reply on $dev (client is routed, not on the VIP segment)"
    elif [[ $(wc -w <<<"$macs") == 1 ]]; then pass L04 "exactly one MAC answers ARP for $ip" "$macs (lease holder $holder)"
    else fail L04 "exactly one MAC answers ARP for $ip" "$macs"; fi
  else info L04 "ARP check" "arping not installed on the external client"; fi

  step "L05 failover: stop announcing from $holder (label removed, ${LOAD_SECONDS}s load)"
  local lf="$RUN_DIR/artifacts/l2-failover-load.txt" lp newholder
  ext_load "http://$ip/" "$LOAD_SECONDS" > "$lf" &
  lp=$!
  sleep 5
  t0=$(now_ms)
  "$K" label node "$holder" "$L2_NODE_LABEL-" >/dev/null
  if wait_until 60 0.5 bash -c "h=\$($K -n $CILIUM_NS get lease cilium-l2announce-$ns.web -o jsonpath='{.spec.holderIdentity}'); [[ -n \$h && \$h != $holder ]]"; then
    newholder=$(lease_holder "$ns" web)
    metric L05 lease_move "$(ms2s $(( $(now_ms) - t0 )))" s
    pass L05 "lease moved to another node" "$holder -> $newholder in $(ms2s $(( $(now_ms) - t0 )))s"
  else fail L05 "lease moved to another node" "still $(lease_holder "$ns" web) after 60s (only one node in L2 set?)"; fi
  wait $lp
  "$K" label node "$holder" "$L2_NODE_LABEL=true" --overwrite >/dev/null
  python3 "$HELPERS" codes < "$lf" | while read -r l; do metric L05 failover_traffic "$l"; done
  recovered "$lf" && pass L05 "traffic recovered after VIP moved (gratuitous ARP picked up)" "$(python3 "$HELPERS" codes < "$lf")" \
    || fail L05 "traffic recovered after VIP moved" "$(python3 "$HELPERS" codes < "$lf") — client ARP cache not updated? (GARP blocked by fabric / NSX?)"

  if [[ $ALLOW_DISRUPTIVE == 1 ]]; then
    step "L06 failover: restart the Cilium agent on the lease holder"
    holder=$(lease_holder "$ns" web)
    lf="$RUN_DIR/artifacts/l2-agent-restart-load.txt"
    ext_load "http://$ip/" "$LOAD_SECONDS" > "$lf" &
    lp=$!
    sleep 5; "$K" -n "$CILIUM_NS" delete pod "$(cilium_pod_on "$holder")" --wait=false >/dev/null
    wait $lp
    "$K" -n "$CILIUM_NS" rollout status ds/cilium --timeout=300s >/dev/null
    recovered "$lf" && pass L06 "traffic recovered after agent restart on holder" "$(python3 "$HELPERS" codes < "$lf")" || fail L06 "traffic recovered after agent restart on holder" "$(python3 "$HELPERS" codes < "$lf")"
  else skip L06 "agent restart failover" "ALLOW_DISRUPTIVE=0"; fi
}
