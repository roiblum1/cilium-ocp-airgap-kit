#!/usr/bin/env bash
# Verify the bundled packages and unpack the linux-amd64 tools next to this script.
# Run once on the disconnected bastion after copying the repo:  ./packages/unpack.sh
#
#   cilium-<version>.tgz              Cilium Helm chart (1.20.6) (deploy/render-cilium-manifests.sh, deploy/day2-apply-cilium.sh)
#   helm-v3.19.0-linux-amd64.tar.gz   -> ./helm     renders the chart
#   cilium-linux-amd64.tar.gz         -> ./cilium   cilium-cli v0.20.3: connectivity test, perf, sysdump
#   hubble-linux-amd64.tar.gz         -> ./hubble   hubble CLI v1.20.6 (optional)
#
# Refresh them on the connected side with mirror/fetch-cilium-packages.sh (same file names).
set -euo pipefail
cd "$(dirname "$0")"
for f in *.sha256sum; do sha256sum -c "$f"; done
tar xzf helm-v3.19.0-linux-amd64.tar.gz linux-amd64/helm --strip-components=1
tar xzf cilium-linux-amd64.tar.gz cilium
tar xzf hubble-linux-amd64.tar.gz hubble
chmod +x helm cilium hubble
echo "helm:   $(./helm version --short)"
echo "cilium: $(./cilium version --client 2>/dev/null | head -1)"
echo "hubble: $(./hubble version 2>/dev/null | head -1)"
echo "ok — the kit's scripts find these automatically (PKG=$(pwd))"
