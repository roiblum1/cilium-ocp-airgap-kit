#!/usr/bin/env bash
# CONNECTED side: build the open-source Cilium documentation as a browsable offline HTML site.
# docs.cilium.io offers no PDF/HTML download (Read the Docs "downloads" are disabled for the project), and
# docs/upstream/ only holds the .rst sources, so this renders them the way Cilium does: Sphinx inside Cilium's own
# pinned docs-builder image (quay.io/cilium/docs-builder, linux/amd64; on Apple Silicon it runs emulated, ~15-30 min).
#
#   ./docs/build-offline-html.sh                 # version from the docs/upstream/cilium-<version> folder
#   VERSION=1.19.11 ./docs/build-offline-html.sh
#
# Output: docs/upstream/cilium-<version>-html.tar.gz (~30-60 MB). Carry it across, then on the bastion:
#   tar xzf docs/upstream/cilium-<version>-html.tar.gz -C docs/upstream/
#   python3 -m http.server 8000 -d docs/upstream/cilium-<version>-html     # browse http://<bastion>:8000
# (or open index.html directly; search works offline)
# Needs: podman or docker, curl, tar, internet (GitHub + quay.io).
set -euo pipefail
REPO=$(cd "$(dirname "$0")/.." && pwd)
if [[ -z ${VERSION:-} ]]; then
  for d in "$REPO"/docs/upstream/cilium-*/; do [[ $d == *-html/ ]] || { VERSION=$(basename "$d"); VERSION=${VERSION#cilium-}; break; }; done
fi
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "set VERSION=x.y.z"; exit 2; }
ENGINE=${ENGINE:-$(command -v podman || command -v docker)}
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
OUT=$REPO/docs/upstream/cilium-$VERSION-html.tar.gz

echo ">> downloading cilium v$VERSION sources (Sphinx needs the whole tree: examples/, install/, api/ ...)"
mkdir -p "$WORK/src"
curl -fsSL "https://github.com/cilium/cilium/archive/refs/tags/v$VERSION.tar.gz" | tar -xz -C "$WORK/src" --strip-components=1
IMG=$(grep -oE 'quay.io/cilium/docs-builder:[^ ]+' "$WORK/src/Documentation/Makefile" | head -1)
[[ -n $IMG ]] || { echo "docs-builder image not found in Documentation/Makefile"; exit 1; }

echo ">> building HTML with $IMG"
"$ENGINE" run --rm --platform linux/amd64 -v "$WORK/src:/src" -w /src/Documentation \
  -e READTHEDOCS_VERSION="v${VERSION%.*}" "$IMG" sphinx-build -b html -j auto . _build/html

echo ">> packing"
mv "$WORK/src/Documentation/_build/html" "$WORK/cilium-$VERSION-html"
tar -czf "$OUT" -C "$WORK" "cilium-$VERSION-html"
echo "done: $OUT ($(du -h "$OUT" | cut -f1)). See the header of this script for how to open it on the bastion."
