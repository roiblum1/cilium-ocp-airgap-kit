# shellcheck shell=bash
# Shared helpers for the e2e suites. Sourced by e2e/run.sh; do not run directly.
# Needs: bash >= 4.4, oc or kubectl, python3, curl. No jq/yq/envsubst.

E2E_DIR=${E2E_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
REPO_DIR=$(cd "$E2E_DIR/.." && pwd)
HELPERS="$E2E_DIR/lib/helpers.py"
E2E_LABEL="e2e.cilium.io/managed"

# ------------------------------------------------------------------ output
if [[ -t 1 ]]; then C_R=$'\e[31m' C_G=$'\e[32m' C_Y=$'\e[33m' C_B=$'\e[36m' C_0=$'\e[0m'; else C_R='' C_G='' C_Y='' C_B='' C_0=''; fi
ts()   { date '+%H:%M:%S'; }
log()  { printf '%s %s\n' "$(ts)" "$*"; }
step() { printf '\n%s %s== %s ==%s\n' "$(ts)" "$C_B" "$*" "$C_0"; }
die()  { printf '%s %sFATAL%s %s\n' "$(ts)" "$C_R" "$C_0" "$*" >&2; exit 2; }

# ------------------------------------------------------------------ config
load_config() {
  local cfg=${E2E_CONFIG:-$E2E_DIR/config.env}
  [[ -f $cfg ]] || die "missing $cfg — run: cp e2e/config.env.example e2e/config.env and fill it in"
  set -a; # shellcheck disable=SC1090
  source "$cfg"; set +a
  : "${REGISTRY:=}" "${CILIUM_NS:=cilium}" "${E2E_PREFIX:=cil-e2e}"
  : "${CHURN_PODS_PER_NODE:=20}" "${CHURN_CYCLES:=3}" "${JOB_PODS:=60}" "${JOB_PARALLELISM:=20}"
  : "${STS_REPLICAS:=5}" "${STS_STORAGE_CLASS:=}" "${DENSITY_PODS_PER_NODE:=0}" "${SVC_COUNT:=100}"
  : "${LB_REQUESTS:=300}" "${LOAD_SECONDS:=40}" "${EXT_SH:=bash -c}" "${EXT_MAX_TIME:=3}"
  : "${L2_POOL_START:=}" "${L2_POOL_STOP:=}" "${L2_NODES:=}" "${L2_INTERFACES:=}"
  : "${BGP_NODES:=}" "${BGP_LOCAL_ASN:=65010}" "${BGP_PEERS:=}" "${BGP_POOL_CIDR:=}" "${BGP_PASSWORD:=}"
  : "${BGP_HOLD_TIME:=9}" "${BGP_KEEPALIVE:=3}" "${BGP_PEER_SHOW:=}"
  : "${INGRESS_CLASS:=cilium}" "${GATEWAY_CLASS:=}" "${GATEWAY_LB_LABEL:=lb.cilium.io/mode=l2}" "${HOSTNAME_SUFFIX:=e2e.lab.test}"
  : "${ROUTER_IP:=}" "${EXT_TARGET_FQDN:=}" "${EXT_TARGET_PORT:=443}"
  : "${RUN_CONNECTIVITY_TEST:=1}" "${CT_EXTERNAL_TARGET:=}" "${CT_EXTERNAL_IP:=}" "${CT_EXTERNAL_OTHER_IP:=}" "${CT_EXTERNAL_CIDR:=}"
  : "${ALLOW_DISRUPTIVE:=0}" "${KEEP_NS:=0}" "${PROM_EXEC:=}"
  : "${CONFORMANCE_SUITE:=openshift/network/third-party}" "${CONFORMANCE_IMAGE:=}" "${CONFORMANCE_IMAGE_REPO:=}" "${CONFORMANCE_TIMEOUT:=10800}" "${CONFORMANCE_ARGS:=}"
  : "${CONNTRACK_PODS_PER_NODE:=25}" "${CONNTRACK_CONNS_PER_POD:=20}" "${CONNTRACK_HOLD_SECONDS:=120}" "${CAPTURE_IMAGE:=}"
  : "${REFILL_PODS_PER_NODE:=500}" "${REFILL_NODES:=}" "${REFILL_TIMEOUT:=1200}"
  : "${DISRUPT_NODE:=}" "${DISRUPT_REBOOT:=0}" "${DISRUPT_REBOOT_TIMEOUT:=1800}" "${DISRUPT_WATCH_MINUTES:=0}" "${DISRUPT_LOAD_SECONDS:=90}" "${DISRUPT_DRAIN_LOAD_SECONDS:=240}"
  if [[ -z ${KUBECTL:-} ]]; then KUBECTL=$(command -v oc || command -v kubectl || true); fi
  [[ -n $KUBECTL ]] || die "neither oc nor kubectl found in PATH"
  K=$KUBECTL
  # cilium / hubble / helm CLIs: PATH first, then the kit's packages/ (after packages/unpack.sh)
  PKG=${PKG:-$REPO_DIR/packages}
  CILIUM_CLI=${CILIUM_CLI:-$(command -v cilium || { [[ -x $PKG/cilium ]] && echo "$PKG/cilium"; } || true)}
  HUBBLE_CLI=${HUBBLE_CLI:-$(command -v hubble || { [[ -x $PKG/hubble ]] && echo "$PKG/hubble"; } || true)}
  export K KUBECTL CILIUM_CLI HUBBLE_CLI PKG
}

# ------------------------------------------------------------------ results
init_run() {
  RUN_ID=${RUN_ID:-$(date +%Y%m%d-%H%M%S)}
  RUN_DIR=$E2E_DIR/results/$RUN_ID
  mkdir -p "$RUN_DIR/logs" "$RUN_DIR/artifacts"
  RESULTS=$RUN_DIR/results.tsv
  METRICS=$RUN_DIR/metrics.tsv
  [[ -f $RESULTS ]] || printf 'suite\tid\tstatus\ttitle\tdetail\n' > "$RESULTS"
  [[ -f $METRICS ]] || printf 'suite\tid\tmetric\tvalue\tunit\n' > "$METRICS"
  export RUN_ID RUN_DIR RESULTS METRICS
}

# record <ID> <PASS|FAIL|WARN|SKIP|INFO> <title> [detail]
record() {
  local id=$1 st=$2 title=$3 detail=${4:-} c
  detail=${detail//$'\t'/ }; detail=${detail//$'\n'/ | }
  printf '%s\t%s\t%s\t%s\t%s\n' "${SUITE:-?}" "$id" "$st" "$title" "$detail" >> "$RESULTS"
  case $st in PASS) c=$C_G;; FAIL) c=$C_R;; WARN) c=$C_Y;; *) c=$C_B;; esac
  printf '%s %s%-4s%s %-8s %s%s\n' "$(ts)" "$c" "$st" "$C_0" "$id" "$title" "${detail:+ — $detail}"
}
pass() { record "$1" PASS "$2" "${3:-}"; }
fail() { record "$1" FAIL "$2" "${3:-}"; }
warn() { record "$1" WARN "$2" "${3:-}"; }
skip() { record "$1" SKIP "$2" "${3:-}"; }
info() { record "$1" INFO "$2" "${3:-}"; }

