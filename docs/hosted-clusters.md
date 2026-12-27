# Cilium in a hosted cluster (HyperShift / MCE hosted control planes), disconnected

Run open-source Cilium from this kit as the CNI of an OpenShift **hosted cluster**: a cluster whose control plane runs as pods on a hub (multicluster engine, "hosted control planes") and whose workers are bare-metal hosts discovered with the Agent platform. Everything comes from a local mirror.

**Validated (2026-12):**
- **Hub:** OpenShift 5.0.6 (single node plus one worker) with MCE 5.0 and hosted control planes.
- **Hosted cluster:** OpenShift 5.0.6 on the Agent platform. Two bare-metal workers were discovered through `BareMetalHost` (Redfish virtual media), so no manual ISO boot was needed.
- **Result:** Cilium 1.20.6 with kube-proxy replacement. All 20 ClusterOperators of the hosted cluster were Available, and pod, service and route traffic passed across nodes.

Neither Red Hat nor Isovalent supports this setup.

Placeholders used below:

| Placeholder | Meaning |
|---|---|
| `<registry>` | mirror registry `host:port` |
| `<hc-name>` | HostedCluster name. The guest API is `api.<hc-name>.<base-domain>`, routes are `*.apps.<hc-name>.<base-domain>` |
| `<hc-ns>` | namespace of the HostedCluster on the hub; HyperShift puts the control plane in `<hc-ns>-<hc-name>` |
| `<inventory-ns>` | namespace of the InfraEnv, BareMetalHosts and Agents |

CIDRs are examples.

## How a hosted cluster differs from a standalone cluster

| | Standalone (README phases 1–3) | Hosted cluster |
|---|---|---|
| Where Cilium is chosen | `install-config.yaml`, `networkType: Cilium`, day-0 manifests | HostedCluster `spec.networking.networkType: Other`. There are no day-0 manifests; Cilium is applied once the hosted API is up |
| Nodes before the CNI | never visible without it | workers join and stay **NotReady** until Cilium runs (expected) |
| API address for Cilium (`k8sServiceHost`) | `api-int.<cluster>.<domain>` | the **kube-apiserver-proxy** on every worker, `172.20.0.1:6443` by default |
| kube-proxy | `deployKubeProxy: false` in the day-0 CNO manifest | patched in the guest's `network.operator` after install (step 5) |
| `network.config` networkType | `Cilium` | `Other` (the e2e `health` suite accepts it for H05 on a hosted cluster when the Cilium DaemonSet runs) |
| Control plane, CNO | on the masters | pods on the hub, in `<hc-ns>-<hc-name>` |

## Flow

1. Hub prerequisites.
2. Mirror images **and their signatures**.
3. Discovery: InfraEnv with a `registries.d` override → BareMetalHosts → Agents.
4. HostedCluster plus NodePool with `networkType: Other`.
5. In the guest: kube-proxy off, `cilium` namespace, Cilium from this kit.
6. Ingress for `*.apps`.
7. Verify.

## 1. Hub prerequisites

- **MCE with hosted control planes**: `oc -n hypershift get deploy operator`.
- **A StorageClass** for the hosted etcd.
- **Assisted service** (`AgentServiceConfig`):
  - `mirrorRegistryRef`: a ConfigMap with `registries.conf` (mirrors for `quay.io/openshift-release-dev/*` and `registry.redhat.io/*`) and `ca-bundle.crt`;
  - `unauthenticatedRegistries: [<registry>]` if the mirror is anonymous;
  - `osImages`: an RHCOS live ISO served from inside the network.
- **BareMetalHost discovery on a hub without a provisioning network** (e.g. `platform: none`). metal3 starts only once a Provisioning CR exists:
  ```yaml
  apiVersion: metal3.io/v1alpha1
  kind: Provisioning
  metadata:
    name: provisioning-configuration
  spec:
    provisioningNetwork: Disabled
    virtualMediaViaExternalNetwork: true
    watchAllNamespaces: true
  ```
  `oc get co baremetal` must turn Available.
- **DNS:**
  - `api.<hc-name>.<base-domain>` → the hub node(s) serving the NodePorts, or the LoadBalancer.
  - `*.apps.<hc-name>.<base-domain>` → the hosted cluster's workers (step 6).
- **NTP:** if the network has none for the workers, point the InfraEnv's `additionalNTPSources` at one. For the installed workers, add a chrony MachineConfig through the NodePool's `spec.config`.

## 2. Mirror images and signatures

