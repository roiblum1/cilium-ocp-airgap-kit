# shellcheck shell=bash
# 40-ocp-routes: OpenShift Routes through the default IngressController (HAProxy router) with Cilium as CNI,
# including the router -> NetworkPolicy interaction that differs from OVN-Kubernetes.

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
  ext_hits "http://$host/" 30 "$res" > "$f"
  local ok; ok=$(grep -c '^Hostname=' "$f")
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
    ext_hits "http://$host/" 30 "$res" > "$f"
    ok=$(grep -c '^Hostname=' "$f")
    (( ok == 30 )) && pass R05 "router reaches pods with fromEntities [host, remote-node]" "30/30" || fail R05 "router reaches pods with fromEntities [host, remote-node]" "$ok/30"
  fi
}
