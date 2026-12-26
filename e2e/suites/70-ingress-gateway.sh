# shellcheck shell=bash
# 70-ingress-gateway: north-south L7 through Envoy.
#   Part A  Cilium Ingress (networking.k8s.io/v1 Ingress, ingressClassName cilium)  — works without Gateway API CRDs
#   Part B  Gateway API (GatewayClass from GATEWAY_CLASS, or "cilium" when Accepted) — HTTPRoute matches, filters, splits, TLS, ReferenceGrant
source "$E2E_DIR/lib/lb.sh"

# gen_cert <dir> <cn> — self-signed wildcard cert for *.HOSTNAME_SUFFIX
gen_cert() {
  openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj "/CN=$2" -addext "subjectAltName=DNS:$2" \
    -keyout "$1/tls.key" -out "$1/tls.crt" >/dev/null 2>&1
}
tls_secret() { "$K" -n "$1" create secret tls "$2" --cert="$3/tls.crt" --key="$3/tls.key" --dry-run=client -o yaml | kapply >/dev/null; }

# hostname_prefix_dist <file> → "v1=<n> v2=<n> err=<n>"
split_count() { awk '/^Hostname=v1-/ {a++} /^Hostname=v2-/ {b++} !/^Hostname=/ {e++} END {printf "v1=%d v2=%d err=%d", a, b, e}' "$1"; }

suite_main() {
  local ns; ns=$(ns_name l7)
  cleanup_on_exit "$ns" "$(ns_name l7-be)"
  ns_create "$ns"; ns_create "$(ns_name l7-be)"
  echo_deploy "$ns" v1 2 | kapply >/dev/null; svc "$ns" v1 v1 | kapply >/dev/null
  echo_deploy "$ns" v2 2 | kapply >/dev/null; svc "$ns" v2 v2 | kapply >/dev/null
  echo_deploy "$(ns_name l7-be)" xns 1 | kapply >/dev/null; svc "$(ns_name l7-be)" xns xns | kapply >/dev/null
  wait_ready "$ns" deploy/v1 180; wait_ready "$ns" deploy/v2 180
  local tmp; tmp=$(mktemp -d); local have_tls=0
  command -v openssl >/dev/null && gen_cert "$tmp" "*.$HOSTNAME_SUFFIX" && have_tls=1
  ensure_l2 >/dev/null 2>&1 || true     # gives LB services labelled lb.cilium.io/mode=l2 an IP, when configured
  ingress_tests "$ns" "$tmp" "$have_tls"
  gateway_tests "$ns" "$tmp" "$have_tls"
  rm -rf "$tmp"
}

# ------------------------------------------------------------------ Part A: Cilium Ingress
ingress_tests() {
  local ns=$1 tmp=$2 have_tls=$3
  if [[ -z $INGRESS_CLASS ]]; then skip I00 "Ingress" "INGRESS_CLASS empty"; return; fi
  if ! kq get ingressclass "$INGRESS_CLASS"; then skip I00 "Ingress" "IngressClass $INGRESS_CLASS not found (Cilium: ingressController.enabled=true)"; return; fi
  # a/b: plain HTTP (path + host routing). t: TLS — Cilium redirects http->https for TLS hosts (enforce-ingress-https)
  local ha="a.$HOSTNAME_SUFFIX" hb="b.$HOSTNAME_SUFFIX" ht="t.$HOSTNAME_SUFFIX"
  [[ $have_tls == 1 ]] && tls_secret "$ns" e2e-tls "$tmp"
  cat <<EOF | kapply >/dev/null
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: e2e, namespace: $ns}
spec:
  ingressClassName: $INGRESS_CLASS
$( [[ $have_tls == 1 ]] && printf '  tls: [{hosts: ["%s"], secretName: e2e-tls}]\n' "$ht" )
  rules:
  - host: $ha
    http:
      paths:
      - {path: /v1, pathType: Prefix, backend: {service: {name: v1, port: {number: 8080}}}}
      - {path: /v2, pathType: Prefix, backend: {service: {name: v2, port: {number: 8080}}}}
  - host: $hb
    http:
      paths:
      - {path: /, pathType: Prefix, backend: {service: {name: v2, port: {number: 8080}}}}
  - host: $ht
    http:
      paths:
      - {path: /, pathType: Prefix, backend: {service: {name: v1, port: {number: 8080}}}}
