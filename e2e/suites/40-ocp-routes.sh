# shellcheck shell=bash
# 40-ocp-routes: OpenShift Routes through the default IngressController (HAProxy router) with Cilium as CNI: HTTP, edge,
# passthrough and re-encrypt TLS, route options, and the router -> NetworkPolicy interaction that differs from OVN-Kubernetes.

route_yaml() { # route_yaml <ns> <name> <host> <svc> [edge] [extra annotations lines]
  cat <<EOF
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: $2
  namespace: $1
  annotations:
    haproxy.router.openshift.io/balance: roundrobin
    haproxy.router.openshift.io/disable_cookies: "true"
spec:
  host: $3
  to: {kind: Service, name: $4}
  port: {targetPort: http}
$( [[ ${5:-} == edge ]] && printf '  tls: {termination: edge, insecureEdgeTerminationPolicy: Redirect}\n' )
EOF
}

# rt <ns> <name> <host> <spec lines, indented 2> [annotation lines, indented 4]: any other kind of Route
rt() {
  cat <<EOF | kapply >/dev/null
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: $2
  namespace: $1
${5:+  annotations:
$5}
spec:
  host: $3
$4
EOF
}
pem() { sed 's/^/      /' "$1"; }   # a PEM file as a YAML block under tls:

# rcurl <host> <http|https> [path] [curl args]: request through the router; prints the body. rcode: prints the status code.
rcurl() { ext_sh "curl -s -m $EXT_MAX_TIME ${4:-} ${RIP:+--resolve $1:80:$RIP --resolve $1:443:$RIP} $2://$1${3:-/}"; }
rcode() { rcurl "$1" "$2" "${3:-/}" "-o /dev/null -w '%{http_code}' ${4:-}"; }
# refused <host>: the router closed the connection without an answer (curl exit code 52 or 56); a timeout (28) doesn't count
refused() { CODE=$(ext_sh "curl -s -m $EXT_MAX_TIME -o /dev/null ${RIP:+--resolve $1:80:$RIP} http://$1/; echo \$?"); [[ $CODE == 52 || $CODE == 56 ]]; }
# is_code <code> <rcode args...>, for wait_until; the last code seen is in CODE
is_code() { local want=$1; shift; CODE=$(rcode "$@"); [[ $CODE == "$want" ]]; }
# with_ca <pem file> <host> <curl args>: https request that must verify against this certificate only; prints "<code> <pod>"
with_ca() {
  ext_sh "f=\$(mktemp); echo '$(cat "$1")' > \$f; curl -s -m $EXT_MAX_TIME --cacert \$f ${3:-} ${RIP:+--resolve $2:443:$RIP} -w '\nCODE=%{http_code}' https://$2/ | awk -F= '/^Hostname=/ {h=\$2} /^CODE=/ {c=\$2} END {print c, h}'; rm -f \$f"
}
ca_ok() { CODE=$(with_ca "$@"); [[ $CODE == 200\ * ]]; }
pods_hit() { grep '^Hostname=' "$1" | sort -u | wc -l | tr -d ' '; }