# metric <ID> <name> <value> [unit]
metric() {
  printf '%s\t%s\t%s\t%s\t%s\n' "${SUITE:-?}" "$1" "$2" "$3" "${4:-}" >> "$METRICS"
  printf '%s      %-8s %s = %s %s\n' "$(ts)" "$1" "$2" "$3" "${4:-}"
}

# check <ID> <title> <cmd...>   PASS if cmd exits 0; output goes to the suite log
check() {
  local id=$1 title=$2 out rc; shift 2
  out=$("$@" 2>&1); rc=$?
  if (( rc == 0 )); then pass "$id" "$title"; else fail "$id" "$title" "rc=$rc $(tail -c 400 <<<"$out")"; fi
  [[ -n $out ]] && printf '%s\n' "$out" | sed 's/^/    | /' | tail -n 20
  return $rc
}

# ------------------------------------------------------------------ timing
now_ms() { local t=${EPOCHREALTIME/[.,]/}; echo $(( t / 1000 )); }
# wait_until <timeout_s> <interval_s> <cmd...>; sets WAITED_MS
wait_until() {
  local timeout=$1 interval=$2 start; shift 2
  start=$(now_ms)
  while :; do
    if "$@" >/dev/null 2>&1; then WAITED_MS=$(( $(now_ms) - start )); return 0; fi
    if (( $(now_ms) - start >= timeout * 1000 )); then WAITED_MS=$(( $(now_ms) - start )); return 1; fi
    sleep "$interval"
  done
}
ms2s() { python3 -c "print(f'{$1/1000:.2f}')"; }

