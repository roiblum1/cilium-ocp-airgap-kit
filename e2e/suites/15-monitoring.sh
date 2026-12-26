# shellcheck shell=bash
# 15-monitoring: Cilium metrics are exposed, scraped by Prometheus with the labels the dashboards need,
# and (when deployed by monitoring/install.sh grafana) Grafana shows the 6 Cilium dashboards with data.
# Read-only except for one curl pod in namespace cil-e2e-monitoring.

# prom_query <promql> → prints the instant-query value(s), one per line ("" if none). Runs promtool inside the Prometheus pod.
prom_query() {
  local pns ppod pc; read -r pns ppod pc <<<"$PROM_EXEC"
  "$K" -n "$pns" exec "$ppod" -c "$pc" -- promtool query instant http://localhost:9090 "$1" 2>/dev/null | sed -n 's/.*=> \([0-9.e+-]*\) @.*/\1/p'
}

suite_main() {
  need_cilium || { skip M00 "monitoring" "Cilium not present"; return; }
  : "${PROM_EXEC:=}"
  [[ -z $PROM_EXEC && $IS_OCP == 1 ]] && PROM_EXEC="openshift-monitoring prometheus-k8s-0 prometheus"

  step "M01 metrics enabled in cilium-config"
  local on=0
  [[ -n ${CFG_prometheus_serve_addr:-} ]] && { pass M01 "agent metrics" "prometheus-serve-addr=$CFG_prometheus_serve_addr"; on=1; } || fail M01 "agent metrics" "prometheus.enabled=false — dashboards will be empty (deploy/cilium-values-ocp.yaml enables it, day 2: deploy/day2-apply-cilium.sh; Isovalent: isovalent/deploy/ciliumconfig-ocp422.yaml, isovalent/deploy/day2-apply-ciliumconfig.sh)"
  [[ -n ${CFG_operator_prometheus_serve_addr:-} ]] && pass M01 "operator metrics" "$CFG_operator_prometheus_serve_addr" || fail M01 "operator metrics" "operator.prometheus.enabled=false"
  [[ -n ${CFG_hubble_metrics_server:-} ]] && pass M01 "hubble metrics" "${CFG_hubble_metrics:-}" || fail M01 "hubble metrics" "hubble.metrics.enabled is empty"
  (( on )) || return

  step "M02 endpoints serve metrics (through the API server pod proxy)"
  local n=${SCHED_NODES%% *} ap op ep c
  ap=$(cilium_pod_on "$n"); op=$("$K" -n "$CILIUM_NS" get pods -l io.cilium/app=operator -o jsonpath='{.items[0].metadata.name}')
  ep=$("$K" -n "$CILIUM_NS" get pods -l k8s-app=cilium-envoy --field-selector "spec.nodeName=$n" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
  scrape_count() { "$K" get --raw "/api/v1/namespaces/$CILIUM_NS/pods/$1:$2/proxy/metrics" 2>/dev/null | grep -c "^$3" || true; }
  c=$(scrape_count "$ap" 9962 cilium_);          (( c > 0 )) && pass M02 "agent :9962 on $n" "$c samples" || fail M02 "agent :9962 on $n" "no cilium_* samples"
  c=$(scrape_count "$op" 9963 cilium_operator_); (( c > 0 )) && pass M02 "operator :9963" "$c samples" || fail M02 "operator :9963" "no cilium_operator_* samples"
  c=$(scrape_count "$ap" 9965 hubble_);          (( c > 0 )) && pass M02 "hubble :9965 on $n" "$c samples" || fail M02 "hubble :9965 on $n" "no hubble_* samples"
  if [[ -n $ep ]]; then c=$(scrape_count "$ep" 9964 envoy_); (( c > 0 )) && pass M02 "envoy :9964 on $n" "$c samples" || fail M02 "envoy :9964 on $n" "no envoy_* samples"; fi

  step "M03 metrics Services"
  local s missing=""
  for s in cilium-agent cilium-operator hubble-metrics cilium-envoy; do
    [[ -n $("$K" -n "$CILIUM_NS" get endpoints "$s" -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null) ]] || missing+="$s "
  done
  [[ -z $missing ]] && pass M03 "Services with endpoints: cilium-agent cilium-operator hubble-metrics cilium-envoy" || fail M03 "metrics Services with endpoints" "missing/empty: $missing (prometheus.metricsService / operator.prometheus.metricsService)"

  step "M04 ServiceMonitors"
  if ! "$K" get crd servicemonitors.monitoring.coreos.com >/dev/null 2>&1; then skip M04 "ServiceMonitors" "no Prometheus Operator CRDs"; return; fi
  missing=""; for s in cilium-agent cilium-operator cilium-envoy hubble; do "$K" -n "$CILIUM_NS" get servicemonitor "$s" >/dev/null 2>&1 || missing+="$s "; done
  [[ -z $missing ]] && pass M04 "ServiceMonitors present" || { fail M04 "ServiceMonitors present" "missing: $missing — run monitoring/install.sh scrape (human approval)"; return; }
  if [[ $IS_OCP == 1 ]]; then
    [[ $("$K" get ns "$CILIUM_NS" -o jsonpath='{.metadata.labels.openshift\.io/cluster-monitoring}') == true ]] && pass M04 "namespace labelled openshift.io/cluster-monitoring=true" \
      || fail M04 "namespace labelled openshift.io/cluster-monitoring=true" "platform Prometheus ignores $CILIUM_NS"
  fi

  step "M05 Prometheus scrapes every target"
  if [[ -z $PROM_EXEC ]]; then skip M05 "Prometheus targets" "set PROM_EXEC='<ns> <prometheus-pod> <container>'"; return; fi
  local job up tot
  for job in cilium-agent cilium-operator hubble-metrics cilium-envoy; do
    # right after a rollout, targets of deleted pods linger for a scrape or two: retry for up to 90 s
    local s=$SECONDS
    while :; do
      tot=$(prom_query "count(up{namespace=\"$CILIUM_NS\",job=\"$job\"})"); up=$(prom_query "count(up{namespace=\"$CILIUM_NS\",job=\"$job\"} == 1)")
      [[ -n $tot && ${up:-0} == "$tot" ]] || (( SECONDS - s > 90 )) && break
      sleep 10
    done
    if [[ -n $tot && ${up:-0} == "$tot" ]]; then pass M05 "targets up: $job" "$up/$tot"
    else fail M05 "targets up: $job" "${up:-0}/${tot:-0} — Observe → Targets; TCP 9962-9965 from Prometheus pods to the nodes"; fi
  done

  step "M06 labels the dashboards filter on"
  local v
  v=$(prom_query 'count(cilium_version{k8s_app="cilium"})');                         [[ ${v:-0} != 0 ]] && pass M06 'agent series carry k8s_app="cilium"' "$v" || fail M06 'agent series carry k8s_app="cilium"' "none — servicemonitors.yaml relabelings missing?"
  v=$(prom_query 'count(cilium_operator_process_cpu_seconds_total{io_cilium_app="operator"})'); [[ ${v:-0} != 0 ]] && pass M06 'operator series carry io_cilium_app="operator"' "$v" || fail M06 'operator series carry io_cilium_app="operator"' "none"
  v=$(prom_query 'count(hubble_flows_processed_total{cluster!=""})');                [[ ${v:-0} != 0 ]] && pass M06 'hubble series carry cluster' "$v" || fail M06 'hubble series carry cluster' "none"

  step "M07 Grafana"
  local gns=cilium-monitoring
  if ! "$K" -n "$gns" get deploy grafana >/dev/null 2>&1; then skip M07 "Grafana" "not deployed (monitoring/install.sh grafana)"; return; fi
  local ns; ns=$(ns_name monitoring); cleanup_on_exit "$ns"; ns_create "$ns"
  client_pod "$ns" gclient | kapply >/dev/null; wait_ready "$ns" gclient 120
  local pw; pw=$("$K" -n "$gns" get secret grafana-admin -o jsonpath='{.data.password}' | base64 -d)
  local G="http://grafana.$gns.svc:3000"
  gcurl() { kexec "$ns" gclient curl -s -m 10 -u "admin:$pw" "$@"; }
  gcurl "$G/api/health" | grep -q '"database": *"ok"' && pass M07 "Grafana healthy" || { fail M07 "Grafana healthy" "$(gcurl "$G/api/health" | head -c 200)"; return; }
  local dh; dh=$(gcurl "$G/api/datasources/uid/prometheus/health")
  grep -q '"status": *"OK"' <<<"$dh" && pass M07 "datasource Prometheus reachable with its token" || fail M07 "datasource Prometheus reachable with its token" "${dh:0:250}"
  local uids; uids=$(gcurl "$G/api/search?type=dash-db" | python3 -c 'import json,sys; print(" ".join(d["uid"] for d in json.load(sys.stdin) if d.get("folderTitle")=="Cilium"))')
  [[ $(wc -w <<<"$uids") -ge 6 ]] && pass M07 "6 Cilium dashboards provisioned" "$uids" || fail M07 "6 Cilium dashboards provisioned" "found: ${uids:-none}"

  step "M08 generate DNS + HTTP traffic through Cilium's proxies (Hubble DNS/HTTP metrics exist only for proxied flows)"
  echo_deploy "$ns" web 2 | kapply >/dev/null; svc "$ns" web web | kapply >/dev/null
  client_pod "$ns" l7client | kapply >/dev/null
  cat <<YAML | kapply >/dev/null
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata: {name: l7-visibility, namespace: $ns}
spec:
  endpointSelector: {matchLabels: {app: l7client}}
  egress:
  - toEndpoints: [{matchLabels: {k8s:io.kubernetes.pod.namespace: $DNS_NS}}]
    toPorts:
    - ports: [$(for pt in $DNS_POD_PORTS; do printf '{port: "%s", protocol: ANY},' "$pt"; done | sed 's/,$//')]
      rules: {dns: [{matchPattern: "*"}]}
  - toEndpoints: [{matchLabels: {app: web}}]
    toPorts:
    - ports: [{port: "8080", protocol: TCP}]
      rules: {http: [{}]}
YAML
  wait_ready "$ns" deploy/web 180; wait_ready "$ns" l7client 120; sleep 3
  kexec "$ns" l7client sh -c "i=0; while [ \$i -lt 150 ]; do i=\$((i+1)); curl -s -o /dev/null -m 2 http://web.$ns.svc:8080/api/\$i; nslookup nx-\$i.$ns.svc.cluster.local >/dev/null 2>&1; sleep 0.2; done" >/dev/null 2>&1
  log "waiting 75s for two scrapes (ServiceMonitor interval 30s)"; sleep 75

  step "M09 dashboard panels return data (every panel query, variables widened to .*)"
  local u title total withdata qf rf
  for u in $uids; do
    qf="$RUN_DIR/artifacts/dash-$u-queries.tsv"; rf="$RUN_DIR/artifacts/dash-$u-results.tsv"
    gcurl "$G/api/dashboards/uid/$u" > "$RUN_DIR/artifacts/dash-$u.json"
    title=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["dashboard"]["title"])' "$RUN_DIR/artifacts/dash-$u.json")
    python3 "$HELPERS" panel-queries < "$RUN_DIR/artifacts/dash-$u.json" > "$qf"
    "$K" -n "$ns" exec -i gclient -- sh -c "while IFS='	' read -r id q; do n=\$(curl -s -m 10 -u 'admin:$pw' -G --data-urlencode \"query=\$q\" '$G/api/datasources/proxy/uid/prometheus/api/v1/query' | grep -o '\"metric\"' | wc -l); printf '%s\t%s\n' \"\$id\" \"\$n\"; done" < "$qf" > "$rf"
    read -r total withdata < <(awk -F'\t' '{p[$1]=p[$1]+0; if ($2>0) p[$1]=1} END {t=0; w=0; for (k in p) {t++; w+=p[k]} print t, w}' "$rf")
    metric M09 "panels_with_data:$u" "$withdata/$total" panels
    if (( total > 0 && withdata > 0 )); then pass M09 "$title: panels with data" "$withdata/$total (empty panels = no such events yet, e.g. drops, errors, other IPAM modes)"
    else fail M09 "$title: panels with data" "$withdata/$total — label/metric mismatch? see artifacts/dash-$u-results.tsv"; fi
  done
}