EOF
  # address: LB IP if the ingress service got one, else NodePort on a node
  local addr="" port=80 sport=443 how
  wait_until 60 2 bash -c "[[ -n \$($K -n $ns get ingress e2e -o jsonpath='{.status.loadBalancer.ingress[0].ip}') ]]" && addr=$(jp ingress e2e -n "$ns" -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
  if [[ -n $addr ]]; then how="LoadBalancer IP"
  else
    local isvc="cilium-ingress" ins=$CILIUM_NS
    [[ $(jp ingress e2e -n "$ns" -o jsonpath='{.metadata.annotations.ingress\.cilium\.io/loadbalancer-mode}') == dedicated || ${CFG_ingress_default_lb_mode:-} == dedicated ]] && { isvc="cilium-ingress-e2e"; ins=$ns; }
    addr=$(tr ' ' '\n' <<<"$NODE_IPS" | head -1 | cut -d= -f2)
    port=$(jp svc "$isvc" -n "$ins" -o jsonpath='{.spec.ports[?(@.port==80)].nodePort}'); sport=$(jp svc "$isvc" -n "$ins" -o jsonpath='{.spec.ports[?(@.port==443)].nodePort}')
    how="NodePort (no LB IP: set L2_POOL_* so the ingress service gets one)"
  fi
  info I00 "Cilium Ingress address" "$addr:$port ($how)"
  [[ -n $addr && -n $port ]] || { fail I01 "Ingress reachable" "no address"; return; }

  step "I01 path routing"
  local r1 r2 r3
  wait_until 60 2 ext_sh "curl -sf -m 2 -o /dev/null --resolve $ha:$port:$addr http://$ha:$port/v1"
  r1=$(ext_sh "curl -s -m 3 --resolve $ha:$port:$addr http://$ha:$port/v1/x" | grep -m1 '^Hostname=')
  r2=$(ext_sh "curl -s -m 3 --resolve $ha:$port:$addr http://$ha:$port/v2/x" | grep -m1 '^Hostname=')
  [[ $r1 == Hostname=v1-* ]] && pass I01 "Ingress /v1 -> v1" "$r1" || fail I01 "Ingress /v1 -> v1" "${r1:-no answer}"
  [[ $r2 == Hostname=v2-* ]] && pass I01 "Ingress /v2 -> v2" "$r2" || fail I01 "Ingress /v2 -> v2" "${r2:-no answer}"
  step "I02 host routing"
  r3=$(ext_sh "curl -s -m 3 --resolve $hb:$port:$addr http://$hb:$port/anything" | grep -m1 '^Hostname=')
  [[ $r3 == Hostname=v2-* ]] && pass I02 "Ingress host $hb -> v2" "$r3" || fail I02 "Ingress host $hb -> v2" "${r3:-no answer}"
  local unk; unk=$(ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code}' --resolve nope.$HOSTNAME_SUFFIX:$port:$addr http://nope.$HOSTNAME_SUFFIX:$port/")
  [[ $unk == 404 ]] && pass I02 "unknown host -> 404" || warn I02 "unknown host -> 404" "got $unk"
  if [[ $have_tls == 1 && -n $sport ]]; then
    step "I03 TLS termination"
    local tc rd; tc=$(ext_sh "curl -sk -m 3 --resolve $ht:$sport:$addr https://$ht:$sport/" | grep -m1 '^Hostname=')
    [[ $tc == Hostname=v1-* ]] && pass I03 "Ingress TLS https://$ht terminates and routes to v1" "$tc" || fail I03 "Ingress TLS https://$ht terminates and routes to v1" "${tc:-no answer}"
    rd=$(ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code}' --resolve $ht:$port:$addr http://$ht:$port/")
    [[ $rd == 301 || $rd == 308 ]] && pass I03 "http://$ht redirects to https (TLS host)" "http $rd" || warn I03 "http://$ht redirects to https (TLS host)" "got $rd (enforce-ingress-https=${CFG_enforce_ingress_https:-?})"
  else skip I03 "Ingress TLS" "openssl missing or no 443 port"; fi
  local f="$RUN_DIR/artifacts/ingress-dist.txt"
  ext_hits "http://$ha:$port/v1/" 60 "--resolve $ha:$port:$addr" > "$f"
  dist_check I04 "Envoy balances /v1 over both v1 pods" "$f" 2 60

  if need_cilium; then
    step "I05 Ingress + default-deny (Envoy traffic has identity 'ingress')"
    cat <<EOF | kapply >/dev/null
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny, namespace: $ns}
spec: {podSelector: {}, policyTypes: [Ingress]}
EOF
    sleep 4
    local d1; d1=$(ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code}' --resolve $ha:$port:$addr http://$ha:$port/v1")
    [[ $d1 != 2* && $d1 != 3* ]] && pass I05 "default-deny blocks Envoy -> backend" "http $d1" || fail I05 "default-deny blocks Envoy -> backend" "got $d1"
    cat <<EOF | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: allow-from-ingress, namespace: $ns, labels: {$E2E_LABEL: "true"}}