# R06-R14: TLS terminations and route options. Runs before the NetworkPolicy checks, which close the namespace.
route_options() {
  local ns=$1 a="$RUN_DIR/artifacts" d=$APPS_DOMAIN h tmp
  local web='  to: {kind: Service, name: web}
  port: {targetPort: http}'
  echo_deploy "$ns" alt 1 | kapply >/dev/null; svc "$ns" alt alt | kapply >/dev/null
  wait_ready "$ns" deploy/alt 180 || { fail R06 "second backend Ready" "alt not Ready after 180s"; return; }

  step "R06 edge: what happens to plain HTTP (Redirect / Allow / None)"
  h="secure-$ns.$d"
  if is_code 302 "$h" http && [[ $(rcurl "$h" http / "-o /dev/null -w '%{redirect_url}'") == "https://$h/" ]]; then pass R06 "edge with Redirect: http goes to https" "302"
  else fail R06 "edge with Redirect: http goes to https" "http $CODE"; fi
  h="allow-$ns.$d"; rt "$ns" allow "$h" "$web
  tls: {termination: edge, insecureEdgeTerminationPolicy: Allow}"
  if wait_until 60 2 is_code 200 "$h" https / -k && wait_until 10 2 is_code 200 "$h" http; then pass R06 "edge with Allow: http and https both answer"
  else fail R06 "edge with Allow: http and https both answer" "https $(rcode "$h" https / -k), http $(rcode "$h" http)"; fi
  h="none-$ns.$d"; rt "$ns" none "$h" "$web
  tls: {termination: edge, insecureEdgeTerminationPolicy: None}"
  if wait_until 60 2 is_code 200 "$h" https / -k && is_code 503 "$h" http; then pass R06 "edge with None: https answers, http does not" "http 503"
  else fail R06 "edge with None: https answers, http does not" "https $(rcode "$h" https / -k), http $(rcode "$h" http)"; fi

  if command -v openssl >/dev/null; then
    tmp=$(mktemp -d); mkdir "$tmp/edge" "$tmp/pod"
    step "R07 edge with the route's own certificate"
    h="owncert-$ns.$d"; gen_cert "$tmp/edge" "$h"
    rt "$ns" owncert "$h" "$web
  tls:
    termination: edge
    certificate: |
$(pem "$tmp/edge/tls.crt")
    key: |
$(pem "$tmp/edge/tls.key")"
    if wait_until 60 2 ca_ok "$tmp/edge/tls.crt" "$h"; then pass R07 "edge with its own certificate: the router serves that certificate" "$CODE"
    else fail R07 "edge with its own certificate: the router serves that certificate" "${CODE:-no answer} (000 = certificate not accepted or no connection)"; fi

    # an echo server that speaks TLS on 8443 with its own certificate
    local hp="pass-$ns.$d"; gen_cert "$tmp/pod" "tls.$ns.svc" "$hp"; tls_secret "$ns" pod-tls "$tmp/pod"
    echo_deploy "$ns" tls 2 | awk '
      /ports:/ && !done {print "        args: [--port=8080, --port=8443, --tls=8443, --crt=/tls/tls.crt, --key=/tls/tls.key]"
                         print "        volumeMounts: [{name: tls, mountPath: /tls}]"; done=1}
      /^      containers:/ {print "      volumes: [{name: tls, secret: {secretName: pod-tls}}]"} {print}' | kapply >/dev/null
    svc "$ns" tls tls | sed 's/^  ports:/  ports:\n  - {name: https, port: 8443, targetPort: 8443, protocol: TCP}/' | kapply >/dev/null
    if wait_ready "$ns" deploy/tls 180; then
      step "R08 passthrough: TLS goes through the router to the pod"
      rt "$ns" pass "$hp" "  to: {kind: Service, name: tls}
  port: {targetPort: https}
  tls: {termination: passthrough}"
      if wait_until 60 2 ca_ok "$tmp/pod/tls.crt" "$hp"; then pass R08 "passthrough: the client gets the pod's own certificate" "$CODE"
      else fail R08 "passthrough: the client gets the pod's own certificate" "${CODE:-no answer} (000 = certificate not accepted or no connection)"; fi

      step "R09 re-encrypt: TLS to the router, and a new TLS connection to the pod"
      h="reenc-$ns.$d"; rt "$ns" reenc "$h" "  to: {kind: Service, name: tls}
  port: {targetPort: https}
  tls:
    termination: reencrypt
    destinationCACertificate: |
$(pem "$tmp/pod/tls.crt")"
      if wait_until 60 2 is_code 200 "$h" https / -k; then pass R09 "re-encrypt: answers over TLS on both sides" "after $(ms2s "$WAITED_MS")s"
      else fail R09 "re-encrypt: answers over TLS on both sides" "http $CODE after 60s"; fi
      h="reencbad-$ns.$d"; mkdir "$tmp/other"; gen_cert "$tmp/other" "tls.$ns.svc"
      rt "$ns" reencbad "$h" "  to: {kind: Service, name: tls}
  port: {targetPort: https}
  tls:
    termination: reencrypt
    destinationCACertificate: |
$(pem "$tmp/other/tls.crt")"
      sleep 10   # an unknown route also answers 503: by now the good route above has been served for a while, so this one is loaded
      if is_code 503 "$h" https / -k; then pass R09 "re-encrypt: a pod certificate the route doesn't trust is refused" "503"
      else fail R09 "re-encrypt: a pod certificate the route doesn't trust is refused" "http $CODE"; fi
    else fail R08 "TLS backend Ready" "tls not Ready after 180s"; fi
    rm -rf "$tmp"
  else skip R07 "routes with certificates (R07, R08, R09)" "openssl missing"; fi

  step "R10 two paths of one host go to two Services"
  h="path-$ns.$d"; rt "$ns" path-root "$h" "$web"
  rt "$ns" path-alt "$h" "  path: /alt
  to: {kind: Service, name: alt}
  port: {targetPort: http}"
  on_alt() { rcurl "$h" http /alt | grep -q '^Hostname=alt-'; }
  if wait_until 60 2 on_alt && wait_until 30 2 is_code 200 "$h" http && rcurl "$h" http / | grep -q '^Hostname=web-'; then pass R10 "path routing: / and /alt reach different Services"
  else fail R10 "path routing: / and /alt reach different Services" "/ -> $(rcurl "$h" http / | grep -m1 '^Hostname=') /alt -> $(rcurl "$h" http /alt | grep -m1 '^Hostname=')"; fi

  step "R11 80/20 split between two Services"
  h="split-$ns.$d"; rt "$ns" split "$h" '  to: {kind: Service, name: web, weight: 80}
  alternateBackends: [{kind: Service, name: alt, weight: 20}]
  port: {targetPort: http}' '    haproxy.router.openshift.io/balance: roundrobin
    haproxy.router.openshift.io/disable_cookies: "true"'
  wait_until 60 2 is_code 200 "$h" http
  ext_hits "http://$h/" 100 "${RIP:+--resolve $h:80:$RIP}" > "$a/routes-split.txt"
  local nw na; nw=$(grep -c '^Hostname=web-' "$a/routes-split.txt" || true); na=$(grep -c '^Hostname=alt-' "$a/routes-split.txt" || true)
  if (( nw + na == 100 && na >= 10 && na <= 30 )); then pass R11 "weighted split 80/20" "web=$nw alt=$na of 100"
  else fail R11 "weighted split 80/20" "web=$nw alt=$na of 100 (expected alt 10-30, no errors)"; fi

  step "R12 sticky sessions: the router's cookie keeps a client on one pod"
  h="sticky-$ns.$d"; rt "$ns" sticky "$h" "$web" '    haproxy.router.openshift.io/balance: roundrobin'
  wait_until 60 2 is_code 200 "$h" http
  local args="${RIP:+--resolve $h:80:$RIP}" free kept
  ext_hits "http://$h/" 20 "$args" > "$a/routes-nocookie.txt"
  ext_sh "j=\$(mktemp); curl -s -m $EXT_MAX_TIME -c \$j -o /dev/null $args http://$h/; i=0; while [ \$i -lt 20 ]; do i=\$((i+1)); r=\$(curl -s -m $EXT_MAX_TIME -b \$j $args http://$h/ | grep -m1 '^Hostname='); echo \${r:-ERR}; done; rm -f \$j" > "$a/routes-cookie.txt"
  free=$(pods_hit "$a/routes-nocookie.txt"); kept=$(pods_hit "$a/routes-cookie.txt")
  if (( kept == 1 && free > 1 )) && ! grep -q ERR "$a/routes-cookie.txt"; then pass R12 "sticky sessions" "with the cookie 1 pod, without it $free pods"
  else fail R12 "sticky sessions" "with the cookie $kept pods, without it $free pods, errors=$(grep -c ERR "$a/routes-cookie.txt")"; fi

  step "R13 IP allow-list"
  h="acl-$ns.$d"; rt "$ns" acl "$h" "$web" '    haproxy.router.openshift.io/ip_allowlist: 0.0.0.0/0'
  if wait_until 60 2 is_code 200 "$h" http; then
    # 192.0.2.0/24 is reserved for documentation: no client has such an address
    "$K" -n "$ns" annotate route acl haproxy.router.openshift.io/ip_allowlist=192.0.2.1 --overwrite >/dev/null
    if wait_until 60 2 refused "$h"; then pass R13 "IP allow-list: a client that is not on the list is refused" "connection closed"
    else fail R13 "IP allow-list: a client that is not on the list is refused" "not refused after 60s: http $(rcode "$h" http), curl exit code $CODE"; fi
  else fail R13 "IP allow-list: a client on the list gets in" "http $CODE"; fi

  local xff; xff=$(rcurl "allow-$ns.$d" http / | grep -i -m1 -E '^(RequestHeader=)?X-Forwarded-For')
  info R14 "client address the pod sees" "${xff:-no X-Forwarded-For header} (the TCP connection itself comes from the router)"
}