Mirror the OpenShift release payload, the MCE images (the `relatedImages` of the multicluster-engine CSV) and the Cilium images (`mirror/imageset-cilium.yaml`) as usual.

**Then check the signatures.**
- RHCOS 10 / OpenShift 5 nodes accept images from `quay.io/openshift-release-dev` and `registry.redhat.io` only with a valid sigstore signature: `/etc/containers/policy.json`, `sigstoreSigned`.
- When the runtime pulls through a mirror, it looks for the signature as the tag **`<repo>:sha256-<hex>.sig` in the mirror repository**.
- Tools that copy only the images leave those tags behind, and pulls fail with `Source image rejected: A signature was required, but no signature exists`.

Check one image:
```bash
curl -s --cacert <ca.crt> https://<registry>/v2/<repo>/tags/list | tr ',' '\n' | grep -c '\.sig'
```
If the count is 0, carry the signatures across with `mirror/mirror-signatures.py`. It uses only the Python standard library, and copies byte for byte with digest checks on both sides.

```bash
# connected side: build the list (by digest), then fetch
REL=quay.io/openshift-release-dev/ocp-release@sha256:<release-digest>
{ echo "$REL"; oc adm release info -a <pull-secret> --pullspecs "$REL" | awk '$2 ~ /@sha256:/ {print $2}'; } > sig-list.txt
oc get csv -n multicluster-engine <mce-csv> -o jsonpath='{range .spec.relatedImages[*]}{.image}{"\n"}{end}' >> sig-list.txt   # or from your mirroring config
python3 -I mirror/mirror-signatures.py fetch sig-list.txt sigs/ --auth <pull-secret>

# carry sigs/ across, then on the disconnected side (use the same mapping as your IDMS):
python3 -I mirror/mirror-signatures.py push sigs/ --ca <ca.crt> \
  --map quay.io/openshift-release-dev/ocp-release=<registry>/ocp/release \
  --map quay.io/openshift-release-dev/ocp-v5.0-art-dev=<registry>/ocp/release \
  --map registry.redhat.io=<registry>
```
For an image index, the script fetches the signatures of the index and of its `--arch` (default `amd64`) children, because the runtime may verify either. Missing signatures are listed, and the exit code is 1.

## 3. Discovery: InfraEnv, BareMetalHosts, Agents

**Regular OpenShift nodes get a `registries.d` entry from the MCO that enables sigstore attachments for the mirror. The assisted discovery ISO doesn't.** Even with the `.sig` tags mirrored, the discovery agent then fails to pull its own image. On the host, `journalctl -u agent` shows the error from step 2, and `podman pull --log-level=debug` says `Not looking for sigstore attachments: disabled by configuration`. Add the file through the InfraEnv:

```yaml
apiVersion: agent-install.openshift.io/v1beta1
kind: InfraEnv
metadata:
  name: <infraenv>
  namespace: <inventory-ns>
spec:
  cpuArchitecture: x86_64
  pullSecretRef: {name: <pull-secret>}     # a dummy auth for <registry> is enough for an anonymous mirror
  sshAuthorizedKey: <ssh-public-key>
  additionalNTPSources: [<ntp-server>]
  nmStateConfigLabelSelector: {matchLabels: {<label>: <value>}}   # static IPs, optional
  # /etc/containers/registries.d/mirror.yaml with:  docker: {<registry>: {use-sigstore-attachments: true}}
  ignitionConfigOverride: '{"ignition":{"version":"3.1.0"},"storage":{"files":[{"path":"/etc/containers/registries.d/mirror.yaml","mode":420,"overwrite":true,"contents":{"source":"data:text/plain;base64,<base64 of the YAML above>"}}]}}'
```
Create the base64 with `printf 'docker:\n  <registry>:\n    use-sigstore-attachments: true\n' | base64`. Changing the override regenerates the ISO. Hosts that already booted the old ISO need a re-provision, or the same file written into their live system, which is ephemeral.

**BareMetalHosts**, one per worker, labelled for the InfraEnv:
- label `infraenvs.agent-install.openshift.io: <infraenv>`;
- annotations `inspect.metal3.io: disabled` and `bmac.agent-install.openshift.io/hostname: <name>`;
- `bootMode: UEFI`, `automatedCleaningMode: disabled` (keeps metal3 off the data disks), `online: true`;
- `bmc.address: idrac-virtualmedia://<bmc>/redfish/v1/Systems/System.Embedded.1` (or `redfish-virtualmedia://`), with `credentialsName` pointing at a Secret with `username` / `password`;
- `rootDeviceHints` on a stable attribute, e.g. `serialNumber` of the boot disk.

