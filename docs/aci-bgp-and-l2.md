# Cisco ACI configuration for Cilium LoadBalancer services

This guide is for the network team. It covers what to configure in ACI so that:

- **Bare-metal workers** peer over eBGP with their ACI leaves and advertise `LoadBalancer` VIPs (phase 3, `e2e/run.sh lb-bgp`).
- **VM workers** answer ARP for L2-announced VIPs on their bridge domain (phase 2, `e2e/run.sh lb-l2`).

Items marked **[verify]** depend on the APIC release. Check them against the configuration guide for your version.

---

## 1. What Cilium does on the wire

| | Cilium behaviour (open-source BGP control plane, as this kit configures it: 1.20, and Isovalent 1.19) |
|---|---|
| Who peers | Only nodes labelled for BGP (`e2e.cilium.io/bgp=true` in the e2e suite, `lab.cilium.io/lb=bgp` in `examples/phase3-bgp-lb-test.yaml`). |
| Session | eBGP, IPv4 unicast, TCP/179. **Cilium only dials out and never listens**, so the leaf must accept the connection. The source address is the node IP on the interface toward the peer. TTL is 1, so no multihop is needed when the peer is the directly connected SVI. |
| ASNs | The node uses `BGP_LOCAL_ASN` (default 65010) and the leaves use `peerASN` from `BGP_PEERS`. All bare-metal nodes share one ASN. |
| Advertised | Only LoadBalancer VIPs, as `/32` with next hop = node IP. **No pod CIDRs** (VXLAN tunnel mode). Cilium does not install any routes it receives. |
| Which nodes advertise | `externalTrafficPolicy: Cluster` (the default): every BGP node advertises every VIP, which gives ECMP. `Local`: only nodes that host a backend pod advertise. |
| Timers | Hold 9 s / keepalive 3 s (`BGP_HOLD_TIME`/`BGP_KEEPALIVE`). The minimum is 3/1. The open-source BGP control plane has no BFD, so failure detection is the hold timer. Isovalent adds BFD (see "Enterprise BGP and BFD" below). |
| Graceful restart | Enabled, restart time 15 s. A Cilium agent restart keeps the routes on the leaf if the leaf is a GR helper. |
| Auth | Optional TCP-MD5 (`BGP_PASSWORD`). |

## 2. Topology

```
            client EPG / WAN L3Out
                     │  contract (tcp/80,443 → VIPs)
         ┌───────────┴───────────┐
      leaf-101                leaf-102           ← vPC pair, L3Out "k8s-bgp" in tenant VRF
   SVI 10.20.0.2/24        SVI 10.20.0.3/24      ← primary IPs = BGP peer addresses (BGP_PEERS)
          └──── secondary/floating 10.20.0.1 ────┘  ← default gateway of the bare-metal nodes
                 │ vPC (LACP) per node
        bm-1 10.20.0.11   bm-2 10.20.0.12 ...    ← BGP_NODES, ASN 65010, advertise 10.99.0.0/27 /32s
```

**Recommended:** use a **dedicated L3Out for the cluster** and put the bare-metal node subnet *on the L3Out SVI*, not on a bridge domain. A BD's pervasive gateway does not run BGP, so the nodes cannot peer with it. Cisco's *ACI Kubernetes design* white paper (rev. 2.3, Jul 2025) supports only **floating SVI** for this design. A regular SVI on the two leaves also works for a fixed set of leaves.

**Alternative:** keep the nodes' primary interface in an EPG/BD and add a second VLAN interface on each bare-metal node, placed on the L3Out SVI, just for BGP and VIP traffic. This has more moving parts: NMState config per node, the VLAN device must be one of Cilium's devices, and return traffic is asymmetric. Use it only if the node subnet cannot move.

### 2.1 Node side (must match the leaf ports)

