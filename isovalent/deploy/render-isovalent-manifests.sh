#!/usr/bin/env bash
# Run on the DISCONNECTED bastion, after `openshift-install create manifests --dir $INSTALL_DIR`
# and before `create ignition-configs`.
#
# Adds Isovalent Networking for Kubernetes (enterprise Cilium) to $INSTALL_DIR/manifests:
#   cluster-network-03-config.yml        CNO: deployKubeProxy=false (unless Isovalent's bundle ships its own)
#   cluster-network-06-isovalent-*.yaml  every manifest of Isovalent's OpenShift bundle (namespace, CRDs, RBAC,
#                                        the clife operator), with the bundle's CiliumConfig replaced by
#                                        isovalent/deploy/ciliumconfig-ocp422.yaml
# Nothing is written unless these checks pass:
#   1. install-config has networkType: Cilium
#   2. feature gates: every non-Stable feature the CiliumConfig enables is approved (else the agent won't start)
#   3. mirrors: every registry the Isovalent images come from has an imageDigestSources / ImageDigestMirrorSet
#      entry, and every image in the bundle is pinned by digest (digest mirrors only apply to digest pulls)
#
# Usage:
#   API_INT=api-int.<cluster>.<baseDomain> ./isovalent/deploy/render-isovalent-manifests.sh ~/ocp-install
# Env:
#   ISOVALENT_BUNDLE  the OpenShift manifests archive from Isovalent's docs portal (.tar.gz/.tgz/.zip)
#                     default: the single isovalent/packages/bundle/*.tar.gz|*.tgz|*.zip
#   CILIUMCONFIG      default isovalent/deploy/ciliumconfig-ocp422.yaml
#   MATURITY          feature-level table from isovalent/deploy/inspect-clife-image.sh (default isovalent/packages/bundle/feature-maturity.tsv if present)
#   MIRROR_REPOS      repositories the operator deploys from (default: the containers.isovalent.com repos listed in isovalent/mirror/imageset-isovalent-*.yaml)
set -euo pipefail

INSTALL_DIR=${1:?usage: $0 <install-dir>}
API_INT=${API_INT:?set API_INT (api-int.<cluster>.<baseDomain>)}
REPO=$(cd "$(dirname "$0")/.." && pwd)
CILIUMCONFIG=${CILIUMCONFIG:-$REPO/deploy/ciliumconfig-ocp422.yaml}
CC=(python3 -I "$REPO/deploy/ciliumconfig.py")
MATURITY=${MATURITY:-$REPO/packages/bundle/feature-maturity.tsv}
M="$INSTALL_DIR/manifests"
die() { echo "ERROR: $*" >&2; exit 1; }

[[ -d "$M" ]] || die "run 'openshift-install create manifests --dir $INSTALL_DIR' first"
grep -q 'networkType: Cilium' "$M/cluster-network-02-config.yml" 2>/dev/null \
  || die "install-config.yaml must have networking.networkType: Cilium"
ls "$M"/cluster-network-06-isovalent-* >/dev/null 2>&1 && die "$M already has cluster-network-06-isovalent-* files (re-run on a fresh 'create manifests')"