metal3 boots each host into the discovery ISO. Agents appear in `<inventory-ns>`, BMAC approves them. Check the chosen installation disk before the NodePool claims the hosts:
`oc get agents -n <inventory-ns> -o custom-columns=HOST:.spec.hostname,APPROVED:.spec.approved,DISK:.spec.installation_disk_id`

## 4. HostedCluster and NodePool

These are the fields that matter for Cilium and for a disconnected network (HyperShift `v1beta1` API):
```yaml
apiVersion: hypershift.openshift.io/v1beta1
kind: HostedCluster
metadata: {name: <hc-name>, namespace: <hc-ns>}
spec:
  release: {image: <registry>/ocp/release@sha256:<release-digest>}
  networking:
    networkType: Other                       # no OVN-Kubernetes; the CNI comes later
    clusterNetwork: [{cidr: 10.132.0.0/14}]  # = Cilium IPAM pool (step 5)
    serviceNetwork: [{cidr: 172.31.0.0/16}]
  platform: {type: Agent, agent: {agentNamespace: <inventory-ns>}}
  services:                                  # no LoadBalancer on the hub: NodePort
  - service: APIServer
    servicePublishingStrategy: {type: NodePort, nodePort: {address: api.<hc-name>.<base-domain>}}
  - service: OAuthServer
    servicePublishingStrategy: {type: NodePort, nodePort: {address: api.<hc-name>.<base-domain>}}
  - service: Konnectivity
    servicePublishingStrategy: {type: NodePort, nodePort: {address: api.<hc-name>.<base-domain>}}
  - service: Ignition
    servicePublishingStrategy: {type: NodePort, nodePort: {address: api.<hc-name>.<base-domain>}}
  imageContentSources:                       # every mirror the GUEST pulls from, not only the payload
  - {source: quay.io/openshift-release-dev/ocp-release, mirrors: [<registry>/ocp/release]}
  - {source: quay.io/openshift-release-dev/ocp-v5.0-art-dev, mirrors: [<registry>/ocp/release]}
  - {source: registry.redhat.io/multicluster-engine, mirrors: [<registry>/multicluster-engine]}   # MCE addon agents
  additionalTrustBundle: {name: user-ca-bundle}              # ConfigMap in <hc-ns>, key ca-bundle.crt = mirror CA
  configuration:
    image: {additionalTrustedCA: {name: <registry-ca-cm>}}  # ConfigMap in <hc-ns>, one key per registry: "<host>..<port>" = CA
  # plus pullSecret, sshKey, dns.baseDomain, etcd storage, OAuth IdP as usual
```
- **Don't publish a service as `type: None` with a `nodePort:` block.** The CRD rejects it: "nodePort is required when type is NodePort, and forbidden otherwise". Leave such a service out, or give it no `nodePort`.
- **The NodePool** needs `spec.platform.agent.agentLabelSelector` matching the Agents (e.g. `infraenvs.agent-install.openshift.io: <infraenv>`), `management.upgradeType: InPlace` and `replicas`. Extra MachineConfigs (chrony, …) go in `spec.config` as ConfigMaps in `<hc-ns>`.
- **What to expect:** the control plane comes up first, about 2 minutes on the validated hub. Then the NodePool claims the Agents, writes RHCOS and reboots them. The nodes register **NotReady** with no CNI configuration, and their CSRs are approved automatically.

## 5. Cilium in the guest

```bash
oc -n <hc-ns> extract secret/$(oc -n <hc-ns> get hostedcluster <hc-name> -o jsonpath='{.status.kubeconfig.name}') --keys=kubeconfig --to=- > <hc-name>.kubeconfig
export KUBECONFIG=$PWD/<hc-name>.kubeconfig
oc get nodes                              # NotReady is expected here
```

**5.1 kube-proxy off.**
- The HostedCluster API has no field for this: `spec.operatorConfiguration.clusterNetworkOperator` only has `disableMultiNetwork` and `ovnKubernetesConfig`. Patch the guest's operator config directly:
  ```bash
  oc patch network.operator cluster --type=merge -p '{"spec":{"deployKubeProxy":false}}'
  oc -n openshift-kube-proxy get ds        # gone within a minute
  ```
- The patch survives because the hosted-cluster-config-operator (HCCO) owns only some fields of that object. On the validated build those were `defaultNetwork`, `disableNetworkDiagnostics`, `logLevel`, `operatorLogLevel`, `managementState`, `observedConfig` and `unsupportedConfigOverrides`, not `deployKubeProxy`. Check on your version with `oc get network.operator cluster -o json --show-managed-fields`.
- Re-check after every HostedCluster upgrade.

