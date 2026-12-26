# isovalent/packages/bundle/: subscription content, not in git

This folder holds files that come with your Isovalent subscription. Git ignores everything here except this README, because the repository is public. Committing Isovalent's customer-only material would publish it.

| File | Where it comes from | Used by |
|---|---|---|
| The OpenShift manifests bundle (`.tar.gz`, `.tgz` or `.zip`; exactly one) | Isovalent docs portal, "Install on Red Hat OpenShift" for 1.19 (customer login) | `isovalent/deploy/render-isovalent-manifests.sh` (day 0) |
| `feature-maturity.tsv` | written by `isovalent/deploy/inspect-clife-image.sh` from your mirrored operator image | render and day-2 scripts (feature-gate check) |

Carry this folder across the air gap together with the repository and the oc-mirror archive. If you make the repository private, you can stop ignoring it in `.gitignore`.