# ------------------------------------------------------------------ kube helpers
k()     { "$K" "$@"; }
kq()    { "$K" "$@" >/dev/null 2>&1; }
kapply(){ "$K" apply -f - "$@"; }
kexec() { local ns=$1 pod=$2; shift 2; "$K" -n "$ns" exec "$pod" -- "$@"; }
jp()    { "$K" get "$@"; }   # jp <args...> -o jsonpath=...

ns_name() { echo "${E2E_PREFIX}-$1"; }

# ns_create <name> [extra labels as k=v ...]
ns_create() {
  local ns=$1 l s; shift
  # a namespace from a previous run may still be terminating: wait for it to go away first
  s=$SECONDS
  while [[ $("$K" get ns "$ns" -o jsonpath='{.status.phase}' 2>/dev/null) == Terminating ]]; do
    (( SECONDS - s > 600 )) && die "namespace $ns stuck in Terminating for 10 min (check finalizers: $K get ns $ns -o yaml)"
    (( (SECONDS - s) % 30 == 0 )) && log "waiting for old namespace $ns to finish terminating"
    sleep 2
  done
  { printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: %s\n  labels:\n    %s: "true"\n    e2e.cilium.io/run: "%s"\n' "$ns" "$E2E_LABEL" "$RUN_ID"
    for l in "$@"; do printf '    %s: "%s"\n' "${l%%=*}" "${l#*=}"; done; } | kapply >/dev/null
  wait_until 30 1 "$K" get sa default -n "$ns"
}
ns_delete() { "$K" delete ns "$@" --ignore-not-found --wait=false >/dev/null 2>&1; }
ns_delete_wait() { "$K" delete ns "$@" --ignore-not-found --timeout=300s >/dev/null 2>&1; }

# Delete the suite's namespaces on exit unless KEEP_NS=1. Usage: cleanup_on_exit ns1 ns2 ...
cleanup_on_exit() {
  CLEANUP_NS+=("$@")
  # shellcheck disable=SC2154
  trap '[[ $KEEP_NS == 1 ]] && log "KEEP_NS=1: keeping ${CLEANUP_NS[*]}" || { log "cleanup: ${CLEANUP_NS[*]}"; ns_delete "${CLEANUP_NS[@]}"; }' EXIT
}
CLEANUP_NS=()

# Container securityContext that passes OpenShift restricted-v2 and upstream "restricted" PSA.
# secctx <indent>
secctx() {
  local p; p=$(printf '%*s' "$1" '')
  printf '%ssecurityContext:\n%s  allowPrivilegeEscalation: false\n%s  capabilities: {drop: [ALL]}\n%s  runAsNonRoot: true\n' "$p" "$p" "$p" "$p"
  [[ ${IS_OCP:-0} == 1 ]] || printf '%s  runAsUser: 65534\n' "$p"
  printf '%s  seccompProfile: {type: RuntimeDefault}\n' "$p"
}