spec:
  endpointSelector: {}
  ingress: [{fromEntities: [ingress]}]
EOF
    wait_until 20 1 ext_sh "curl -sf -m 2 -o /dev/null --resolve $ha:$port:$addr http://$ha:$port/v1" \
      && pass I05 "fromEntities: [ingress] lets Envoy through again" || fail I05 "fromEntities: [ingress] lets Envoy through again"
    "$K" -n "$ns" delete networkpolicy default-deny >/dev/null; "$K" -n "$ns" delete ciliumnetworkpolicy allow-from-ingress >/dev/null
  fi
  "$K" -n "$ns" delete ingress e2e >/dev/null
}

# ------------------------------------------------------------------ Part B: Gateway API
gateway_tests() {
  local ns=$1 tmp=$2 have_tls=$3 cls=$GATEWAY_CLASS
  if ! kq get crd httproutes.gateway.networking.k8s.io; then skip G00 "Gateway API" "Gateway API CRDs not installed"; return; fi
  if [[ -z $cls ]]; then
    [[ $(jp gatewayclass cilium -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2>/dev/null) == True ]] && cls=cilium
  fi
  if [[ -z $cls ]]; then
    local why
    if [[ ${CFG_enable_gateway_api:-false} != true ]]; then
      why="Cilium's Gateway API controller is off (enable-gateway-api is not true in cilium-config: gatewayAPI.enabled=false, the kit's open-source default; Isovalent also needs GatewayAPI in enterprise.featureGate.approved)"
    else
      why="gatewayAPI is enabled but GatewayClass 'cilium' is missing or not Accepted; preflight P06 shows why the operator disabled it (open-source 1.20 needs Gateway API CRDs >= v1.6.1: OpenShift 4.22 ships v1.4.1, 5.0 ships v1.5.1, not tested yet)"
    fi
    skip G00 "Gateway API" "no usable GatewayClass: $why — see AGENTS.md. Set GATEWAY_CLASS to test another implementation"
    return
  fi
  local acc; acc=$(jp gatewayclass "$cls" -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2>/dev/null)
  [[ $acc == True ]] && pass G00 "GatewayClass $cls Accepted" "$(jp gatewayclass "$cls" -o jsonpath='{.spec.controllerName}')" || { fail G00 "GatewayClass $cls Accepted" "Accepted=$acc"; return; }
  local be; be=$(ns_name l7-be)
  local lk=${GATEWAY_LB_LABEL%%=*} lv=${GATEWAY_LB_LABEL#*=}
  [[ $have_tls == 1 ]] && tls_secret "$ns" gw-tls "$tmp"

  step "G01 Gateway"
  cat <<EOF | kapply >/dev/null
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: gw, namespace: $ns}
spec:
  gatewayClassName: $cls
  infrastructure:
    labels: {$lk: "$lv"}
  listeners:
  - {name: http, protocol: HTTP, port: 80, hostname: "*.$HOSTNAME_SUFFIX", allowedRoutes: {namespaces: {from: Same}}}
$( [[ $have_tls == 1 ]] && printf '  - {name: https, protocol: HTTPS, port: 443, hostname: "*.%s", tls: {mode: Terminate, certificateRefs: [{kind: Secret, name: gw-tls}]}, allowedRoutes: {namespaces: {from: Same}}}\n' "$HOSTNAME_SUFFIX" )
EOF
  local gip="" t0; t0=$(now_ms)
  if wait_until 120 2 bash -c "[[ \$($K -n $ns get gateway gw -o jsonpath='{.status.conditions[?(@.type==\"Programmed\")].status}') == True && -n \$($K -n $ns get gateway gw -o jsonpath='{.status.addresses[0].value}') ]]"; then
    gip=$(jp gateway gw -n "$ns" -o jsonpath='{.status.addresses[0].value}')
    metric G01 gateway_programmed "$(ms2s $(( $(now_ms) - t0 )))" s
    pass G01 "Gateway Programmed with an address" "$gip"
  else
    fail G01 "Gateway Programmed with an address" "$("$K" -n "$ns" get gateway gw -o jsonpath='{range .status.conditions[*]}{.type}={.status}({.reason}) {end}') — an LB pool must select label $GATEWAY_LB_LABEL"
    return
  fi

  local H="r.$HOSTNAME_SUFFIX" R="--resolve r.$HOSTNAME_SUFFIX:80:$gip"
  cat <<EOF | kapply >/dev/null
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: routes, namespace: $ns}
spec:
  parentRefs: [{name: gw, sectionName: http}]
  hostnames: ["$H"]
  rules:
  - matches: [{path: {type: PathPrefix, value: /v1}}]
    backendRefs: [{name: v1, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /v2}}]
    backendRefs: [{name: v2, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /canary}, headers: [{name: x-canary, value: "true"}]}]
    backendRefs: [{name: v2, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /canary}}]
    backendRefs: [{name: v1, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /split}}]
    backendRefs: [{name: v1, port: 8080, weight: 80}, {name: v2, port: 8080, weight: 20}]
  - matches: [{path: {type: PathPrefix, value: /hdr}}]
    filters:
    - {type: RequestHeaderModifier, requestHeaderModifier: {add: [{name: x-e2e, value: added}]}}
    - {type: ResponseHeaderModifier, responseHeaderModifier: {add: [{name: x-e2e-resp, value: "yes"}]}}
    backendRefs: [{name: v1, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /old}}]
    filters: [{type: URLRewrite, urlRewrite: {path: {type: ReplacePrefixMatch, replacePrefixMatch: /new}}}]
    backendRefs: [{name: v1, port: 8080}]
  - matches: [{path: {type: PathPrefix, value: /redirect}}]
    filters: [{type: RequestRedirect, requestRedirect: {scheme: https, statusCode: 301}}]
