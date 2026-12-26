#!/usr/bin/env bash
# Read-only: look inside YOUR Isovalent operator image (clife) and report what this kit's checks rely on.
# The operator embeds the enterprise Helm chart at /manifests; this extracts three files from it:
#   Chart.yaml                                    chart / Cilium version the operator installs
#   values.yaml                                   default images (repository, tag, digest) -> what must be mirrored
#   templates/enterprise_features_validate.yaml   maturity level of every gated feature -> feature-maturity.tsv
#
#   ./isovalent/deploy/inspect-clife-image.sh <image>
#     <image>  e.g. $REGISTRY/clife@sha256:bf6a5f4b...  (the "manager" image of the clife bundle; after oc-mirror it
#              sits under your mirror). Default: CLIFE_IMAGE, else $REGISTRY/clife@<digest from isovalent/mirror/imageset>.
# Writes isovalent/packages/bundle/feature-maturity.tsv, which render-isovalent-manifests.sh and day2-apply-ciliumconfig.sh
# use instead of the levels built into isovalent/deploy/ciliumconfig.py. Needs `oc` and pull access (REGISTRY_AUTH_FILE or
# ~/.docker/config.json / podman auth).
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
CLIFE_DIGEST=$(grep -oE 'clife@sha256:[a-f0-9]{64}' "$REPO"/mirror/imageset-isovalent-*.yaml | head -1 | cut -d@ -f2)
IMAGE=${1:-${CLIFE_IMAGE:-${REGISTRY:+${REGISTRY%/}/clife@$CLIFE_DIGEST}}}
[[ -n $IMAGE ]] || { echo "usage: $0 <clife image>  (or set REGISTRY / CLIFE_IMAGE)"; exit 2; }
OUT=${OUT:-$REPO/packages/bundle/feature-maturity.tsv}
K=${KUBECTL:-$(command -v oc || true)}
[[ -n $K ]] || { echo "oc not found"; exit 1; }
auth=(); [[ -n ${REGISTRY_AUTH_FILE:-} ]] && auth=(--registry-config "$REGISTRY_AUTH_FILE")

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
for p in Chart.yaml values.yaml templates/enterprise_features_validate.yaml; do
  "$K" image extract "$IMAGE" "${auth[@]}" --confirm --path "/manifests/$p:$TMP/" >/dev/null
done
echo "image: $IMAGE"
grep -E '^(name|version|appVersion):' "$TMP/Chart.yaml" | sed 's/^/  chart /'

echo "--- default images in the chart (must be mirrored; digest-pinned ones resolve through imageDigestSources)"
python3 -I - "$TMP/values.yaml" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
seen = set()
for i, l in enumerate(lines):
    m = re.match(r'\s*repository:\s*"?([^"\s]+)"?\s*$', l)
    if not m or "/" not in m.group(1):
        continue
    tag = dig = ""
    for n in lines[i + 1:i + 8]:
        t = re.match(r'\s*tag:\s*"?([^"\s]+)"?', n); d = re.match(r'\s*digest:\s*"?(sha256:[a-f0-9]+)"?', n)
        tag = tag or (t.group(1) if t else ""); dig = dig or (d.group(1) if d else "")
    ref = m.group(1) + (":" + tag if tag else "") + ("@" + dig if dig else "")
    if ref not in seen:
        seen.add(ref); print("  " + ref)
PY

echo "--- gated features (level; anything above Stable needs enterprise.featureGate.approved)"
mkdir -p "$(dirname "$OUT")"
python3 -I - "$TMP/enterprise_features_validate.yaml" > "$OUT" <<'PY'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
pat = r'\(gt \(get \$featureMaturityLevels "(\w+)"\) \$minimumMaturityOrder\) \(not \(has "(\w+)"'
for level, name in sorted(set(re.findall(pat, t)), key=lambda x: x[1]):
    print(f"{name}\t{level}")
PY
sed 's/^/  /' "$OUT"
echo "written: $OUT  (render-isovalent-manifests.sh and day2-apply-ciliumconfig.sh read it)"
