#!/usr/bin/env bash
# Day 2: change Isovalent Networking for Kubernetes on a running cluster by applying isovalent/deploy/ciliumconfig-ocp422.yaml.
# Isovalent's clife operator reconciles the CiliumConfig and rolls the Cilium pods itself.
#
#   ./isovalent/deploy/day2-apply-ciliumconfig.sh            show what would change (oc diff), change nothing (default)
#   ./isovalent/deploy/day2-apply-ciliumconfig.sh --apply    apply it — CHANGES THE CLUSTER, the agents restart: human approval first
#
# The same feature-gate check as day 0 runs first, so a config the agents would refuse never gets applied.
# k8sServiceHost is filled from the cluster (infrastructure/cluster .status.apiServerInternalURI) unless API_INT is set.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
K=${KUBECTL:-$(command -v oc || command -v kubectl)}
CILIUMCONFIG=${CILIUMCONFIG:-$REPO/deploy/ciliumconfig-ocp422.yaml}
MATURITY=${MATURITY:-$REPO/packages/bundle/feature-maturity.tsv}
CC=(python3 -I "$REPO/deploy/ciliumconfig.py")
mode=${1:---diff}
[[ $mode == --diff || $mode == --apply ]] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

if [[ -z ${API_INT:-} ]]; then
  API_INT=$("$K" get infrastructure cluster -o jsonpath='{.status.apiServerInternalURI}' | sed -E 's#^https?://##; s#:[0-9]+$##')
fi
[[ -n $API_INT ]] || { echo "could not read apiServerInternalURI; set API_INT"; exit 1; }
ns=$("${CC[@]}" get "$CILIUMCONFIG" metadata.namespace); name=$("${CC[@]}" get "$CILIUMCONFIG" metadata.name)
"$K" -n "$ns" get ciliumconfig "$name" >/dev/null || { echo "CiliumConfig $ns/$name not found on the cluster (metadata in $CILIUMCONFIG must match)"; exit 1; }

echo "--- feature gates"
mat=(); [[ -f $MATURITY ]] && mat=("$MATURITY")
"${CC[@]}" gates "$CILIUMCONFIG" "${mat[@]}" || exit 1

TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
sed "s#API_INT_HOST#${API_INT}#g" "$CILIUMCONFIG" > "$TMP"
echo "--- diff against $ns/$name (k8sServiceHost=$API_INT)"
set +e; "$K" diff --server-side --field-manager=ocp-airgap-kit -f "$TMP"; rc=$?; set -e
(( rc == 0 )) && { echo "no changes"; exit 0; }
(( rc == 1 )) || exit "$rc"
if [[ $mode == --apply ]]; then
  "$K" apply --server-side --field-manager=ocp-airgap-kit --force-conflicts -f "$TMP"
  echo "applied. The clife operator now rolls the pods; watch: $K -n $ns get pods -w ; $K -n $ns get ciliumconfig $name -o yaml (status)"
else
  echo "(dry run) re-run with --apply after a human approved the change"
fi