# ------------------------------------------------------------------ images
declare -A UPSTREAM_IMG=(
  [echo]=gcr.io/k8s-staging-gateway-api/echo-advanced:v20251204-v1.4.1
  [curl]=quay.io/cilium/alpine-curl:v1.10.0
  [busybox]=docker.io/library/busybox:1.38.0
  [netperf]=quay.io/cilium/network-perf:3.22-1793546159-db4fb5f   # cilium-cli v0.20.3 default (mirror/imageset-cilium.yaml)
  [frr]=quay.io/frrouting/frr:10.7.1
)
# Isovalent cilium-cli v0.20.3-cee.2 defaults to another network-perf build; isovalent/mirror/ mirrors that one
NETPERF_IMG_CEE=quay.io/cilium/network-perf:3.22-1794819128-b4d02ac
# img <echo|curl|busybox|netperf|frr>
img() {
  local n=$1 ov up; ov="IMG_${n^^}"; up=${UPSTREAM_IMG[$n]}
  [[ $n == netperf && ${CILIUM_VERSION:-} == *-cee* ]] && up=$NETPERF_IMG_CEE
  if [[ -n ${!ov:-} ]]; then echo "${!ov}"
  elif [[ -n $REGISTRY ]]; then echo "${REGISTRY%/}/${up#*/}"
  else echo "$up"; fi
}

# ------------------------------------------------------------------ discovery
# Fills IS_OCP, HAS_CILIUM, CILIUM_VERSION, CFG_* (cilium-config), SCHED_NODES, DNS_*, APPS_DOMAIN, SVC_CIDR, POD_CIDR
discover() {
  local f=$RUN_DIR/discovered.env
  if [[ -f $f && -z ${REDISCOVER:-} ]]; then # shellcheck disable=SC1090
    source "$f"; return 0; fi
  {
    if "$K" api-resources --api-group=route.openshift.io -o name 2>/dev/null | grep -q '^routes'; then echo "IS_OCP=1"; else echo "IS_OCP=0"; fi
    if kq get ds cilium -n "$CILIUM_NS"; then
      echo "HAS_CILIUM=1"
      echo "CILIUM_VERSION=$("$K" -n "$CILIUM_NS" get ds cilium -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/@.*//; s/.*://')"
      "$K" -n "$CILIUM_NS" get cm cilium-config -o json | python3 "$HELPERS" cilium-config
    else
      echo "HAS_CILIUM=0"
    fi
    "$K" get nodes -o json | python3 "$HELPERS" nodes
    if kq get svc dns-default -n openshift-dns; then
      echo "DNS_NS=openshift-dns"; echo "DNS_SVC=dns-default"; echo "DNS_POD_PORTS='53 5353'"
    else
      echo "DNS_NS=kube-system"; echo "DNS_SVC=kube-dns"; echo "DNS_POD_PORTS='53'"
    fi
    echo "APPS_DOMAIN=$("$K" get ingresses.config.openshift.io cluster -o jsonpath='{.spec.domain}' 2>/dev/null)"
    echo "SVC_CIDR=$("$K" get network.config.openshift.io cluster -o jsonpath='{.spec.serviceNetwork[0]}' 2>/dev/null)"
    echo "K8S_SERVER=$("$K" version -o json 2>/dev/null | python3 -c 'import json,sys; v=json.load(sys.stdin).get("serverVersion",{}); print(v.get("gitVersion",""))' 2>/dev/null)"
  } > "$f.tmp" && mv "$f.tmp" "$f"
  # shellcheck disable=SC1090
  source "$f"
}

need_cilium() { [[ ${HAS_CILIUM:-0} == 1 ]]; }
cfg_on() { local v="CFG_${1//-/_}"; [[ ${!v:-} == true ]]; }

# cilium agent pod on <node>
cilium_pod_on() { "$K" -n "$CILIUM_NS" get pods -l k8s-app=cilium --field-selector "spec.nodeName=$1" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null; }
cdbg() { local node=$1; shift; "$K" -n "$CILIUM_NS" exec "$(cilium_pod_on "$node")" -c cilium-agent -- cilium-dbg "$@"; }

agent_ready_on() { local p; p=$(cilium_pod_on "$1"); [[ -n $p && $p != "$2" ]] && pod_is_ready "$CILIUM_NS" "$p"; }
# node the disruptive suites drain: DISRUPT_NODE, else the first worker that is not also a control-plane node
disrupt_target() {
  local n
  if [[ -n $DISRUPT_NODE ]]; then echo "$DISRUPT_NODE"; return; fi
  for n in $WORKER_NODES; do [[ " $CP_NODES " == *" $n "* ]] || { echo "$n"; return; }; done
}