The bare-metal nodes get their network config at `oc adm node-image create` time, through NMState in `nodes-config.yaml`. The bond mode must match the vPC policy group (LACP active ↔ `802.3ad`). The VLAN must match the SVI encap: tagged → a VLAN interface on the bond; untagged/access → the IP goes on the bond itself. The default route must point at the SVI **secondary** IP. Example for `bm-1` with a tagged SVI (field names follow the agent-based installer's `hosts[]` schema; **[verify]** with `oc adm node-image create --help` on 4.22):

```yaml
hosts:
- hostname: bm-1
  interfaces:
  - {name: eno1, macAddress: "aa:bb:cc:00:00:01"}
  - {name: eno2, macAddress: "aa:bb:cc:00:00:02"}
  networkConfig:
    interfaces:
    - name: bond0
      type: bond
      state: up
      mtu: 9000                      # = L3Out SVI MTU; Cilium's MTU value stays at the lowest underlay MTU
      link-aggregation:
        mode: 802.3ad                # = LACP active on the vPC policy group
        options: {miimon: "100", lacp_rate: fast}
        port: [eno1, eno2]
      ipv4: {enabled: false}
    - name: bond0.1010               # = SVI encap vlan-1010 (drop this and put the IP on bond0 if the SVI is untagged)
      type: vlan
      state: up
      vlan: {base-iface: bond0, id: 1010}
      ipv4: {enabled: true, dhcp: false, address: [{ip: 10.20.0.11, prefix-length: 24}]}
    routes:
      config:
      - {destination: 0.0.0.0/0, next-hop-address: 10.20.0.1, next-hop-interface: bond0.1010}   # SVI secondary IP
    dns-resolver:
      config: {server: [10.20.0.53]}
```
Nothing BGP-specific runs on the node itself. Cilium opens the sessions from that interface once the node carries the BGP label.

## 3. APIC checklist (bare metal / BGP)

### 3.1 Access policies
1. **VLAN pool** (static allocation) containing the SVI encap VLAN (e.g. `vlan-1010`).
2. **L3 domain** referencing that VLAN pool.
3. **AAEP** for the bare-metal ports, associated with the L3 domain. Also associate the physical domain if the same ports carry EPG VLANs.
4. **vPC interface policy group** per node, with LACP **active** to match an 802.3ad bond on the node, and LLDP on. Bind it to the leaf interface profiles of the ports the node is cabled to.

### 3.2 L3Out `k8s-bgp` (Tenant → Networking → L3Outs)
1. **VRF** = the tenant VRF the clients use. **L3 domain** = the domain from 3.1.
2. **Logical node profile:** the two leaves with unique router IDs. For floating SVI, these are the anchor nodes.
3. **Logical interface profile → SVI** (or floating SVI) on the vPC path:
   - encap `vlan-1010`, mode trunk (802.1Q tagged) or access (untagged), matching the node's bond config
   - Side A `10.20.0.2/24` (leaf-101), Side B `10.20.0.3/24` (leaf-102), **secondary IP `10.20.0.1/24`** (the nodes' gateway)
   - MTU: the same value as the node NIC. Cilium's `MTU` value must stay at the *lowest* underlay MTU (see README).
4. **BGP peer connectivity profile.** Create it under the SVI interface profile so the leaf sources BGP from its SVI IP.
   - **Peer address:** either one profile per node IP (`10.20.0.11/32`, …), or the node subnet `10.20.0.0/24` for *dynamic neighbors*. With dynamic neighbors the leaf only accepts sessions and never dials. That works because Cilium dials out, and new bare-metal nodes then peer without APIC changes. **[verify]** that your release accepts a prefix as the peer address on a floating SVI profile.
   - **Remote AS** = `BGP_LOCAL_ASN` (65010).
   - **Local-AS:** leave empty to use the fabric ASN (System → System Settings → BGP Route Reflector), or set one. Either way, that value is the `asn` part of `BGP_PEERS`.
   - **BGP controls:** none are needed to advertise VIPs. *AS override*, *Disable Peer AS Check* and *Allow Self AS* are only required when nodes must learn each other's routes, e.g. pod CIDRs in native routing. Cisco's design guide calls for them in that case. Leave *Next-hop self* off.
   - **Password** = `BGP_PASSWORD` if set.
   - **BFD:** leave off. Cilium does not run BFD.
5. **BGP timers policy** referenced by the L3Out/VRF: keepalive 3, hold 9 (the session negotiates the lower hold time anyway). Graceful restart **helper** on **[verify the default]**. This lets an agent restart keep the routes.
6. **BGP address family context policy** on the VRF: set **eBGP max ECMP** to at least the number of bare-metal nodes **[verify the default]**. Otherwise only some next hops are installed.
7. **BGP peer prefix policy:** set a max-prefix limit (e.g. 500, action *log* or *restart*) so a misconfigured pool cannot flood the VRF.

### 3.3 External EPG and route control on `k8s-bgp`
| Subnet | Flags | Why |
|---|---|---|
| `BGP_POOL_CIDR` (e.g. `10.99.0.0/27`) | **External Subnets for the External EPG** | Classifies traffic to the VIPs into this EPG so contracts apply. |
| bare-metal node subnet `10.20.0.0/24` | **External Subnets for the External EPG** | Node-sourced traffic (VXLAN, kubelet, API) is classified here. |
| `BGP_POOL_CIDR` | **Import Route Control Subnet** + *Aggregate Import* | Needed only if *Route Control Enforcement: Import* is enabled on the L3Out (it is off by default, so all received routes are accepted). Recommended: enable it and allow only the pool, so a node cannot inject anything else. |

Clients outside the fabric (behind a WAN L3Out) need the VIPs re-advertised. On the **WAN L3Out's** external EPG, add `BGP_POOL_CIDR` with **Export Route Control Subnet** + *Aggregate Export* (transit routing). Also add a contract between the two external EPGs.

### 3.4 Contracts (ACI is allow-list)
| Consumer → Provider | Ports | For |
|---|---|---|
| client EPG → `k8s-bgp` ext EPG | TCP 80, 443 (+ any service ports) | Traffic to the VIPs |
| `k8s-bgp` ext EPG ↔ VM worker EPG | UDP 8472 | Cilium VXLAN between the bare-metal and VM segments |
| same | TCP 4240, ICMP echo | Cilium health |
| same | TCP 4244 | Hubble (relay → agents) |
| `k8s-bgp` ext EPG → VM EPG (masters) | TCP 6443, 22623 | API server; Machine Config Server (new bare-metal nodes fetch ignition) |
| VM EPG (masters) → `k8s-bgp` ext EPG | TCP 10250 | kubelet |
| both directions | TCP 30000-32767 | Only if NodePorts are used across segments |
| both directions | TCP 9100, 9537 | Node metrics (OpenShift monitoring) |
| both directions | TCP 9962-9965 | Cilium agent / operator / Envoy / Hubble metrics, scraped by Prometheus (`monitoring/`) |

For a lab, `vzAny` permit or a *preferred group* on the VRF replaces the table. Keep the client → VIP contract explicit so the `lb-bgp` reachability test means something.

## 4. VM side: L2-announced VIPs (bridge domain settings)

Cilium elects one node per VIP through a Kubernetes Lease, and only that node answers ARP. On failover, the new node sends a **gratuitous ARP**. The fabric must accept and follow that.

| BD / fabric setting | Value | Why |
|---|---|---|
| BD subnet | must contain `L2_POOL_START…STOP` | With *Limit IP Learning to Subnet* on, ACI ignores IPs outside the BD subnets |
| **ARP flooding** | **on** | Otherwise ACI unicasts ARP to the old learned endpoint until it ages out |
| **EP move detection mode** | **GARP based detection** | Moves the VIP to the new node's MAC as soon as the gratuitous ARP arrives |
| IP data-plane learning | default (on) | The VIP shows up as an extra IP on the elected node's MAC |
| **Rogue endpoint control** (System → System Settings → Endpoint Controls) | be aware of it | It quarantines an IP that moves too often (default about 4 moves in 60 s **[verify]**). Repeated failover tests (`lb-l2` L05/L06) can trip it. Space failover runs more than 60 s apart, raise the threshold for the lab, or add the BD to the exception list (APIC 5.2+ **[verify]**). |
| NSX segments (if VMs use NSX) | IP Discovery / SpoofGuard | Can drop the ARP replies for VIPs. Allow the pool range or raise the ARP binding limit. |

`externalTrafficPolicy: Local` is not supported with L2 announcements, and one node carries all traffic for a VIP.

## 5. Verification

**Leaf CLI** (`<vrf>` = `tenant:vrf`):
```
show bgp ipv4 unicast summary vrf <vrf>                    # each bare-metal node Established, PfxRcd = number of VIPs it advertises
show bgp ipv4 unicast neighbors 10.20.0.11 vrf <vrf>       # timers, GR capability, MD5, last error
show ip bgp 10.99.0.1/32 vrf <vrf>                         # one path per bare-metal node
show ip route 10.99.0.1 vrf <vrf>                          # ECMP: one next hop per bare-metal node
show endpoint ip 10.10.50.200                              # L2 VIP: MAC = the elected VM node's NIC
```
**APIC GUI:** Tenant → Networking → L3Outs → `k8s-bgp` → Logical Node Profiles → *node* → Configured Nodes → *leaf* → BGP for VRF → Neighbors.

**Cluster side:** `./e2e/run.sh lb-bgp` (B02 sessions, B04 advertisements, B05/B06 reachability and ECMP, B08 failover), plus:
```
oc get ciliumbgpnodeconfigs -o yaml        # status.bgpInstances[].peers[].peeringState / routeCount
oc -n cilium exec ds/cilium -c cilium-agent -- cilium-dbg bgp peers
oc -n cilium exec ds/cilium -c cilium-agent -- cilium-dbg bgp routes advertised ipv4 unicast
```
Set `BGP_PEER_SHOW` in `e2e/config.env` to a command that prints the leaf's view, e.g. `ssh admin@leaf101 'show ip route vrf TEN:VRF'`. The suite then also checks that the VIP appears on the leaf.

## 6. Troubleshooting

| Symptom | Likely cause |
|---|---|
| Session stays *Idle/Active/Connect* | Peer address is the secondary/floating IP instead of the leaf **primary** SVI IP. VLAN/encap mismatch on the vPC. Remote-AS / local-AS mismatch. MD5 mismatch (leaf log shows an authentication failure). Node not labelled for BGP. The leaf is set to dial a passive Cilium node (Cilium never listens, so the node must be able to reach the leaf on TCP 179). |
| Established but the leaf has no /32 | The Service lacks `lb.cilium.io/mode: bgp`, the pool doesn't select it, or the CiliumBGPAdvertisement selector doesn't match. *Import route control* is enforced without the pool subnet. |
| Leaf has the route but the client can't connect | Contract missing between the client EPG and the `k8s-bgp` external EPG. Pool CIDR not exported on the WAN L3Out. Client's return path. |
| Only one next hop installed | eBGP max ECMP is 1, or the nodes use different ASNs (different AS paths). |
| Some connections reset when a node leaves | Expected. ACI has no resilient ECMP hashing, so flows hashed to the withdrawn next hop are rehashed to another node that has no state for them (Cisco ACI Kubernetes design guide, "Additional notes"). |
| VIP unreachable right after an L2 failover | GARP detection off, ARP flooding off, or rogue endpoint control quarantined the IP. |

## Enterprise BGP and BFD (Isovalent)

This kit keeps using the **open-source BGP control plane** (`bgpControlPlane.enabled`, resources `CiliumBGPClusterConfig` / `CiliumBGPPeerConfig` / `CiliumBGPAdvertisement`). It is Stable in Isovalent 1.19, needs no approval, and is what `e2e/lib/lb.sh` and `examples/phase3-bgp-lb-test.yaml` create. Everything above applies unchanged.

Isovalent also ships its **own BGP control plane** (`enterprise.bgpControlPlane.enabled`, resources `IsovalentBGPClusterConfig`, `IsovalentBGPPeerConfig`, `IsovalentBGPAdvertisement`, `IsovalentBGPNodeConfig`, plus VRFs and policies) and **BFD** (`enterprise.bfd.enabled`, `IsovalentBFDProfile`, `IsovalentBFDNodeConfig`). What that changes for ACI:

| | Effect on the leaf side |
|---|---|
| BFD (feature level **Limited**: needs Isovalent's approval in `enterprise.featureGate.approved`) | Failure detection drops from the 9 s hold timer to BFD intervals (sub-second). Enable BFD on the L3Out's BGP peer (interface/BFD policy) with matching timers. **[verify]** the APIC BFD policy defaults against Isovalent's BFD profile. |
| Enterprise BGP (Stable) | Different CRDs; the wire behaviour in section 1 stays the same (eBGP, dial-out, /32 VIPs). The e2e `lb-bgp` suite does not create the `Isovalent*` objects, so test it by hand or ask for a suite variant. |
| BGP route import (level **Beta**) | Lets nodes install routes they learn from the leaves. Off by default; this design doesn't need it. |

Feature levels are from the 1.19 chart; check your build with `isovalent/deploy/inspect-clife-image.sh`, and the details in Isovalent's BGP documentation (customer login).

Sources: [Cisco ACI Kubernetes design white paper (Calico/Kube-router/Cilium)](https://www.cisco.com/c/en/us/solutions/collateral/data-center-virtualization/application-centric-infrastructure/white-paper-c11-743182.html) · Cilium 1.20.5 docs in this repo: `docs/upstream/cilium-1.20.5/network/bgp-control-plane/`, `network/l2-announcements.rst`, `network/lb-ipam.rst`.