suite_main() {
  [[ $IS_OCP == 1 ]] || { skip R00 "OpenShift Routes" "not an OpenShift cluster"; return; }
  [[ -n $APPS_DOMAIN ]] || { fail R00 "apps domain discovered" "ingresses.config/cluster has no spec.domain"; return; }
  local ns; ns=$(ns_name routes)
  cleanup_on_exit "$ns"
  ns_create "$ns"
  local rep=3 host="web-$ns.$APPS_DOMAIN" shost="secure-$ns.$APPS_DOMAIN"
  echo_deploy "$ns" web "$rep" | kapply >/dev/null
  svc "$ns" web web | kapply >/dev/null
  route_yaml "$ns" web "$host" web | kapply >/dev/null
  route_yaml "$ns" secure "$shost" web edge | kapply >/dev/null
  wait_ready "$ns" deploy/web 180

  # how the client reaches the router: ROUTER_IP > DNS > a router node
  local rip=$ROUTER_IP how
  if [[ -n $rip ]]; then how="ROUTER_IP"
  elif ext_sh "getent hosts $host" >/dev/null 2>&1; then how="DNS"
  else rip=$("$K" -n openshift-ingress get pods -l ingresscontroller.operator.openshift.io/deployment-ingresscontroller=default -o jsonpath='{.items[0].status.hostIP}' 2>/dev/null); how="router pod hostIP"; fi
  RIP=$rip
  local res="" sres=""; [[ -n $rip ]] && { res="--resolve $host:80:$rip"; sres="--resolve $shost:443:$rip"; }
  info R00 "router access" "$how ${rip:-}"

  step "R01 plain HTTP route"
  wait_until 60 2 ext_sh "curl -sf -m 3 -o /dev/null $res http://$host/" \
    && pass R01 "http://$host answers" || { fail R01 "http://$host answers" "router reachable from the client? *.apps DNS / LB?"; return; }

  step "R02 edge-TLS route"
  # The router can serve a new edge route a few seconds after a plain one created at the same time (OpenShift 5.0.6:
  # HTTP after 2 s, edge after 5 s, 503 in between), so wait for it the way R01 waits; it must still answer 200.
  local c
  # shellcheck disable=SC2329  # called through wait_until
  edge_200() { c=$(ext_sh "curl -sk -m 3 -o /dev/null -w '%{http_code}' $sres https://$shost/"); [[ $c == 200 ]]; }
  if wait_until 60 2 edge_200; then pass R02 "https://$shost (edge) answers" "after $(ms2s "$WAITED_MS")s"
  else fail R02 "https://$shost (edge) answers" "http $c after 60s"; fi

  step "R03 router balances over all backends"
  local f="$RUN_DIR/artifacts/routes-dist.txt"
  ext_hits "http://$host/" 90 "$res" > "$f"
  dist_check R03 "route roundrobin over $rep backends" "$f" "$rep" 60

  route_options "$ns"

  # R04/R05 ask from a pod, with a fixed 3 s limit. When a policy blocks the router from a pod, HAProxy waits 5 s and then
  # tries another pod: a client that waits longer gets its answer and never sees the problem.
  router_hits() { hits "$ns" client "http://$host/" "$1" "$res" > "$f"; grep -c '^Hostname=' "$f"; }
  local ok; client_pod "$ns" client | kapply >/dev/null; wait_ready "$ns" client 120
  ok=$(router_hits 10)
  (( ok == 10 )) || { fail R04 "a pod reaches the route before any policy" "$ok/10"; return; }

  step "R04 default-deny + the OpenShift-documented 'allow from router' policy"
  cat <<EOF | kapply >/dev/null
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny, namespace: $ns}
spec: {podSelector: {}, policyTypes: [Ingress]}
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-from-openshift-ingress, namespace: $ns}
spec:
  podSelector: {}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector: {matchLabels: {policy-group.network.openshift.io/ingress: ""}}
    - namespaceSelector: {matchLabels: {network.openshift.io/policy-group: ingress}}
