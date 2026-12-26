#!/usr/bin/env bash
# CONNECTED side: refresh isovalent/packages/ with the public Isovalent CLIs (linux-amd64 by default).
# Only needed to bump versions; the repo already carries them.
#
#   ./isovalent/mirror/fetch-isovalent-packages.sh
#   CLI_VERSION=v0.20.3-cee.2 HUBBLE_VERSION=v1.19.9-cee.1 ARCH=amd64 ./isovalent/mirror/fetch-isovalent-packages.sh
#
# Not fetched here, because it needs your Isovalent customer login: the OpenShift manifests bundle
# (download it from Isovalent's docs portal into isovalent/packages/bundle/, see isovalent/docs/subscription.md).
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$REPO/packages}
ARCH=${ARCH:-amd64}
CLI_VERSION=${CLI_VERSION:-v0.20.3-cee.2}      # github.com/isovalent/cilium-cli-releases
HUBBLE_VERSION=${HUBBLE_VERSION:-v1.19.9-cee.1} # github.com/isovalent/hubble-releases
mkdir -p "$OUT/bundle"
get() {  # get <repo> <version> <asset>
  local url="https://github.com/isovalent/$1/releases/download/$2/$3"
  curl -fsSL -o "$OUT/$3" "$url" && curl -fsSL -o "$OUT/$3.sha256sum" "$url.sha256sum"
  (cd "$OUT" && sha256sum -c "$3.sha256sum")
}
get cilium-cli-releases "$CLI_VERSION" "cilium-linux-$ARCH.tar.gz"
get hubble-releases "$HUBBLE_VERSION" "hubble-linux-$ARCH.tar.gz"
echo "done: $OUT (cilium-cli $CLI_VERSION, hubble $HUBBLE_VERSION). Update the versions in isovalent/packages/unpack.sh if you changed them."
ls "$OUT"/bundle/*.tar.gz "$OUT"/bundle/*.tgz "$OUT"/bundle/*.zip >/dev/null 2>&1 \
  || echo "REMINDER: download Isovalent's OpenShift manifests bundle into $OUT/bundle/ (customer login)."
