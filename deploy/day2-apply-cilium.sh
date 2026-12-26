#!/usr/bin/env bash
# Day-2: re-render the Cilium chart with the kit's values and apply it to a RUNNING cluster.
# Use it to switch on features after install (e.g. ingressController) or to roll a values change.
#
#   REGISTRY=registry.lab.local:8443/mirror API_INT=api-int.lab.example.com ./deploy/day2-apply-cilium.sh --diff
#   REGISTRY=... API_INT=... ./deploy/day2-apply-cilium.sh --apply
#
# --diff   (default) show what would change (oc diff), touch nothing
# --apply  server-side apply, then restart operator, envoy and agents one DaemonSet at a time
#
# Existing Secrets are never re-applied: `helm template` generates new Hubble TLS certs on every render,
# and replacing them would break Hubble until every agent restarted. Delete a Secret first if you really want it re-created.
#
# THIS CHANGES THE CLUSTER'S CNI CONFIGURATION. Agents: run --apply only after a human approved it.
set -euo pipefail

MODE=${1:---diff}
REPO=$(cd "$(dirname "$0")/.." && pwd)
PKG=${PKG:-$REPO/packages}
CILIUM_VERSION=${CILIUM_VERSION:-1.20.6}
CHART=${CHART:-$PKG/cilium-$CILIUM_VERSION.tgz}
HELM=${HELM:-$(command -v helm || echo "$PKG/helm")}
VALUES=${VALUES:-$REPO/deploy/cilium-values-ocp.yaml}
CILIUM_NS=${CILIUM_NS:-cilium}
KUBE_VERSION=${KUBE_VERSION:-1.36.0}   # OpenShift 5.0 (4.22: 1.35.0)
K=${KUBECTL:-$(command -v oc || command -v kubectl)}

[[ -f $CHART ]] || { echo "chart not found: $CHART (packages/ is part of the repo; refresh with mirror/fetch-cilium-packages.sh)"; exit 2; }
[[ -x $HELM ]] || { echo "helm not found (PATH or $PKG/helm) — run ./packages/unpack.sh first"; exit 2; }
if grep -q 'REGISTRY' "$VALUES"; then : "${REGISTRY:?set REGISTRY (mirror prefix holding cilium/*)}"; fi
if grep -q 'API_INT_HOST' "$VALUES"; then : "${API_INT:?set API_INT (api-int.<cluster>.<baseDomain>)}"; fi

XV=(); [[ -n ${EXTRA_VALUES:-} ]] && XV=(-f "$EXTRA_VALUES")   # optional overlay, e.g. deploy/cilium-values-sno.yaml
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
sed -e "s#REGISTRY#${REGISTRY:-REGISTRY}#g" -e "s#API_INT_HOST#${API_INT:-API_INT_HOST}#g" "$VALUES" > "$TMP/values.yaml"
"$HELM" template cilium "$CHART" --namespace "$CILIUM_NS" --kube-version "$KUBE_VERSION" -f "$TMP/values.yaml" ${XV[@]+"${XV[@]}"} > "$TMP/all.yaml"

# drop Secrets that already exist in the cluster
existing=$("$K" -n "$CILIUM_NS" get secrets -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
python3 - "$TMP/all.yaml" "$TMP/apply.yaml" "$existing" <<'PY'
import re, sys
src, dst, existing = sys.argv[1], sys.argv[2], set(sys.argv[3].split())
docs = re.split(r'(?m)^---\s*$', open(src).read())
keep, dropped = [], []
for d in docs:
    if not re.search(r'(?m)^kind:\s*\S', d):
        continue
    kind = re.search(r'(?m)^kind:\s*(\S+)', d).group(1)
    name = re.search(r'(?m)^  name:\s*"?([^"\s]+)', d)
    if kind == "Secret" and name and name.group(1) in existing:
        dropped.append(name.group(1)); continue
    keep.append(d.strip("\n"))
open(dst, "w").write("---\n" + "\n---\n".join(keep) + "\n")
print("objects: %d, kept existing Secrets: %s" % (len(keep), ", ".join(dropped) or "none"))
PY

grep -E '^[[:space:]]*(- )?image:' "$TMP/apply.yaml" | sed 's/.*image: *//; s/"//g' | sort -u | sed 's/^/  image: /'
if [[ $MODE == --diff ]]; then
  "$K" diff --server-side --force-conflicts -f "$TMP/apply.yaml" || true
  echo; echo "diff only. Re-run with --apply (after approval) to apply."
  exit 0
fi
[[ $MODE == --apply ]] || { echo "usage: $0 [--diff|--apply]"; exit 2; }

"$K" apply --server-side --force-conflicts -f "$TMP/apply.yaml"
echo "restarting cilium-operator, cilium-envoy, cilium (config is read at start)"
"$K" -n "$CILIUM_NS" rollout restart deploy/cilium-operator
"$K" -n "$CILIUM_NS" rollout status deploy/cilium-operator --timeout=300s
if "$K" -n "$CILIUM_NS" get ds cilium-envoy >/dev/null 2>&1; then
  "$K" -n "$CILIUM_NS" rollout restart ds/cilium-envoy
  "$K" -n "$CILIUM_NS" rollout status ds/cilium-envoy --timeout=600s
fi
"$K" -n "$CILIUM_NS" rollout restart ds/cilium
"$K" -n "$CILIUM_NS" rollout status ds/cilium --timeout=900s
echo "done — now run: ./e2e/run.sh preflight health"
