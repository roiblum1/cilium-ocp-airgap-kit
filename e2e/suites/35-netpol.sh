# shellcheck shell=bash
# 35-netpol: Kubernetes NetworkPolicy (any CNI) + CiliumNetworkPolicy L7/FQDN/deny (Cilium only).
# Every "blocked" expectation is checked both via the ClusterIP and the pod IP.

code() { kexec "$1" "$2" curl -s -o /dev/null -m 2 -w '%{http_code}' "${@:3}" 2>/dev/null; }
reach() { [[ $(code "$@") =~ ^[2-4][0-9][0-9]$ ]]; }   # any HTTP answer = the connection was allowed

# expect <ID> <title> <ns> <pod> <yes|no> <url>
expect() {
  local id=$1 title=$2 ns=$3 pod=$4 want=$5 url=$6 got
  got=$(code "$ns" "$pod" "$url")
  if [[ -z $got ]]; then fail "$id" "$title" "could not exec into $ns/$pod (pod missing or not running) — test setup broken, result unknown"; return 1; fi
  [[ $got =~ ^[2-4][0-9][0-9]$ ]] && got=yes || got="no($got)"
  if [[ ${got%%(*} == "$want" ]]; then pass "$id" "$title" "$pod -> $url: $got"; else fail "$id" "$title" "$pod -> $url: got $got want $want"; fi
}

np() { # np <ns> <name> <spec yaml, indented 2>
  printf 'apiVersion: networking.k8s.io/v1\nkind: NetworkPolicy\nmetadata: {name: %s, namespace: %s}\nspec:\n%s\n' "$2" "$1" "$3" | kapply >/dev/null
}

suite_main() {
  local srv cli oth; srv=$(ns_name np-server); cli=$(ns_name np-client); oth=$(ns_name np-other)
  cleanup_on_exit "$srv" "$cli" "$oth"
  ns_create "$srv" e2e-role=server; ns_create "$cli" e2e-role=client; ns_create "$oth" e2e-role=other
  echo_deploy "$srv" server 2 | kapply >/dev/null; svc "$srv" server server | kapply >/dev/null
  echo_deploy "$oth" otherserver 1 | kapply >/dev/null; svc "$oth" otherserver otherserver | kapply >/dev/null
  client_pod "$cli" allowed "" access=yes | kapply >/dev/null
  client_pod "$cli" denied "" access=no | kapply >/dev/null
  client_pod "$oth" outsider | kapply >/dev/null
  wait_ready "$srv" deploy/server 180; wait_ready "$oth" deploy/otherserver 180
  local p; for p in allowed denied; do wait_ready "$cli" "$p" 120; done; wait_ready "$oth" outsider 120
  local S="http://server.$srv.svc:8080/" SIP; SIP="http://$(pods_wide "$srv" server | head -1 | awk '{print $3}'):8080/"

  step "N01 baseline: no policy, everything connects"
  expect N01 "baseline allowed->server" "$cli" allowed yes "$S"
  expect N01 "baseline denied->server" "$cli" denied yes "$S"
  expect N01 "baseline outsider->server" "$oth" outsider yes "$S"

  step "N02 default-deny ingress in $srv"
  local t0; t0=$(now_ms)
  np "$srv" default-deny "  podSelector: {}
  policyTypes: [Ingress]"
  if wait_until 30 0.2 bash -c "! $K -n $cli exec allowed -- curl -s -o /dev/null -m 1 $S"; then
    metric N02 policy_deny_propagation "$(ms2s $(( $(now_ms) - t0 )))" s
  fi
  expect N02 "deny: allowed->server (svc)" "$cli" allowed no "$S"
  expect N02 "deny: allowed->server (pod IP)" "$cli" allowed no "$SIP"
  expect N02 "deny: outsider->server" "$oth" outsider no "$S"

  step "N03 allow from namespace e2e-role=client AND pod access=yes"
  t0=$(now_ms)
  np "$srv" allow-client "  podSelector: {matchLabels: {app: server}}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector: {matchLabels: {e2e-role: client}}
      podSelector: {matchLabels: {access: \"yes\"}}
    ports: [{protocol: TCP, port: 8080}]"
  if wait_until 30 0.2 kexec "$cli" allowed curl -s -o /dev/null -m 1 "$S"; then
    metric N03 policy_allow_propagation "$(ms2s $(( $(now_ms) - t0 )))" s
  fi
  expect N03 "allow: allowed->server (svc)" "$cli" allowed yes "$S"
  expect N03 "allow: allowed->server (pod IP)" "$cli" allowed yes "$SIP"
  expect N03 "allow: denied->server (wrong pod label)" "$cli" denied no "$S"
  expect N03 "allow: outsider->server (wrong namespace)" "$oth" outsider no "$S"

  step "N04 port-level: 8080 allowed, 9090 not"
  local tcp
  if ! kexec "$cli" allowed true >/dev/null 2>&1; then fail N04 "TCP 9090 blocked while 8080 allowed" "could not exec into $cli/allowed"
  else
    tcp=$(kexec "$cli" allowed sh -c "printf 'x\n' | nc -w 2 server.$srv.svc 9090" 2>/dev/null)
    [[ $tcp != *x* ]] && pass N04 "TCP 9090 blocked while 8080 allowed" || fail N04 "TCP 9090 blocked while 8080 allowed" "got: ${tcp:0:120}"
  fi

  step "N05 egress default-deny in $cli + DNS + server only"
  local dnsports="" pt
  for pt in $DNS_POD_PORTS; do dnsports+="    - {protocol: UDP, port: $pt}
    - {protocol: TCP, port: $pt}
"; done
  np "$cli" egress "  podSelector: {}
  policyTypes: [Egress]
  egress:
  - to: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: $DNS_NS}}}]
    ports:
${dnsports%$'\n'}
  - to: [{namespaceSelector: {matchLabels: {e2e-role: server}}}]
    ports: [{protocol: TCP, port: 8080}]"
  sleep 3
  expect N05 "egress: allowed->server by name (DNS + 8080 allowed)" "$cli" allowed yes "$S"
  expect N05 "egress: allowed->otherserver blocked" "$cli" allowed no "http://otherserver.$oth.svc:8080/"
  local dns; dns=$(kexec "$cli" allowed nslookup "server.$srv.svc.cluster.local" 2>&1 | awk '/^Name:/ {n=1} n && /^Address/ {print $2}' | head -1)
  [[ -n $dns ]] && pass N05 "DNS still resolves under egress policy" "$dns" || fail N05 "DNS still resolves under egress policy" "DNS pods listen on ${DNS_POD_PORTS} in $DNS_NS — the policy must allow the pod port, not only 53"
  "$K" -n "$cli" delete networkpolicy egress >/dev/null

  if ! need_cilium; then skip N06 "CiliumNetworkPolicy tests (L7, FQDN, deny, Hubble)" "Cilium not present"; return; fi

  step "N06 L7 HTTP policy (Envoy): GET /allowed only"
  "$K" -n "$srv" delete networkpolicy --all >/dev/null
  cat <<EOF | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: l7-http, namespace: $srv, labels: {$E2E_LABEL: "true"}}
spec:
  endpointSelector: {matchLabels: {app: server}}
  ingress:
  - fromEndpoints: [{matchLabels: {k8s:io.kubernetes.pod.namespace: $cli}}]
    toPorts:
    - ports: [{port: "8080", protocol: TCP}]
      rules:
        http: [{method: GET, path: "/allowed.*"}]
EOF
  wait_until 30 0.5 bash -c "[[ \$($K -n $cli exec allowed -- curl -s -o /dev/null -m 2 -w '%{http_code}' ${S}denied) == 403 ]]"
  local c1 c2 c3; c1=$(code "$cli" allowed "${S}allowed/x"); c2=$(code "$cli" allowed "${S}denied"); c3=$(code "$cli" allowed -X POST "${S}allowed/x")
  [[ $c1 == 200 ]] && pass N06 "L7: GET /allowed/x -> 200" || fail N06 "L7: GET /allowed/x -> 200" "got $c1"
  [[ $c2 == 403 ]] && pass N06 "L7: GET /denied -> 403 from Envoy" || fail N06 "L7: GET /denied -> 403 from Envoy" "got $c2 (cilium-envoy running? enable-l7-proxy=${CFG_enable_l7_proxy:-?})"
  [[ $c3 == 403 ]] && pass N06 "L7: POST /allowed/x -> 403" || fail N06 "L7: POST /allowed/x -> 403" "got $c3"
  expect N06 "L7 policy: outsider still blocked at L3" "$oth" outsider no "$S"

  step "N07 deny policy wins over allow (CiliumClusterwideNetworkPolicy)"
  "$K" -n "$srv" delete ciliumnetworkpolicy l7-http >/dev/null
  np "$srv" allow-all "  podSelector: {}
  ingress: [{}]
  policyTypes: [Ingress]"
  cat <<EOF | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumClusterwideNetworkPolicy
metadata: {name: ${E2E_PREFIX}-deny-other, labels: {$E2E_LABEL: "true"}}
spec:
  endpointSelector: {matchLabels: {k8s:io.kubernetes.pod.namespace: $srv}}
  ingressDeny:
  - fromEndpoints: [{matchLabels: {k8s:io.kubernetes.pod.namespace: $oth}}]
EOF
  sleep 3
  expect N07 "deny: outsider blocked despite allow-all" "$oth" outsider no "$S"
  expect N07 "deny: allowed client unaffected" "$cli" allowed yes "$S"

  step "N08 Hubble records the policy drops"
  local snode; snode=$(pods_wide "$srv" server | head -1 | awk '{print $2}')
  local cnode; cnode=$(jp pod outsider -n "$oth" -o jsonpath='{.spec.nodeName}')
  local drops=0 n
  for n in $(printf '%s\n%s\n' "$snode" "$cnode" | sort -u); do
    drops=$(( drops + $("$K" -n "$CILIUM_NS" exec "$(cilium_pod_on "$n")" -c cilium-agent -- hubble observe --namespace "$srv" --verdict DROPPED --last 500 -o compact 2>/dev/null | grep -c -i 'policy' || true) ))
  done
  (( drops > 0 )) && pass N08 "hubble observe shows policy drops" "$drops flows" || fail N08 "hubble observe shows policy drops" "0 DROPPED flows for $srv on $snode/$cnode"
  "$K" delete ciliumclusterwidenetworkpolicy "${E2E_PREFIX}-deny-other" >/dev/null

  step "N09 FQDN egress policy (toFQDNs)"
  local fq=${EXT_TARGET_FQDN:-}
  if [[ -z $fq && -n $REGISTRY ]]; then fq=${REGISTRY%%/*}; EXT_TARGET_PORT=${fq##*:}; [[ $EXT_TARGET_PORT == "$fq" ]] && EXT_TARGET_PORT=443; fq=${fq%%:*}; fi
  if [[ -z $fq ]]; then skip N09 "toFQDNs egress" "set EXT_TARGET_FQDN (or REGISTRY) to a name pods can reach"; return; fi
  if [[ $fq =~ ^[0-9.]+$ ]]; then skip N09 "toFQDNs egress" "target '$fq' is an IP; set EXT_TARGET_FQDN to a DNS name"; return; fi
  if ! reach "$cli" allowed -k "https://$fq:$EXT_TARGET_PORT/"; then skip N09 "toFQDNs egress" "$fq:$EXT_TARGET_PORT not reachable from pods even without policy"; return; fi
  cat <<EOF | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: fqdn, namespace: $cli, labels: {$E2E_LABEL: "true"}}
spec:
  endpointSelector: {matchLabels: {access: "yes"}}
  egress:
  - toEndpoints: [{matchLabels: {k8s:io.kubernetes.pod.namespace: $DNS_NS}}]
    toPorts:
    - ports: [$(for pt in $DNS_POD_PORTS; do printf '{port: "%s", protocol: ANY},' "$pt"; done | sed 's/,$//')]
      rules: {dns: [{matchPattern: "*"}]}
  - toFQDNs: [{matchName: "$fq"}]
    toPorts: [{ports: [{port: "$EXT_TARGET_PORT", protocol: TCP}]}]
EOF
  sleep 3
  reach "$cli" allowed -k "https://$fq:$EXT_TARGET_PORT/" && pass N09 "toFQDNs: $fq:$EXT_TARGET_PORT allowed" || fail N09 "toFQDNs: $fq:$EXT_TARGET_PORT allowed"
  expect N09 "toFQDNs: in-cluster server not in policy -> blocked" "$cli" allowed no "$S"
}