EOF
  step "G02 HTTPRoute status"
  if wait_until 60 2 bash -c "[[ \$($K -n $ns get httproute routes -o jsonpath='{.status.parents[0].conditions[?(@.type==\"Accepted\")].status}') == True && \$($K -n $ns get httproute routes -o jsonpath='{.status.parents[0].conditions[?(@.type==\"ResolvedRefs\")].status}') == True ]]"; then
    pass G02 "HTTPRoute Accepted + ResolvedRefs"
  else fail G02 "HTTPRoute Accepted + ResolvedRefs" "$("$K" -n "$ns" get httproute routes -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status}({.reason}) {end}')"; fi
  wait_until 60 2 ext_sh "curl -sf -m 2 -o /dev/null $R http://$H/v1"

  step "G03 matches"
  local g1 g2 g3 g4
  g1=$(ext_sh "curl -s -m 3 $R http://$H/v1" | grep -m1 '^Hostname='); g2=$(ext_sh "curl -s -m 3 $R http://$H/v2" | grep -m1 '^Hostname=')
  g3=$(ext_sh "curl -s -m 3 $R -H 'x-canary: true' http://$H/canary" | grep -m1 '^Hostname='); g4=$(ext_sh "curl -s -m 3 $R http://$H/canary" | grep -m1 '^Hostname=')
  [[ $g1 == Hostname=v1-* ]] && pass G03 "PathPrefix /v1 -> v1" || fail G03 "PathPrefix /v1 -> v1" "${g1:-no answer}"
  [[ $g2 == Hostname=v2-* ]] && pass G03 "PathPrefix /v2 -> v2" || fail G03 "PathPrefix /v2 -> v2" "${g2:-no answer}"
  [[ $g3 == Hostname=v2-* ]] && pass G03 "header x-canary:true -> v2" || fail G03 "header x-canary:true -> v2" "${g3:-no answer}"
  [[ $g4 == Hostname=v1-* ]] && pass G03 "no header -> v1" || fail G03 "no header -> v1" "${g4:-no answer}"
  local unk; unk=$(ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code}' $R http://$H/nothing-matches")
  [[ $unk == 404 ]] && pass G03 "unmatched path -> 404" || warn G03 "unmatched path -> 404" "got $unk"

  step "G04 weighted split 80/20"
  local f="$RUN_DIR/artifacts/gw-split.txt" sc v1n tot
  ext_hits "http://$H/split" 200 "$R" > "$f"
  sc=$(split_count "$f"); v1n=$(sed 's/v1=\([0-9]*\).*/\1/' <<<"$sc"); tot=$(grep -c '^Hostname=' "$f")
  metric G04 split "$sc"
  if (( tot > 0 )) && python3 -c "import sys; r=$v1n/$tot; sys.exit(0 if 0.70<=r<=0.90 else 1)"; then pass G04 "80/20 split within ±10 points" "$sc"
  else fail G04 "80/20 split within ±10 points" "$sc"; fi

  step "G05 filters"
  local hdr; hdr=$(ext_sh "curl -s -m 3 -D - $R http://$H/hdr")
  grep -qi '^RequestHeader=X-E2e:added' <<<"$hdr" && pass G05 "RequestHeaderModifier adds x-e2e" || fail G05 "RequestHeaderModifier adds x-e2e" "$(grep -i 'x-e2e' <<<"$hdr" | head -2 | tr '\n' ' ')"
  grep -qi '^x-e2e-resp: yes' <<<"$hdr" && pass G05 "ResponseHeaderModifier adds x-e2e-resp" || fail G05 "ResponseHeaderModifier adds x-e2e-resp"
  local url; url=$(ext_sh "curl -s -m 3 $R http://$H/old/path" | grep -m1 '^URL=')
  [[ $url == URL=/new/path* ]] && pass G05 "URLRewrite /old -> /new" "$url" || fail G05 "URLRewrite /old -> /new" "${url:-no answer}"
  local rd; rd=$(ext_sh "curl -s -m 3 -o /dev/null -w '%{http_code} %{redirect_url}' $R http://$H/redirect")
  [[ $rd == "301 https://$H"* ]] && pass G05 "RequestRedirect -> 301 https" "$rd" || fail G05 "RequestRedirect -> 301 https" "$rd"

  if [[ $have_tls == 1 ]]; then
    step "G06 HTTPS listener (TLS terminate)"
    cat <<EOF | kapply >/dev/null
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: secure, namespace: $ns}
spec:
  parentRefs: [{name: gw, sectionName: https}]
  hostnames: ["s.$HOSTNAME_SUFFIX"]
  rules: [{backendRefs: [{name: v2, port: 8080}]}]
