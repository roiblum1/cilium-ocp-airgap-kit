# shellcheck shell=bash
# 85-conformance: OpenShift's own conformance tests (openshift-tests from the release's tests image), run in a pod in
# the cluster. Default suite openshift/network/third-party, the one meant for third-party CNI plugins. Optional (not in `all`).

conf_pod_script() {
  # the runner pod's script, mounted from a ConfigMap. Settings arrive as env: SUITE REPO ARGS NETWORK_TYPE RELEASE_IMAGE
  # (REPO empty = list mode: list the tests and write the test-image mirror list for MIRROR_TO, run nothing).
  # Disconnected workarounds, each applied only when the previous attempt failed and written to /results/fixes.txt:
  #  1. openshift-tests ignores the cluster's IDMS/ICSP when it extracts the test binaries from the release payload: point
  #     it at the mirrored release (EXTENSIONS_PAYLOAD_OVERRIDE) and rewrite the cached image-references to the mirrors
  #  2. the cluster's extra registry CA (image.config additionalTrustedCA, user-ca-bundle) is trusted through SSL_CERT_DIR
  #  3. ovn-kubernetes-tests-ext panics while it builds its test tree on a cluster without OVN-Kubernetes node annotations
  #     (its tests are OVN-Kubernetes' own, not part of the third-party suite): replaced by an empty extension
  cat <<'EOF'
SA=/var/run/secrets/kubernetes.io/serviceaccount
cat > /tmp/kubeconfig <<K
apiVersion: v1
kind: Config
clusters: [{name: c, cluster: {server: "https://kubernetes.default.svc", certificate-authority: $SA/ca.crt}}]
users: [{name: u, user: {tokenFile: $SA/token}}]
contexts: [{name: c, context: {cluster: c, user: u}}]
current-context: c
K
export KUBECONFIG=/tmp/kubeconfig HOME=/tmp
: > /results/fixes.txt
[ -s /etc/e2e-ca/extra-ca.crt ] && { export SSL_CERT_DIR=/etc/e2e-ca:/etc/pki/tls/certs; echo "trusted the cluster's extra registry CA (SSL_CERT_DIR)" >> /results/fixes.txt; }

# mirror <pullspec>: the first IDMS/ICSP mirror of a digest pullspec (longest source wins), or the pullspec itself
mirror() { python3 - "$1" /config/mirrors.txt <<'P'
import sys
ref, rules = sys.argv[1], [l.split() for l in open(sys.argv[2]) if len(l.split()) == 2]
for src, dst in sorted(rules, key=lambda r: -len(r[0])):
    for sep in ("@", "/"):
        if ref.startswith(src + sep): print(dst + ref[len(src):]); sys.exit()
print(ref)
P
}
rewrite_refs() { python3 - /config/mirrors.txt "$@" <<'P'
import sys, re
rules = sorted((l.split() for l in open(sys.argv[1]) if len(l.split()) == 2), key=lambda r: -len(r[0]))
for f in sys.argv[2:]:
    t = open(f).read()
    def sub(m):
        ref = m.group(0)
        for src, dst in rules:
            for sep in ("@", "/"):
                if ref.startswith(src + sep): return dst + ref[len(src):]
        return ref
    open(f, "w").write(re.sub(r'[A-Za-z0-9.:-]+(/[A-Za-z0-9._-]+)+@sha256:[0-9a-f]{64}', sub, t))
P
}
if [ -n "$RELEASE_IMAGE" ] && [ -s /config/mirrors.txt ]; then
  m=$(mirror "$RELEASE_IMAGE")
  [ "$m" != "$RELEASE_IMAGE" ] && { export EXTENSIONS_PAYLOAD_OVERRIDE=$m; echo "release payload read from its mirror $m (EXTENSIONS_PAYLOAD_OVERRIDE)" >> /results/fixes.txt; }
fi

# an empty extension: bash runs ./info, ./list or ./images from this directory
mkdir -p /tmp/ote-stub && cd /tmp/ote-stub
printf '%s\n' "printf '%s\\n' '{\"apiVersion\":\"v1.1\",\"source\":{\"commit\":\"\",\"build_date\":\"\",\"git_tree_state\":\"\"},\"component\":{\"product\":\"openshift\",\"type\":\"payload\",\"name\":\"ovn-kubernetes\"},\"suites\":[]}'" > info
for c in list images; do echo "echo '[]'" > $c; done

# /results/dry-rc is written once, after the last attempt: the suite reads it as soon as it appears
rc=1
for attempt in 1 2 3; do
  openshift-tests run "$SUITE" --dry-run > /results/tests.txt 2> /results/dry-run.err && { rc=0; break; }
  fixed=0
  refs=$(ls /tmp/.cache/openshift-tests/*/image-references 2>/dev/null)
  if [ -n "$refs" ] && [ -s /config/mirrors.txt ] && grep -q 'failed extracting' /results/dry-run.err && ! grep -q 'rewrote image-references' /results/fixes.txt; then
    rewrite_refs $refs && echo "rewrote image-references to the IDMS/ICSP mirrors" >> /results/fixes.txt && fixed=1
  fi
  if [ "$NETWORK_TYPE" != OVNKubernetes ] && grep -q 'Failed to get info from binary ovn-kubernetes-tests-ext' /results/dry-run.err; then
    for b in /tmp/.cache/openshift-tests/*/ovn-kubernetes-tests-ext; do [ -e "$b" ] && cp /usr/bin/bash "$b" && fixed=1; done
    [ $fixed = 1 ] && echo "replaced ovn-kubernetes-tests-ext (panics without OVN-Kubernetes node annotations; networkType=$NETWORK_TYPE) by an empty extension" >> /results/fixes.txt
  fi
  [ $fixed = 1 ] || break
done
echo $rc > /results/dry-rc
if [ $rc = 0 ] && [ -z "$REPO" ]; then
  openshift-tests images --to-repository "$MIRROR_TO" > /results/images.txt 2> /results/images.err
  # openshift-tests leaves out images the Kubernetes tests still use (5.0.6: pause:3.10.2, used by "Service endpoints
  # latency"): add every registry.k8s.io image of k8s-tests-ext that is missing, tagged the way community-e2e-images is
  k8s=$(ls /tmp/.cache/openshift-tests/*/k8s-tests-ext 2>/dev/null | head -1)
  [ -n "$k8s" ] && "$k8s" images 2>/dev/null | python3 -c '
import json, sys, hashlib, base64, re
to, have = sys.argv[1], open(sys.argv[2]).read()
for i in json.load(sys.stdin):
    reg = i.get("registry", "")
    if not reg.startswith("registry.k8s.io"):
        continue
    ref = "%s/%s:%s" % (reg, i["name"], i["version"])
    h = base64.urlsafe_b64encode(hashlib.sha256(ref.encode()).digest()).decode()[:16]
    tag = "e2e-%d-%s-%s" % (i["index"], re.sub(r"[^a-z0-9]+", "-", ref.lower()).strip("-"), h)
    if tag not in have:
        print("quay.io/openshift/community-e2e-images:%s %s:%s" % (tag, to, tag))
' "$MIRROR_TO" /results/images.txt >> /results/images.txt
elif [ $rc = 0 ]; then
  # shellcheck disable=SC2086
  openshift-tests run "$SUITE" --from-repository "$REPO" --junit-dir /results/junit $ARGS > /results/run.log 2>&1
  echo $? > /results/rc
fi
touch /results/finished
sleep 7200
EOF
}

# conf_cat <file> / conf_exists <file>: read the runner pod's /results
conf_cat()    { kexec "$CONF_NS" openshift-tests cat "/results/$1" 2>/dev/null; }
conf_exists() { kexec "$CONF_NS" openshift-tests test -e "/results/$1" >/dev/null 2>&1; }

# conformance_image → the release's "tests" image (by digest)
conformance_image() {
  [[ -n $CONFORMANCE_IMAGE ]] && { echo "$CONFORMANCE_IMAGE"; return 0; }
  local refs rel
  # standalone clusters: the CVO pod carries the release's image-references (no registry access needed)
  refs=$("$K" -n openshift-cluster-version exec deploy/cluster-version-operator -- cat /release-manifests/image-references 2>/dev/null)
  if [[ -n $refs ]]; then
    python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(next(t["from"]["name"] for t in d["spec"]["tags"] if t["name"]=="tests"))' <<<"$refs" && return 0
  fi
  # hosted clusters (no CVO in the guest): ask the registry, which needs pull access to the release image from this host
  rel=$(jp clusterversion version -o jsonpath='{.status.desired.image}' 2>/dev/null)
  [[ -n $rel ]] && "$K" adm release info --image-for=tests "$rel" 2>/dev/null
}

suite_main() {
  [[ $IS_OCP == 1 ]] || { skip X00 "OpenShift conformance" "not OpenShift (on plain Kubernetes use the upstream e2e/sonobuoy)"; return; }
  local image; image=$(conformance_image)
  [[ -n $image ]] || { skip X00 "OpenShift conformance" "can't find the release's tests image: set CONFORMANCE_IMAGE (oc adm release info --image-for=tests <release image>)"; return; }
  info X00 "tests image" "$image"
  # without mirrored test images the pod only lists the tests and writes the mirror list (artifacts/conformance/images*.txt)
  local mirror_to="${CONFORMANCE_IMAGE_REPO:-${REGISTRY:-<mirror-registry>}/openshift/community-e2e-images}"
  local ns; ns=$(ns_name conformance); CONF_NS=$ns
  local dir="$RUN_DIR/artifacts/conformance" crb="e2e-conformance-$ns"
  mkdir -p "$dir"
  ns_create "$ns"
  # shellcheck disable=SC2064
  trap "[[ \$KEEP_NS == 1 ]] && log 'KEEP_NS=1: keeping $ns and clusterrolebinding $crb' || { ns_delete $ns; \"\$K\" delete clusterrolebinding $crb --ignore-not-found >/dev/null 2>&1; }" EXIT

  # what the pod needs to work disconnected: the cluster's IDMS/ICSP mirrors, its extra registry CA, the release image
  local nt rel cacm
  nt=$(jp network.config.openshift.io cluster -o jsonpath='{.status.networkType}' 2>/dev/null)
  rel=$(jp clusterversion version -o jsonpath='{.status.desired.image}' 2>/dev/null)
  { jp imagedigestmirrorset -o jsonpath='{range .items[*]}{range .spec.imageDigestMirrors[*]}{.source}{" "}{.mirrors[0]}{"\n"}{end}{end}' 2>/dev/null
    jp imagecontentsourcepolicy -o jsonpath='{range .items[*]}{range .spec.repositoryDigestMirrors[*]}{.source}{" "}{.mirrors[0]}{"\n"}{end}{end}' 2>/dev/null
  } | awk 'NF == 2' > "$dir/mirrors.txt"
  cacm=$(jp image.config.openshift.io cluster -o jsonpath='{.spec.additionalTrustedCA.name}' 2>/dev/null)
  { [[ -n $cacm ]] && "$K" -n openshift-config get configmap "$cacm" -o json 2>/dev/null | python3 -I -c 'import json,sys; [print(v.strip()) for v in json.load(sys.stdin).get("data", {}).values()]'
    "$K" -n openshift-config get configmap user-ca-bundle -o jsonpath='{.data.ca-bundle\.crt}' 2>/dev/null; echo
  } | grep -v '^$' > "$dir/extra-ca.crt" || true
  conf_pod_script > "$dir/run-tests.sh"
  info X00 "disconnected inputs" "networkType=${nt:-?}, $(wc -l < "$dir/mirrors.txt" | tr -d ' ') IDMS/ICSP mirror rules, $(grep -c 'BEGIN CERTIFICATE' "$dir/extra-ca.crt" || true) extra CA certificates, test images from ${CONFORMANCE_IMAGE_REPO:-(not set: list mode)}"
  "$K" -n "$ns" create configmap conformance --from-file=run-tests.sh="$dir/run-tests.sh" --from-file=mirrors.txt="$dir/mirrors.txt" \
    --from-file=extra-ca.crt="$dir/extra-ca.crt" >/dev/null || { fail X01 "openshift-tests runner pod created" "could not create ConfigMap conformance"; return; }

  {
    cat <<EOF
apiVersion: v1
kind: ServiceAccount
metadata: {name: conformance, namespace: $ns}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: $crb, labels: {$E2E_LABEL: "true"}}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: conformance, namespace: $ns}]
---
apiVersion: v1
kind: Pod
metadata: {name: openshift-tests, namespace: $ns, labels: {app: openshift-tests}}
spec:
  serviceAccountName: conformance
  restartPolicy: Never
  activeDeadlineSeconds: $(( CONFORMANCE_TIMEOUT + 7200 ))
  volumes:
  - {name: results, emptyDir: {}}
  - {name: config, configMap: {name: conformance}}
  - {name: ca, configMap: {name: conformance, items: [{key: extra-ca.crt, path: extra-ca.crt}]}}
  containers:
  - name: tests
    image: $image
    command: [bash, /config/run-tests.sh]
    env:
    - {name: SUITE, value: "$CONFORMANCE_SUITE"}
    - {name: REPO, value: "$CONFORMANCE_IMAGE_REPO"}
    - {name: ARGS, value: "$CONFORMANCE_ARGS"}
    - {name: NETWORK_TYPE, value: "${nt:-}"}
    - {name: RELEASE_IMAGE, value: "${rel:-}"}
    - {name: MIRROR_TO, value: "$mirror_to"}
    volumeMounts:
    - {name: results, mountPath: /results}
    - {name: config, mountPath: /config}
    - {name: ca, mountPath: /etc/e2e-ca}
$(secctx 4)
EOF
  } > "$dir/runner.yaml"
  kapply < "$dir/runner.yaml" >/dev/null || { fail X01 "openshift-tests runner pod created" "oc apply failed (artifacts/conformance/runner.yaml)"; return; }

  step "X01 openshift-tests: list the tests of $CONFORMANCE_SUITE"
  local phase t0; t0=$SECONDS
  while :; do
    phase=$(jp -n "$ns" pod openshift-tests -o jsonpath='{.status.phase}' 2>/dev/null)
    [[ $phase == Running || $phase == Succeeded || $phase == Failed ]] && break
    if (( SECONDS - t0 > 900 )); then
      fail X01 "openshift-tests runner pod starts" "phase=${phase:-none} after 15 min: $(jp -n "$ns" pod openshift-tests -o jsonpath='{.status.containerStatuses[0].state.waiting.reason} {.status.containerStatuses[0].state.waiting.message}' 2>/dev/null | head -c 300) (tests image not in the mirror?)"
      return
    fi
    sleep 10
  done
  wait_until 1800 15 conf_exists dry-rc || { fail X01 "openshift-tests lists the suite's tests" "no answer after 30 min"; return; }
  conf_cat tests.txt > "$dir/tests.txt"; conf_cat dry-run.err > "$dir/dry-run.err"
  if [[ $(conf_cat dry-rc) != 0 ]]; then
    fail X01 "openshift-tests lists the suite's tests" "suite '$CONFORMANCE_SUITE': $(tail -3 "$dir/dry-run.err" | tr '\n' ' ' | head -c 400)"
    return
  fi
  conf_cat fixes.txt > "$dir/fixes.txt"
  local fx; while IFS= read -r fx; do [[ -n $fx ]] && info X01 "openshift-tests workaround" "$fx"; done < "$dir/fixes.txt"
  local ntests; ntests=$(grep -c '\[sig-' "$dir/tests.txt" || true)
  pass X01 "openshift-tests lists the suite's tests" "$CONFORMANCE_SUITE: $ntests tests"
  metric X01 tests_in_suite "$ntests"

  if [[ -z $CONFORMANCE_IMAGE_REPO ]]; then
    wait_until 600 10 conf_exists finished || true
    # keep only "source destination" lines (openshift-tests also logs to stdout), the format `oc image mirror -f` reads
    conf_cat images.txt | grep -E '^[^ ]+/[^ ]+ [^ ]+/[^ ]+$' > "$dir/images.txt"; conf_cat images.err > "$dir/images.err"
    # the images the network suite's tests use (agnhost, DNS test image, busybox, nginx, pause): 10, ~235 MB for linux/amd64
    grep -E -- '-(agnhost|glibc-dns-testing|busybox|nginx|pause)-' "$dir/images.txt" > "$dir/images-network.txt" || true
    skip X02 "openshift-tests run" "CONFORMANCE_IMAGE_REPO empty: mirror the test images, then set it to $mirror_to. Mirror lists: artifacts/conformance/images.txt (all $(grep -c . "$dir/images.txt" || true) images), images-network.txt ($(grep -c . "$dir/images-network.txt" || true), enough for openshift/network/third-party); see docs/e2e-explained.md, 'Conformance test images'"
    return
  fi

  step "X02 openshift-tests run $CONFORMANCE_SUITE (up to $(( CONFORMANCE_TIMEOUT / 60 )) min)"
  t0=$SECONDS
  local last=""
  until conf_exists finished; do
    if (( SECONDS - t0 > CONFORMANCE_TIMEOUT )); then
      fail X02 "openshift-tests $CONFORMANCE_SUITE completed" "still running after $(( CONFORMANCE_TIMEOUT / 60 )) min (CONFORMANCE_TIMEOUT)"
      conf_cat run.log > "$dir/run.log"; return
    fi
    sleep 60
    local now; now=$(kexec "$ns" openshift-tests sh -c 'grep -E "^(started|passed|failed|skipped|flaky):" /results/run.log 2>/dev/null | tail -1' 2>/dev/null)
    if [[ -n $now && $now != "$last" ]]; then log "  ${now:0:160}"; last=$now; fi
  done
  local dur=$(( SECONDS - t0 )) rc; rc=$(conf_cat rc)
  conf_cat run.log > "$dir/run.log"
  rm -rf "$dir/junit"; mkdir -p "$dir/junit"   # a previous run with the same RUN_ID must not count
  local j; for j in $(kexec "$ns" openshift-tests sh -c 'ls /results/junit 2>/dev/null'); do conf_cat "junit/$j" > "$dir/junit/$j"; done
  metric X02 run_duration "$dur" s

  # summary from the JUnit files: a test that failed and then passed on retry counts as flaky, not failed
  local sum; sum=$(python3 -I - "$dir/junit" <<'PY'
import glob, sys, xml.etree.ElementTree as ET, collections
st = collections.defaultdict(set)
for p in glob.glob(sys.argv[1] + "/*.xml"):
    for tc in ET.parse(p).getroot().iter("testcase"):
        n = tc.get("name", "")
        st[n].add("skip" if tc.find("skipped") is not None else "fail" if tc.find("failure") is not None else "pass")
failed = sorted(n for n, s in st.items() if s == {"fail"})
flaky = sorted(n for n, s in st.items() if "fail" in s and "pass" in s)
passed = sum(1 for s in st.values() if s == {"pass"})
skipped = sum(1 for s in st.values() if s == {"skip"})
isnet = lambda n: "[sig-network]" in n or "[sig-network-edge]" in n
net = [n for n in failed if isnet(n)]
nettotal = sum(1 for n in st if isnet(n))
print(f"passed={passed} failed={len(failed)} flaky={len(flaky)} skipped={skipped}")
print("NET\t" + " | ".join(net[:8]))
print("FAILED\t" + " | ".join(failed[:8]))
print("NNET\t%d" % len(net))
print("NETTOTAL\t%d" % nettotal)
PY
)
  local counts nnet netf allf ntot
  counts=$(sed -n 1p <<<"$sum"); netf=$(sed -n 's/^NET\t//p' <<<"$sum"); allf=$(sed -n 's/^FAILED\t//p' <<<"$sum"); nnet=$(sed -n 's/^NNET\t//p' <<<"$sum"); ntot=$(sed -n 's/^NETTOTAL\t//p' <<<"$sum")
  info X02 "openshift-tests results" "${counts:-no JUnit found} in $(( dur / 60 )) min"
  metric X02 results "${counts:-none}"
  if [[ $rc == 0 ]]; then pass X02 "openshift-tests $CONFORMANCE_SUITE completed without failures" "$counts"
  else fail X02 "openshift-tests $CONFORMANCE_SUITE completed without failures" "rc=$rc ${counts}; first failures: ${allf:-see artifacts/conformance/run.log}"; fi
  if [[ -z $counts ]]; then fail X03 "no [sig-network] test failed" "no JUnit results (artifacts/conformance/run.log)"
  elif [[ ${nnet:-0} == 0 ]]; then pass X03 "no [sig-network] test failed" "${ntot:-?} [sig-network] tests and monitors, none failed (flaky = passed on retry: see X02)"
  else fail X03 "no [sig-network] test failed" "$nnet of ${ntot:-?} [sig-network] tests and monitors failed: $netf"; fi
}