**5.2 Namespace.** It's the same namespace `render-cilium-manifests.sh` writes at day 0. The chart doesn't create it, and `day2-apply-cilium.sh` doesn't either:
```bash
oc apply -f - <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  name: cilium
  annotations:
    openshift.io/node-selector: ""
  labels:
    name: cilium
    openshift.io/run-level: "0"
    openshift.io/cluster-monitoring: "true"
    pod-security.kubernetes.io/enforce: privileged
    pod-security.kubernetes.io/audit: privileged
    pod-security.kubernetes.io/warn: privileged
    security.openshift.io/scc.podSecurityLabelSync: "false"
EOF
```

**5.3 Values.** Copy `examples/hosted-cluster-values.yaml` and edit it. It overrides only:
- **`k8sServiceHost` / `k8sServicePort`:** the guest workers have no `api-int`. HyperShift runs a `kube-apiserver-proxy` static pod (haproxy) on every worker. It listens on `spec.networking.apiServer.advertiseAddress:port` of the HostedCluster (default **`172.20.0.1:6443`**, bound to `lo`) and forwards to the hosted API however that is published. The guest's `kubernetes` Service points at it. Confirm with:
  ```bash
  oc -n default get endpointslice -l kubernetes.io/service-name=kubernetes -o jsonpath='{.items[0].endpoints[0].addresses} {.items[0].ports[0].port}{"\n"}'
  oc debug node/<worker> -- chroot /host ss -ltnp | grep 6443     # haproxy on 172.20.0.1:6443
  ```
  Using it means Cilium needs no DNS and doesn't care how the API is published.
- **IPAM:** `clusterPoolIPv4PodCIDRList` = the HostedCluster's `clusterNetwork`, with mask = hostPrefix.

Everything else (kube-proxy replacement, VXLAN, MTU, `policyCIDRMatchMode: nodes`, Hubble, images from `<registry>`) comes from `deploy/cilium-values-ocp.yaml`.

**5.4 Apply.**
```bash
REGISTRY=<registry> API_INT=172.20.0.1 EXTRA_VALUES=examples/hosted-cluster-values.yaml ./deploy/day2-apply-cilium.sh --diff
REGISTRY=<registry> API_INT=172.20.0.1 EXTRA_VALUES=examples/hosted-cluster-values.yaml ./deploy/day2-apply-cilium.sh --apply
```
- Every image the script prints must start with `<registry>`. `API_INT` only fills the placeholder in the base values; the overlay sets the final value.
- The nodes go Ready within a couple of minutes. The ClusterOperators then settle, and `insights` / `openshift-samples` can take several minutes more (step 8).

## 6. Ingress for `*.apps`

- On the Agent platform, the guest's default IngressController came up as **HostNetwork** (routers bind 80/443 on the workers), because no LoadBalancer is assumed. Check with:
  ```bash
  oc -n openshift-ingress-operator get ingresscontroller default -o jsonpath='{.status.endpointPublishingStrategy.type}{"\n"}'
  ```
- Point `*.apps.<hc-name>.<base-domain>` at the workers that run a router: DNS round robin, or an external load balancer.
- The console and the OAuth redirect (the OAuth server is on the hub NodePort at `api.<hc-name>.<base-domain>`) must both resolve for the browser.
- A Cilium LoadBalancer IP (L2 announcements or BGP, phases 2–3 of the README) in front of the routers should also work, but this validation didn't test it.

## 7. Verify

```bash
oc get nodes -o wide                                                   # all Ready
oc -n cilium exec ds/cilium -c cilium-agent -- cilium-dbg status       # OK, KubeProxyReplacement True, Cluster health N/N
oc get ciliumnodes -o custom-columns=N:.metadata.name,CIDR:.spec.ipam.podCIDRs   # blocks from your clusterNetwork
oc get ds -A | grep -i proxy                                           # nothing
oc get clusterversion; oc get co                                       # Available, all operators settled
oc -n openshift-ingress get pods -o wide                               # routers on the workers
curl -k https://console-openshift-console.apps.<hc-name>.<base-domain>/ -o /dev/null -w '%{http_code}\n'   # 200
```
- The e2e suite runs against the hosted cluster's kubeconfig the same way (`AGENTS.md`).
  - H05 "cluster networkType" accepts `Other` here (the control plane topology is `External` and Cilium runs).
  - `cilium connectivity test` needs the connectivity images from `mirror/imageset-cilium.yaml`.
  - A hosted cluster usually has no StorageClass, so the PVC-backed StatefulSet test (`S07`) SKIPs unless you set `STS_STORAGE_CLASS`.
  - `conformance`: there is no CVO in the guest, so the suite asks the registry for the release's `tests` image (`oc adm release info`). If the bastion can't, set `CONFORMANCE_IMAGE`. OpenShift's `apiserver-incluster-availability` monitor fails on hosted clusters (it wants a management-cluster kubeconfig), so `X02` FAILs for that alone; `X03` is the network verdict.
  - `disruption` drains and (with `DISRUPT_REBOOT=1`) reboots a worker like on any cluster; the NodePool doesn't interfere with a manual cordon.
  - Results from a hosted cluster: [`validation/hosted-cluster/`](validation/hosted-cluster/README.md).