if [[ -z ${ISOVALENT_BUNDLE:-} ]]; then
  shopt -s nullglob; c=("$REPO"/packages/bundle/*.tar.gz "$REPO"/packages/bundle/*.tgz "$REPO"/packages/bundle/*.zip); shopt -u nullglob
  (( ${#c[@]} == 1 )) || die "put exactly one Isovalent OpenShift bundle in isovalent/packages/bundle/ or set ISOVALENT_BUNDLE (found ${#c[@]}). See isovalent/docs/subscription.md"
  ISOVALENT_BUNDLE=${c[0]}
fi
[[ -f $ISOVALENT_BUNDLE ]] || die "$ISOVALENT_BUNDLE not found"

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/b"
case $ISOVALENT_BUNDLE in
  *.zip) python3 -I -m zipfile -e "$ISOVALENT_BUNDLE" "$TMP/b" ;;
  *)     tar -xzf "$ISOVALENT_BUNDLE" -C "$TMP/b" ;;
esac
mapfile -t FILES < <(find "$TMP/b" -type f \( -name '*.yaml' -o -name '*.yml' \) ! -name '.*' | sort)   # skip ._* (macOS) and dotfiles
(( ${#FILES[@]} > 0 )) || die "no YAML files in $ISOVALENT_BUNDLE"
echo "bundle: $(basename "$ISOVALENT_BUNDLE") — ${#FILES[@]} YAML files"

# --- the bundle's CiliumConfig: name/namespace must match ours; it must sit alone in its file
mapfile -t CCF < <(grep -l -E '^kind:[[:space:]]*CiliumConfig[[:space:]]*$' "${FILES[@]}" || true)
(( ${#CCF[@]} == 1 )) || die "expected one CiliumConfig in the bundle, found ${#CCF[@]}: ${CCF[*]:-none}"
(( $(grep -c -E '^kind:' "${CCF[0]}") == 1 )) || die "${CCF[0]#"$TMP/b/"} holds more than one object; split it by hand first"
bname=$("${CC[@]}" get "${CCF[0]}" metadata.name); bns=$("${CC[@]}" get "${CCF[0]}" metadata.namespace)
oname=$("${CC[@]}" get "$CILIUMCONFIG" metadata.name); ons=$("${CC[@]}" get "$CILIUMCONFIG" metadata.namespace)
[[ $bname == "$oname" && $bns == "$ons" ]] \
  || die "the bundle's CiliumConfig is $bns/$bname but $CILIUMCONFIG has $ons/$oname: set metadata in $CILIUMCONFIG to match"
missing=$(comm -23 <("${CC[@]}" keys "${CCF[0]}" spec | sort) <("${CC[@]}" keys "$CILIUMCONFIG" spec | sort) | tr '\n' ' ')
[[ -z $missing ]] || echo "NOTE: the bundle's CiliumConfig sets spec keys this kit doesn't: $missing
      Compare ${CCF[0]#"$TMP/b/"} with $CILIUMCONFIG and carry over what Isovalent requires."

# --- 2) feature gates
echo "--- feature gates ($( [[ -f $MATURITY ]] && echo "levels from $MATURITY" || echo "levels from the 1.19 chart; run isovalent/deploy/inspect-clife-image.sh for your build"))"
mat=(); [[ -f $MATURITY ]] && mat=("$MATURITY")
"${CC[@]}" gates "$CILIUMCONFIG" "${mat[@]}" || die "fix the feature gates above first"

# --- 3) mirrors: images in the bundle must be digest-pinned, and every source registry needs a digest mirror
mapfile -t IMGS < <(grep -h -o -E '(image|value):[[:space:]]*"?[a-z0-9.-]+(:[0-9]+)?/[^"[:space:]]+(@sha256:[a-f0-9]{64}|:[A-Za-z0-9._-]+)' "${FILES[@]}" \
  | sed -E 's/^(image|value):[[:space:]]*"?//' | grep -E '/' | sort -u)
echo "--- images referenced by the bundle:"; printf '  %s\n' "${IMGS[@]:-none}"
for i in "${IMGS[@]}"; do [[ $i == *@sha256:* ]] || die "$i is not pinned by digest; imageDigestSources would not apply to it"; done
srcs=$( { grep -h -o -E '^[[:space:]-]*source:[[:space:]]*\S+' "$M"/*.y*ml "$INSTALL_DIR"/openshift/*.y*ml 2>/dev/null | sed -E 's/.*source:[[:space:]]*//; s/"//g' || true
          grep -o -E '"source":"[^"]+"' "$INSTALL_DIR/.openshift_install_state.json" 2>/dev/null | cut -d'"' -f4 || true; } | sort -u)
# repositories that must resolve through a digest mirror: what the operator deploys (listed in the imageset) + the bundle's own
need=$( { printf '%s\n' ${MIRROR_REPOS:-$(grep -h -o -E 'containers\.isovalent\.com/[a-z0-9._-]+' "$REPO"/mirror/imageset-isovalent-*.yaml)};
          printf '%s\n' "${IMGS[@]}" | sed -E 's#@sha256:.*##; s#:[^/:]*$##'; } | { grep -v '^$' || true; } | sort -u)
bad=""
for r in $need; do
  ok=0; for s in $srcs; do [[ $r == "$s" || $r == "$s"/* ]] && ok=1; done
  (( ok )) || bad+="$r "
done
[[ -z $bad ]] || die "no imageDigestSources / ImageDigestMirrorSet entry covers: $bad
  Add them to install-config.yaml (imageDigestSources: - source: <registry or repo> mirrors: [<your mirror>]) before
  'create manifests'. oc-mirror writes the matching mirrors to working-dir/cluster-resources/idms-oc-mirror.yaml."
echo "mirrors: ok — $(echo "$need" | wc -l | tr -d ' ') repositories covered by: $(echo $srcs)"

# --- write: 03-config (ours unless the bundle has one), the bundle, our CiliumConfig in place of theirs
NETF=()
for f in "${FILES[@]}"; do
  grep -q -E '^kind:[[:space:]]*Network[[:space:]]*$' "$f" && grep -q 'operator.openshift.io' "$f" && NETF+=("$f")
done
if (( ${#NETF[@]} > 0 )); then
  grep -q -E 'deployKubeProxy:[[:space:]]*false' "${NETF[@]}" \
    || die "the bundle has its own operator.openshift.io Network config without deployKubeProxy: false"
  echo "CNO config: from the bundle"
else
  [[ -e "$M/cluster-network-03-config.yml" ]] && die "$M/cluster-network-03-config.yml exists — merge 'deployKubeProxy: false' into it by hand"
  cat > "$M/cluster-network-03-config.yml" <<'EOF'
apiVersion: operator.openshift.io/v1
kind: Network
metadata:
  name: cluster
spec:
  deployKubeProxy: false
EOF
fi
n=0
for f in "${FILES[@]}"; do
  n=$((n+1)); out="$M/cluster-network-06-isovalent-$(printf '%03d' $n)-$(basename "$f" | sed -E 's/\.yml$/.yaml/')"
  if [[ $f == "${CCF[0]}" ]]; then sed "s#API_INT_HOST#${API_INT}#g" "$CILIUMCONFIG" > "$out"; else cp "$f" "$out"; fi
done
echo "$n Isovalent manifests written to $M (CiliumConfig from $(basename "$CILIUMCONFIG"), k8sServiceHost=$API_INT)"
grep -q 'openshift.io/cluster-monitoring' "$M"/cluster-network-06-isovalent-* 2>/dev/null \
  || echo "NOTE: the cilium namespace has no openshift.io/cluster-monitoring=true label; monitoring/install.sh scrape asks for it on day 2."