EOF
  sleep 5
  ok=$(router_hits 30)
  if (( ok == 30 )); then pass R04 "router reaches pods with the OpenShift allow-from-ingress policy" "30/30"
  elif need_cilium; then
    warn R04 "router reaches pods with the OpenShift allow-from-ingress policy" "$ok/30 — expected with Cilium: the router uses hostNetwork, so Cilium sees identity host/remote-node, not namespace openshift-ingress; use the CiliumNetworkPolicy from R05"
  else fail R04 "router reaches pods with the OpenShift allow-from-ingress policy" "$ok/30"; fi

  if need_cilium; then
    step "R05 CiliumNetworkPolicy fromEntities host+remote-node (works for a hostNetwork router)"
    cat <<EOF | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: allow-from-router, namespace: $ns, labels: {$E2E_LABEL: "true"}}
spec:
  endpointSelector: {}
  ingress:
  - fromEntities: [host, remote-node]
    toPorts: [{ports: [{port: "8080", protocol: TCP}]}]
EOF
    sleep 5
    ok=$(router_hits 30)
    (( ok == 30 )) && pass R05 "router reaches pods with fromEntities [host, remote-node]" "30/30" || fail R05 "router reaches pods with fromEntities [host, remote-node]" "$ok/30"
  fi
}