- On the validated cluster, the manual checks passed:
  - pod-to-pod in both directions across nodes;
  - ClusterIP via cluster DNS, balanced to both backends;
  - `kubernetes.default.svc` → kube-apiserver-proxy;
  - pod → other node's IP;
  - the console route.

## 8. Troubleshooting (everything hit during validation)

| Symptom | Cause | Fix |
|---|---|---|
| Discovery host: `agent.service` restarts; `journalctl -u agent`: `Source image rejected: A signature was required, but no signature exists` for a `registry.redhat.io/multicluster-engine/...` image | no `.sig` tags in the mirror, **or** the discovery ISO doesn't look for them (`podman pull --log-level=debug`: `Not looking for sigstore attachments: disabled by configuration`) | step 2 (signatures) **and** step 3 (`ignitionConfigOverride`) |
| Same error on installed nodes for `quay.io/openshift-release-dev/...` | release payload signatures not mirrored | step 2 with the release list |
| HostedCluster rejected: `nodePort is required when type is NodePort, and forbidden otherwise` / `None does not allow any configuration for loadBalancer, nodePort, or route` | a service with `type: None` (often `OIDC`) still has a `nodePort:` block | drop that block or that service |
| Nodes stay NotReady after joining; kubelet reports the network as not ready | expected: `networkType: Other` installs no CNI | step 5 |
| `openshift-kube-proxy` DaemonSet still there / e2e H05 `deployKubeProxy` FAIL | HostedCluster can't set it | step 5.1 patch in the guest |
| `day2-apply-cilium.sh --apply` fails with `namespaces "cilium" not found` | neither the chart nor the script creates the namespace | step 5.2 first |
| Pods can't reach the API, Cilium agent logs time out on the API | `k8sServiceHost` isn't the kube-apiserver-proxy (custom `advertiseAddress`/`port`) | step 5.3 checks |
| MCE addon pods in the guest (`open-cluster-management-agent-addon`) in ImagePullBackOff on `registry.redhat.io/multicluster-engine/...` | the HostedCluster's `imageContentSources` mirrors only the payload | add the MCE mirror (step 4) when you create the cluster; changing it later rewrites the nodes' registries config, so expect a NodePool rollout |
| `insights` / `openshift-samples` unavailable for several minutes after Cilium | transient: insights waits for its service-CA cert; samples finds `registry.redhat.io` unreachable and sets itself `Removed` | wait |

## Automating the Cilium step (design notes, not validated yet)

Three facts make an automatic, GitOps-driven install possible:
1. The hosted API comes up **before** any worker is Ready.
2. Cilium's DaemonSet tolerates the not-ready taint.
3. MCE auto-imports a hosted cluster as a `ManagedCluster` with a klusterlet in **Hosted mode, running on the hub** (namespace `klusterlet-<hc-name>`). A `ManifestWork` in hub namespace `<managed-cluster-name>` is therefore applied to the guest even while it has no Ready node.

Options, in the order we'd try them:
- **ManifestWork next to the HostedCluster** (same Argo CD application, later sync wave).
  - It carries the namespace from 5.2 and the rendered Cilium objects (`helm template` with `deploy/cilium-values-ocp.yaml` plus your overlay).
  - It also carries a partial `network.operator` object with `deployKubeProxy: false`, using the `ServerSideApply` update strategy so only that field is owned.
- **Argo CD on the guest:** register the guest as an Argo CD cluster from the `<hc-name>-admin-kubeconfig` Secret, and sync the same rendered manifests to it.

In both cases, generate the Hubble TLS Secrets once rather than on every render. `helm template` creates new certificates each time, and `day2-apply-cilium.sh` avoids that problem by never re-applying existing Secrets.