EOF
    local tr; wait_until 60 2 ext_sh "curl -skf -m 2 -o /dev/null --resolve s.$HOSTNAME_SUFFIX:443:$gip https://s.$HOSTNAME_SUFFIX/"
    tr=$(ext_sh "curl -sk -m 3 --resolve s.$HOSTNAME_SUFFIX:443:$gip https://s.$HOSTNAME_SUFFIX/" | grep -m1 '^Hostname=')
    [[ $tr == Hostname=v2-* ]] && pass G06 "https://s.$HOSTNAME_SUFFIX terminates TLS -> v2" || fail G06 "https://s.$HOSTNAME_SUFFIX terminates TLS -> v2" "${tr:-no answer}"
  else skip G06 "HTTPS listener" "openssl missing"; fi

  step "G07 cross-namespace backend needs a ReferenceGrant"
  cat <<EOF | kapply >/dev/null
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: xns, namespace: $ns}
spec:
  parentRefs: [{name: gw, sectionName: http}]
  hostnames: ["x.$HOSTNAME_SUFFIX"]
  rules: [{backendRefs: [{name: xns, namespace: $be, port: 8080}]}]
EOF
  sleep 5
  local rr; rr=$(jp httproute xns -n "$ns" -o jsonpath='{.status.parents[0].conditions[?(@.type=="ResolvedRefs")].reason}')
  [[ $rr == RefNotPermitted ]] && pass G07 "without ReferenceGrant: ResolvedRefs=False (RefNotPermitted)" || fail G07 "without ReferenceGrant: RefNotPermitted" "reason=$rr"
  local rgv=v1beta1; "$K" api-resources --api-group=gateway.networking.k8s.io -o wide 2>/dev/null | grep -q 'referencegrants.*v1[^b]' && rgv=v1
  cat <<EOF | kapply >/dev/null
apiVersion: gateway.networking.k8s.io/$rgv
kind: ReferenceGrant
metadata: {name: allow-l7, namespace: $be}
spec:
  from: [{group: gateway.networking.k8s.io, kind: HTTPRoute, namespace: $ns}]
  to: [{group: "", kind: Service}]
EOF
  if wait_until 60 2 ext_sh "curl -s -m 2 --resolve x.$HOSTNAME_SUFFIX:80:$gip http://x.$HOSTNAME_SUFFIX/ | grep -q '^Hostname=xns-'"; then
    pass G07 "with ReferenceGrant: route reaches the other namespace"
  else fail G07 "with ReferenceGrant: route reaches the other namespace"; fi
}
