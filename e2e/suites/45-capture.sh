# shellcheck shell=bash
# 45-capture: can a person debug with tcpdump on a node? Runs tcpdump through `oc debug node/<node>` and checks that pod
# traffic is visible: between nodes, on one node, inside the VXLAN tunnel, and as a pcap file for Wireshark.

CAP_SECONDS=45 CAP_PIDS=()

# cap_start <tag> <node> <tcpdump args...>: capture in the background into artifacts/capture-<tag>.out.
# With --no-stdin, `oc debug` prints the pod's log: tcpdump's own messages (stderr) arrive in the same stream as the packets.
# That is fine for text, but it would corrupt a pcap (-w -), so there they are dropped inside the pod.
cap_start() {
  local out="$RUN_DIR/artifacts/capture-$1.out" node=$2; shift 2
  # shellcheck disable=SC2016
  "$K" debug "node/$node" --to-namespace="$CAP_NS" -q --no-stdin --no-tty ${CAPTURE_IMAGE:+--image="$CAPTURE_IMAGE"} \
    -- sh -c 't=$1; shift; case " $* " in *" -w "*) exec 2>/dev/null;; esac; timeout "$t" tcpdump -nn "$@"; exit 0' sh "$CAP_SECONDS" "$@" > "$out" 2> "${out%.out}.err" &
  CAP_PIDS+=($!)
}
# all debug pods run, and the text captures say "listening on" (tcpdump writes nothing to a pcap before the first packet)
cap_listening() {
  local t
  (( $("$K" -n "$CAP_NS" get pods --no-headers 2>/dev/null | grep -cE -- '-debug-.* Running ') >= ${#CAP_PIDS[@]} )) || return 1
  for t in "$@"; do grep -aq 'listening on' "$RUN_DIR/artifacts/capture-$t.out" || return 1; done
}
ip_hex() { local IFS=.; # shellcheck disable=SC2086
  printf '0x%02x%02x%02x%02x' $1; }

# cap_check <ID> <title> <tag> <client ip> <server ip> <requests>: every request's SYN and the server's SYN-ACK are in the capture
cap_check() {
  local id=$1 title=$2 f="$RUN_DIR/artifacts/capture-$3.out" c=${4//./\\.} s=${5//./\\.} n=$6 syn ack ifs
  syn=$(grep -oE "IP $c\.[0-9]+ > $s\.8080: Flags \[S\]" "$f" | sort -u | wc -l | tr -d ' ')
  ack=$(grep -oE "IP $s\.8080 > $c\.[0-9]+: Flags \[S\.\]" "$f" | sort -u | wc -l | tr -d ' ')
  ifs=$(grep -oE '^[0-9:.]+ [^ ]+ +(In|Out|B|M|P) ' "$f" | awk '{print $2}' | sort -u | tr '\n' ' ')
  if (( syn >= n && ack >= n )); then pass "$id" "$title" "$syn connections, both directions${ifs:+; seen on: $ifs}"
  else fail "$id" "$title" "of $n connections: $syn with the client's SYN, $ack with the server's answer (artifacts/capture-$3.out)"; fi
}

suite_main() {
  if [[ $IS_OCP != 1 && -z $CAPTURE_IMAGE ]]; then skip K00 "tcpdump through oc debug node" "not OpenShift: set CAPTURE_IMAGE to an image with tcpdump"; return; fi
  if ! "$K" debug --help 2>/dev/null | grep -q -- --to-namespace; then skip K00 "tcpdump through oc debug node" "needs oc (kubectl debug works differently)"; return; fi
  CAP_NS=$(ns_name capture)
  cleanup_on_exit "$CAP_NS"
  # `oc debug node/` pods are privileged and use the node's network
  ns_create "$CAP_NS" pod-security.kubernetes.io/enforce=privileged security.openshift.io/scc.podSecurityLabelSync=false
  local ns=$CAP_NS n out host

  step "K01 tcpdump starts on every node"
  for n in $SCHED_NODES; do
    out=$(timeout 180 "$K" debug "node/$n" --to-namespace="$ns" -q --no-stdin --no-tty ${CAPTURE_IMAGE:+--image="$CAPTURE_IMAGE"} \
      -- sh -c 'tcpdump --version 2>&1 | head -1; [ -x /host/usr/sbin/tcpdump ] || [ -x /host/usr/bin/tcpdump ] && echo ONHOST' 2>&1)
    if grep -q '^tcpdump version' <<<"$out"; then pass K01 "oc debug node/$n has tcpdump" "$(grep -m1 '^tcpdump version' <<<"$out")"
    else fail K01 "oc debug node/$n has tcpdump" "$(tail -c 300 <<<"$out") — debug image not mirrored? set CAPTURE_IMAGE"; return; fi
    grep -q ONHOST <<<"$out" && host=yes || host=no
  done
  info K01 "tcpdump on the node itself, after chroot /host" "$host$( [[ $host == no ]] && echo ': run it in the debug pod, without chroot' )"

  step "setup: a client, a server on the same node and a server on another node"
  local a b; a=${SCHED_NODES%% *}; b=$(awk '{print $2}' <<<"$SCHED_NODES")
  client_pod "$ns" client "$a" | kapply >/dev/null
  { echo_deploy "$ns" near 1 | awk -v n="$a" '{print} /^    spec:$/ {print "      nodeName: " n}'; echo ---
    [[ -n $b ]] && { echo_deploy "$ns" far 1 | awk -v n="$b" '{print} /^    spec:$/ {print "      nodeName: " n}'; echo ---; }
    svc "$ns" near near; } | kapply >/dev/null
  if ! { wait_ready "$ns" client 180 && wait_ready "$ns" deploy/near 180 && { [[ -z $b ]] || wait_ready "$ns" deploy/far 180; }; }; then
    fail K00 "test pods Ready" "not Ready after 180s"; return; fi
  local cip near far="" vip req=10; vip=$(svc_ip "$ns" near)
  cip=$(jp pod client -n "$ns" -o jsonpath='{.status.podIP}'); near=$(pods_wide "$ns" near | awk '{print $3; exit}')
  [[ -n $b ]] && far=$(pods_wide "$ns" far | awk '{print $3; exit}')

  step "capture on the nodes while the client sends $req requests to each server"
  local tags=(near vip) port=${CFG_tunnel_port:-8472} tunnel=0
  cap_start near "$a" -l -i any "tcp port 8080 and host $near and host $cip"
  cap_start vip "$a" -l -i any "tcp port 8080 and host $vip"
  if [[ -n $far ]]; then
    tags+=(far-client far-server)
    cap_start far-client "$a" -l -i any "tcp port 8080 and host $far"
    cap_start far-server "$b" -l -i any "tcp port 8080 and host $far"
    cap_start pcap "$a" -U -w - -i any "tcp port 8080 and host $far"
    # tcpdump takes UDP 8472 for another protocol (OTV), so tell it that this is VXLAN
    if need_cilium && [[ ${CFG_routing_mode:-tunnel} == tunnel && ${CFG_tunnel_protocol:-vxlan} == vxlan ]]; then
      local c f; c=$(ip_hex "$cip"); f=$(ip_hex "$far")   # source and destination of the packet inside the tunnel
      tunnel=1; tags+=(vxlan)
      cap_start vxlan "$a" -l -i any -T vxlan "udp port $port and ((udp[42:4] = $c and udp[46:4] = $f) or (udp[42:4] = $f and udp[46:4] = $c))"
    fi
  fi
  if ! wait_until 90 1 cap_listening "${tags[@]}"; then
    fail K00 "captures started" "$(for n in "${tags[@]}"; do cap_listening "$n" || echo "$n: $(tail -c 200 "$RUN_DIR/artifacts/capture-$n.out" | tr -cd '[:print:]') $(tail -c 200 "$RUN_DIR/artifacts/capture-$n.err")"; done | tr '\n' ' ')$("$K" -n "$ns" get pods --no-headers 2>/dev/null | awk '/-debug-/ {print $1, $3}' | tr '\n' ' ')"; return; fi
  sleep 2
  local u; for u in "$near" ${far:+"$far"} "near.$ns.svc"; do hits "$ns" client "http://$u:8080/" "$req" > "$RUN_DIR/artifacts/capture-hits-$u.txt"; done
  log "waiting for the captures to end"; wait "${CAP_PIDS[@]}"

  if [[ -n $far ]]; then
    cap_check K02 "pod to pod across nodes, on the client's node ($a)" far-client "$cip" "$far" "$req"
    cap_check K02 "pod to pod across nodes, on the server's node ($b)" far-server "$cip" "$far" "$req"
  else skip K02 "pod to pod across nodes" "one schedulable node"; fi
  cap_check K03 "pod to pod on one node ($a)" near "$cip" "$near" "$req"
  if (( tunnel )); then
    local vf="$RUN_DIR/artifacts/capture-vxlan.out" inner outer
    inner=$(grep -cE "IP ${cip//./\\.}\.[0-9]+ > ${far//./\\.}\.8080" "$vf" || true)
    outer=$(grep -E "\.$port: VXLAN" "$vf" | awk '{print $2}' | sort | uniq -c | awk '{print $2": "$1}' | tr '\n' ' ')
    (( inner >= req )) && pass K04 "pod packets inside the VXLAN tunnel (UDP $port)" "$inner packets from the client to the server; tunnel packets per interface: $outer" \
      || fail K04 "pod packets inside the VXLAN tunnel (UDP $port)" "$inner packets from the client to the server (artifacts/capture-vxlan.out)"
  elif [[ -n $far ]]; then skip K04 "pod packets inside the VXLAN tunnel" "routing=${CFG_routing_mode:-?} tunnel=${CFG_tunnel_protocol:-none}"; fi
  local v; v=$(grep -c "${vip//./\\.}" "$RUN_DIR/artifacts/capture-vip.out" || true)
  info K05 "what a request to a Service looks like in a capture" "$( (( v > 0 )) && echo "the ClusterIP $vip is visible ($v packets)" || echo "only the pod IP: Cilium replaces the ClusterIP before the packet is sent, so filter on the pod's IP" )"
  if [[ -n $far ]]; then
    mv "$RUN_DIR/artifacts/capture-pcap.out" "$RUN_DIR/artifacts/capture.pcap"
    if out=$(python3 "$HELPERS" pcap "$RUN_DIR/artifacts/capture.pcap" "$cip" "$far"); then pass K06 "capture saved as a pcap file on the bastion" "artifacts/capture.pcap: $out. Command: oc debug node/$a --no-stdin -q -- sh -c 'timeout 30 tcpdump -nn -U -w - -i any host $far 2>/dev/null' > capture.pcap"
    else fail K06 "capture saved as a pcap file on the bastion" "$out"; fi
  fi
}