# Sum of restarts of all Cilium pods (agent, operator, envoy)
cilium_restarts() {
  "$K" -n "$CILIUM_NS" get pods -o jsonpath='{range .items[*]}{range .status.containerStatuses[*]}{.restartCount}{"\n"}{end}{end}' 2>/dev/null | awk '{s+=$1} END {print s+0}'
}

# restart_counts <ns> [selector]: "pod/container count" per container. restarted <before> <after>: the containers that
# restarted between two such lists. (A sum would be fooled by pods that a drain moves: their count starts at 0 again.)
restart_counts() {
  "$K" -n "$1" get pods ${2:+-l "$2"} -o json 2>/dev/null | python3 -c '
import json, sys
for p in json.load(sys.stdin)["items"]:
    for c in p["status"].get("containerStatuses", []): print(p["metadata"]["name"] + "/" + c["name"], c["restartCount"])'
}
restarted() { awk 'NR == FNR {b[$1] = $2; next} $2 > b[$1] + 0 {printf "%s (%d times) ", $1, $2 - b[$1]}' <(printf '%s\n' "$1") <(printf '%s\n' "$2"); }

# Count of agent log lines at level=error since <duration> across all agents (e.g. cilium_errors_since 10m)
cilium_errors_since() {
  local p n=0 c
  for p in $("$K" -n "$CILIUM_NS" get pods -l k8s-app=cilium -o name); do
    c=$("$K" -n "$CILIUM_NS" logs "$p" -c cilium-agent --since="$1" 2>/dev/null | grep -c 'level=error' || true)
    n=$(( n + c ))
  done
  echo "$n"
}

# ------------------------------------------------------------------ workloads (YAML generators)
# echo_deploy <ns> <name> <replicas> [extra pod label k=v] — echo server (HTTP 8080, gRPC 7070, TCP 9090)
echo_deploy() {
  local ns=$1 name=$2 rep=$3 extra=${4:-} lab=""
  [[ -n $extra ]] && lab=", ${extra%%=*}: '${extra#*=}'"
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $name, namespace: $ns}
spec:
  replicas: $rep
  selector: {matchLabels: {app: $name}}
  template:
    metadata:
      labels: {app: $name$lab}
    spec:
      terminationGracePeriodSeconds: 20
      topologySpreadConstraints:
      - {maxSkew: 1, topologyKey: kubernetes.io/hostname, whenUnsatisfiable: ScheduleAnyway, labelSelector: {matchLabels: {app: $name}}}
      containers:
      - name: echo
        image: $(img echo)
        ports: [{containerPort: 8080, name: http}, {containerPort: 7070, name: grpc}, {containerPort: 9090, name: tcp}]
        readinessProbe: {httpGet: {path: /, port: 8080}, periodSeconds: 2, failureThreshold: 1}
        lifecycle: {preStop: {exec: {command: [sh, -c, "sleep 5"]}}}
$(secctx 8)
EOF
}

# svc <ns> <name> <selector-app> [type] [extra spec lines (yaml, 2-space indented under spec)]
svc() {
  local ns=$1 name=$2 app=$3 type=${4:-ClusterIP} extra=${5:-}
  cat <<EOF
apiVersion: v1
kind: Service
metadata: {name: $name, namespace: $ns}
spec:
  type: $type
  selector: {app: $app}
  ports:
  - {name: http, port: 8080, targetPort: 8080, protocol: TCP}
  - {name: tcp, port: 9090, targetPort: 9090, protocol: TCP}
$extra
EOF
}

# client_ds <ns> <name> — one curl client per schedulable node
client_ds() {
  local ns=$1 name=${2:-client}
  cat <<EOF
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: $name, namespace: $ns}
spec:
  selector: {matchLabels: {app: $name}}
  template:
    metadata: {labels: {app: $name, role: client}}
    spec:
      terminationGracePeriodSeconds: 1
      containers:
      - name: curl
        image: $(img curl)
        command: [sh, -c, "trap 'exit 0' TERM; while true; do sleep 3600 & wait; done"]
$(secctx 8)
EOF
}

