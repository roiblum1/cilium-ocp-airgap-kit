# Validation run: the suites added on 2026-12-27

`conntrack`, `capture`, `refill` and the extended `routes` and `perf`, run on the two clusters that were validated the day before: the [standalone cluster](../2026-12-26-openshift-5.0.6-cilium-1.20.6/README.md) and the [hosted cluster](../2026-12-26-openshift-5.0.6-hosted-cluster-cilium-1.20.6/README.md). Both run OpenShift 5.0.6 with open-source Cilium 1.20.6 on 2 bare-metal nodes. The hosted cluster's nodes have 80 CPUs each; the standalone cluster's have 224 and 80. Host names and IPs are replaced by placeholders.

Data: [`results-standalone.tsv`](results-standalone.tsv), [`metrics-standalone.tsv`](metrics-standalone.tsv), [`results-hosted.tsv`](results-hosted.tsv), [`metrics-hosted.tsv`](metrics-hosted.tsv).

## Result

| Suite | Standalone cluster | Hosted cluster |
|---|---|---|
| conntrack | 4 PASS, `T04` SKIP | 4 PASS, `T04` SKIP |
| capture | 7 PASS | 7 PASS |
| routes | 15 PASS, 1 WARN (`R04`, expected) | 15 PASS, 1 WARN (`R04`, expected) |
| perf | 3 PASS | 3 PASS |
| churn, gateway (re-run, their shared code moved) | 12 PASS and 9 PASS, no FAIL | not run again |
| refill | not run (its nodes also run the hosted cluster) | 6 PASS, 1 WARN, **3 FAIL** |

- **Connections:** 50 pods with 20 connections each. All 1,000 were in Cilium's table on both nodes and still open after 2 minutes. The tables have room for about 1.18 million TCP entries; the fullest held 83,622.
- **`T04`** (connections survive an agent restart) needs `ALLOW_DISRUPTIVE=1` and was not run.
- **`routes`** ran with `EXT_MAX_TIME=20`, because the test client reached the lab through a slow VPN. `R04` and `R05` always use 3 s and run inside the cluster.

### Speed between two pods

| | Standalone, same node | Standalone, different nodes | Hosted, same node | Hosted, different nodes |
|---|---|---|---|---|
| One stream | 10.1 Gbit/s | 19.4 Gbit/s | 11.1 Gbit/s | 22.7 Gbit/s |
| Several streams | 42.2 Gbit/s | 22.5 Gbit/s | 44.0 Gbit/s | 22.7 Gbit/s |
| Requests per second, one connection | 39,523 | 17,591 | 40,225 | 19,607 |
| p99 latency | 36 µs | 92 µs | 32 µs | 56 µs |
| New connections per second | 12,204 | 4,950 | 12,087 | 5,749 |

One stream between two pods on the **same** node is slower than between two nodes, on both clusters. With several streams the same node is faster. We don't know the cause yet.

### Pod starts were slower than the day before on the standalone cluster

`churn` passed, but 40 pods took 12.6 s to start, against 4.7 s on 2026-12-26. On the slower node, requests to set up a new pod waited 2.7 s on average in Cilium's own rate limiter; the day before they did not wait. The limiter adjusts itself to how long earlier requests took, so the same cluster can be faster or slower from day to day. We changed nothing.

## Refill: 219 pods on one node

The node allows 250 pods (`maxPods`, the OpenShift default), so the test used 219 test pods next to the 31 already there, not 500.

| Step | Result |
|---|---|
| Fill the node | all Ready after 102 s |
| Drain | 203 s, all test pods gone |
| IPs released within 90 s (`U03`) | **FAIL** |
| Uncordon, all 219 start at once | all Ready after 209 s (median 123 s per pod) |
| Network of every pod, called from another node | 219 of 219, at the first try |
| Traffic between other nodes meanwhile | 2,598 of 2,598 requests OK |
| Cilium restarts (`U07`) | reported **FAIL**, but there was no restart: a bug in the check, see below |
| IPs released within 90 s after the clean-up (`U08`) | **FAIL**, all free after about 8 minutes |

### Why the IPs were late: Multus ran out of threads

1. OpenShift calls Multus for every pod that starts or stops, and Multus starts the `cilium-cni` program. All of this runs inside the Multus pod.
2. The kubelet allows a pod 4,096 processes and threads (`podPidsLimit`). With 219 pods at once the Multus pod reached that number (`pids.peak` 4096, 12,969 refusals), and Multus crashed with `failed to create new OS thread (errno=11)`. It crashed 5 times: at 14:35 (twice), 14:42 (twice) and 14:46.
3. **Crash while pods start:** the IP that Cilium had already reserved stays reserved for 10 minutes, and the retry takes a new one. After the uncordon the node had **510 of 510 IPs in use** for 219 pods, and 56 attempts were refused because no IP was free.
4. **Crash while pods stop:** the "remove this pod" call to Cilium is lost and never repeated. Cilium's own check for endpoints without a pod runs every 5 minutes and removes them on the second round. All 219 were gone after 8 minutes.

Nothing was lost for good: 10 minutes after the pods were deleted, the node held exactly the IPs of its real pods. What stayed behind is 68 unused network interfaces (`lxc…`) from the interrupted starts; they do no harm.

**What to do:** raise `podPidsLimit` and use a larger IP range per node if you want many pods per node. See [500 pods per node](../../test-coverage.md#500-pods-per-node). We have not tested a higher limit yet.

### Changes to the suite after this run

- `U07` added up the restarts of all Cilium pods. The drain replaced a pod that had old restarts, so the sum went from 10 to 6 and the check failed. It now compares each container with itself.
- `U07` now also checks Multus, and says when it ran out of threads.
- `U08` now also reports when late IPs are finally released, and fails a second time if they never are.

These changes were tested one by one against the cluster, but the complete `refill` suite **has not been run again yet**.
