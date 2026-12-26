#!/usr/bin/env bash
# Verify the bundled packages and unpack the linux-amd64 tools next to this script.
# Run once on the disconnected bastion after copying the repo:  ./isovalent/packages/unpack.sh
#
#   cilium-linux-amd64.tar.gz   -> ./cilium   Isovalent cilium-cli v0.20.3-cee.2: connectivity test, perf, sysdump
#   hubble-linux-amd64.tar.gz   -> ./hubble   Isovalent hubble CLI v1.19.9-cee.1 (optional)
#   bundle/                     Isovalent's OpenShift manifests bundle — NOT in git (subscription content, public repo);
#                               copy it there yourself, see isovalent/docs/subscription.md
#
# Refresh the CLIs on the connected side with isovalent/mirror/fetch-isovalent-packages.sh (same file names).
set -euo pipefail
cd "$(dirname "$0")"
for f in *.sha256sum; do sha256sum -c "$f"; done
tar xzf cilium-linux-amd64.tar.gz cilium
tar xzf hubble-linux-amd64.tar.gz hubble
chmod +x cilium hubble
echo "cilium: $(./cilium version --client 2>/dev/null | head -1)"
echo "hubble: $(./hubble version 2>/dev/null | head -1)"
shopt -s nullglob; b=(bundle/*.tar.gz bundle/*.tgz bundle/*.zip)
if (( ${#b[@]} == 1 )); then echo "Isovalent bundle: ${b[0]}"
else echo "NOTE: put Isovalent's OpenShift manifests bundle in isovalent/packages/bundle/ (found ${#b[@]}); isovalent/deploy/render-isovalent-manifests.sh needs it"; fi
echo "ok — for the e2e suite on an Isovalent cluster: export PKG=$(pwd)   (the default packages/ holds the open-source CLIs)"