# client_pod <ns> <name> [node] [extra labels k=v]
client_pod() {
  local ns=$1 name=$2 node=${3:-} extra=${4:-} lab=""
  [[ -n $extra ]] && lab=", ${extra%%=*}: '${extra#*=}'"
  cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $name
  namespace: $ns
  labels: {app: $name, role: client$lab}
spec:
  terminationGracePeriodSeconds: 1
  ${node:+nodeName: $node}
  containers:
  - name: curl
    image: $(img curl)
    command: [sh, -c, "trap 'exit 0' TERM; while true; do sleep 3600 & wait; done"]
$(secctx 4)
EOF
}

wait_ready() { # wait_ready <ns> <kind/name|pod name|-l selector> [timeout]
  local ns=$1 what=$2 t=${3:-180}
  if [[ $what == deploy/* || $what == ds/* || $what == sts/* || $what == statefulset/* || $what == deployment/* || $what == daemonset/* ]]; then
    "$K" -n "$ns" rollout status "$what" --timeout="${t}s" >/dev/null 2>&1
  else
    "$K" -n "$ns" wait --for=condition=Ready "pod/$what" --timeout="${t}s" >/dev/null 2>&1
  fi
}

# pod_is_ready <ns> <pod> — one GET, no watch (kubectl wait --timeout=<short> fails on high-latency API connections)
pod_is_ready() { [[ $("$K" -n "$1" get pod "$2" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) == True ]]; }

# pods_of <ns> <app> → names (one per line); pods_on_nodes <ns> <app> → "name node ip"
pods_of() { "$K" -n "$1" get pods -l "app=$2" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'; }
pods_wide() { "$K" -n "$1" get pods -l "app=$2" -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.spec.nodeName}{" "}{.status.podIP}{"\n"}{end}'; }
svc_ip() { "$K" -n "$1" get svc "$2" -o jsonpath='{.spec.clusterIP}'; }
lb_ip()  { "$K" -n "$1" get svc "$2" -o jsonpath='{.status.loadBalancer.ingress[0].ip}'; }

# gen_cert <dir> <dns name> [more names]: self-signed tls.crt + tls.key
gen_cert() {
  local d=$1 cn=$2 san; shift; san=$(printf 'DNS:%s,' "$@")
  openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj "/CN=$cn" -addext "subjectAltName=${san%,}" \
    -keyout "$d/tls.key" -out "$d/tls.crt" >/dev/null 2>&1
}
tls_secret() { "$K" -n "$1" create secret tls "$2" --cert="$3/tls.crt" --key="$3/tls.key" --dry-run=client -o yaml | kapply >/dev/null; }

ready_count() { local r; r=$(jp deploy "$2" -n "$1" -o jsonpath='{.status.readyReplicas}' 2>/dev/null); echo "${r:-0}"; }
pod_count()   { "$K" -n "$1" get pods -l "app=$2" --no-headers 2>/dev/null | wc -l | tr -d ' '; }

# leaked <ns> → "ceps=<n> ipam=<n>" still owned by the namespace (should be 0 after all pods are gone)
leaked() {
  local ns=$1 n c=0
  for n in $ALL_NODES; do
    c=$(( c + $(cdbg "$n" status -o jsonpath='{range .ipam.allocations.*}{@}{"\n"}{end}' 2>/dev/null | grep -c "^$ns/" || true) ))
  done
  echo "ceps=$("$K" -n "$ns" get ciliumendpoints --no-headers 2>/dev/null | wc -l | tr -d ' ') ipam=$c"
}

leak_check() { # leak_check <ID> <ns> <title>
  local id=$1 ns=$2 title=$3 s r
  if ! need_cilium; then skip "$id" "$title" "Cilium not present"; return; fi
  s=$(now_ms)
  while :; do
    r=$(leaked "$ns")
    if [[ $r == "ceps=0 ipam=0" ]]; then pass "$id" "$title" "released in $(ms2s $(( $(now_ms) - s )))s"; return; fi
    if (( $(now_ms) - s > 90000 )); then fail "$id" "$title" "after 90s: $r (endpoints/IPs not released)"; return; fi
    sleep 3
  done
}

# --------------------------------------------------------------- traffic
# hits <ns> <client-pod> <url> <n> [curl args] → prints one "Hostname=..." (or "ERR") per request, new TCP connection each
hits() {
  local ns=$1 pod=$2 url=$3 n=$4 args=${5:-}
  kexec "$ns" "$pod" sh -c "i=0; while [ \$i -lt $n ]; do i=\$((i+1)); r=\$(curl -s -m 3 $args '$url' 2>/dev/null | grep -m1 '^Hostname=' ); echo \${r:-ERR}; done"
}
# ext_sh "<command string>" — run on the external client (EXT_SH)
ext_sh() { # shellcheck disable=SC2086
  $EXT_SH "$1"; }
# ext_hits <url> <n> [curl args] — same as hits() but from the external client
ext_hits() {
  ext_sh "i=0; while [ \$i -lt $2 ]; do i=\$((i+1)); r=\$(curl -s -m $EXT_MAX_TIME ${3:-} '$1' 2>/dev/null | grep -m1 '^Hostname=' ); echo \${r:-ERR}; done"
}
# load_loop: prints "<epoch_s> <http_code>" every ~0.2 s for <seconds>. Use with & and wait.
#   pod_load <ns> <pod> <url> <seconds> > file &      ext_load <url> <seconds> [curl args] > file &
pod_load() {
  kexec "$1" "$2" sh -c "end=\$((\$(date +%s)+$4)); while [ \$(date +%s) -lt \$end ]; do c=\$(curl -s -o /dev/null -m 2 -w '%{http_code}' '$3'); echo \"\$(date +%s) \$c\"; sleep 0.2; done"
}
ext_load() {
  ext_sh "end=\$((\$(date +%s)+$2)); while [ \$(date +%s) -lt \$end ]; do c=\$(curl -s -o /dev/null -m 2 -w '%{http_code}' ${3:-} '$1'); echo \"\$(date +%s) \$c\"; sleep 0.2; done"
}

# dist_check <ID> <title> <file-with-Hostname-lines> <expected-backends> [max-dev-pct]
# PASS when every expected backend answered, no errors, and no backend is more than max-dev% off the mean.
dist_check() {
  local id=$1 title=$2 file=$3 exp=$4 dev=${5:-50} out
  out=$(python3 "$HELPERS" dist --expect "$exp" --max-dev "$dev" < "$file"); local rc=$?
  metric "$id" "${title// /_}" "$out"
  if (( rc == 0 )); then pass "$id" "$title" "$out"; else fail "$id" "$title" "$out"; fi
  return $rc
}

# load_check <ID> <title> <file> [max-failed] — summarise a load_loop file
load_check() {
  local id=$1 title=$2 file=$3 max=${4:-0} out
  out=$(python3 "$HELPERS" codes --max-failed "$max" < "$file"); local rc=$?
  metric "$id" "${title// /_}" "$out"
  if (( rc == 0 )); then pass "$id" "$title" "$out"; else fail "$id" "$title" "$out"; fi
  return $rc
}

# load_verdict <ID> <title> <load file>: PASS = no failed request; WARN = failures, but the last samples succeed again;
# FAIL = traffic had not recovered at the end, or there were no samples
load_verdict() {
  local id=$1 title=$2 f=$3 out
  out=$(python3 "$HELPERS" codes < "$f"); local rc=$?
  metric "$id" "${title// /_}" "$out"
  if [[ $out == "no samples" ]]; then fail "$id" "$title" "no samples (client lost?)"
  elif (( rc == 0 )); then pass "$id" "$title" "$out"
  elif tail -5 "$f" | awk '$2 !~ /^[23]/ {bad=1} END {exit bad}'; then warn "$id" "$title" "recovered, but $out"
  else fail "$id" "$title" "not recovered: $out"; fi
}

# label_nodes <label k=v> <node,node,...>  /  unlabel_nodes <key> <nodes>
label_nodes()   { local n; for n in ${2//,/ }; do "$K" label node "$n" "$1" --overwrite >/dev/null; done; }
unlabel_nodes() { local n; for n in ${2//,/ }; do "$K" label node "$n" "$1-" >/dev/null 2>&1; done; }
