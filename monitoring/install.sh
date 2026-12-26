#!/usr/bin/env bash
# Cilium monitoring on OpenShift: scrape with the platform Prometheus, show the bundled dashboards in Grafana.
#
#   ./monitoring/install.sh scrape      Role/RoleBinding for prometheus-k8s + ServiceMonitors in namespace cilium
#   ./monitoring/install.sh grafana     namespace cilium-monitoring: Grafana + Thanos datasource + 6 Cilium dashboards + Route
#   ./monitoring/install.sh uninstall   remove both
#   ./e2e/run.sh monitoring             verify (read-only): metrics endpoints, targets up, dashboard labels, Grafana
#
# Env: REGISTRY (mirror prefix; Grafana image = $REGISTRY/grafana/grafana:13.3.1), GRAFANA_IMAGE (override),
#      PROM_URL (default Thanos Querier), CLUSTER_NAME (default: infrastructure name), CILIUM_NS (default cilium).
# Prerequisite: metrics enabled in Cilium (deploy/cilium-values-ocp.yaml does it; on a running cluster use
#      deploy/day2-apply-cilium.sh; Isovalent: isovalent/deploy/ciliumconfig-ocp422.yaml). This changes the
#      cluster: agents run it only after a human approved.
set -euo pipefail
cd "$(dirname "$0")"
K=${KUBECTL:-$(command -v oc || command -v kubectl)}
CILIUM_NS=${CILIUM_NS:-cilium}
GRAFANA_VERSION=13.3.1
if [[ -z ${GRAFANA_IMAGE:-} ]]; then
  if [[ -n ${REGISTRY:-} ]]; then GRAFANA_IMAGE="${REGISTRY%/}/grafana/grafana:$GRAFANA_VERSION"; else GRAFANA_IMAGE="docker.io/grafana/grafana:$GRAFANA_VERSION"; fi
fi
PROM_URL=${PROM_URL:-https://thanos-querier.openshift-monitoring.svc.cluster.local:9091}
CLUSTER_NAME=${CLUSTER_NAME:-$("$K" get infrastructure cluster -o jsonpath='{.status.infrastructureName}' 2>/dev/null || true)}
CLUSTER_NAME=${CLUSTER_NAME:-cluster}

scrape() {
  local cm; cm=$("$K" get ns "$CILIUM_NS" -o jsonpath='{.metadata.labels.openshift\.io/cluster-monitoring}' 2>/dev/null || true)
  if [[ $cm != true ]]; then
    echo "namespace $CILIUM_NS lacks label openshift.io/cluster-monitoring=true — the platform Prometheus ignores it."
    echo "add it with: $K label ns $CILIUM_NS openshift.io/cluster-monitoring=true"; exit 1
  fi
  local missing=""; for s in cilium-agent cilium-operator hubble-metrics cilium-envoy; do "$K" -n "$CILIUM_NS" get svc "$s" >/dev/null 2>&1 || missing+="$s "; done
  [[ -z $missing ]] || echo "WARNING: metrics Services missing: $missing — enable metrics first (see monitoring/README.md)"
  sed "s/namespace: cilium$/namespace: $CILIUM_NS/; s/- cilium$/- $CILIUM_NS/" openshift/prometheus-rbac.yaml | "$K" apply -f -
  sed "s/CLUSTER_NAME/$CLUSTER_NAME/g; s/namespace: cilium$/namespace: $CILIUM_NS/; s/^    - cilium$/    - $CILIUM_NS/" openshift/servicemonitors.yaml | "$K" apply -f -
  echo "ServiceMonitors applied (cluster label: $CLUSTER_NAME). Targets show up in Observe → Targets within ~1 min."
}

grafana() {
  local ns=cilium-monitoring
  "$K" get ns "$ns" >/dev/null 2>&1 || "$K" create ns "$ns"
  if ! "$K" -n "$ns" get secret grafana-admin >/dev/null 2>&1; then
    local pw; pw=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
    "$K" -n "$ns" create secret generic grafana-admin --from-literal=user=admin --from-literal=password="$pw"
    echo "Grafana admin password (also in secret $ns/grafana-admin): $pw"
  fi
  # 6 dashboards ≈ 460 KB: too big for client-side apply's last-applied annotation, so server-side apply
  "$K" -n "$ns" create configmap cilium-dashboards --from-file=dashboards/ --dry-run=client -o yaml | "$K" apply --server-side --force-conflicts -f -
  local docs; docs=$(sed -e "s#GRAFANA_IMAGE#$GRAFANA_IMAGE#" -e "s#PROM_URL_VALUE#$PROM_URL#" openshift/grafana.yaml)
  if ! "$K" api-resources --api-group=route.openshift.io -o name 2>/dev/null | grep -q '^routes'; then
    docs=$(python3 -c 'import re,sys; d=re.split(r"(?m)^---\s*$", sys.stdin.read()); print("---".join(x for x in d if "kind: Route" not in x))' <<<"$docs")
  fi
  "$K" apply -f - <<<"$docs"
  "$K" -n "$ns" rollout restart deploy/grafana >/dev/null   # pick up dashboard/datasource changes
  "$K" -n "$ns" rollout status deploy/grafana --timeout=300s
  local host; host=$("$K" -n "$ns" get route grafana -o jsonpath='{.spec.host}' 2>/dev/null || true)
  echo "Grafana: ${host:+https://$host }(user admin) — dashboards in folder 'Cilium'. Image: $GRAFANA_IMAGE"
}

uninstall() {
  "$K" delete ns cilium-monitoring --ignore-not-found
  "$K" delete clusterrolebinding cilium-grafana-cluster-monitoring-view --ignore-not-found
  "$K" -n "$CILIUM_NS" delete servicemonitor cilium-agent cilium-operator cilium-envoy hubble --ignore-not-found
  "$K" -n "$CILIUM_NS" delete rolebinding prometheus-k8s --ignore-not-found
  "$K" -n "$CILIUM_NS" delete role prometheus-k8s --ignore-not-found
}

case ${1:-} in
  scrape) scrape;;
  grafana) grafana;;
  all) scrape; grafana;;
  uninstall) uninstall;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2;;
esac
