# Day 46 — Kubernetes StatefulSets & DaemonSets

> 90 Days of DevOps | Kubernetes Production | Hands-on lab, December 8–9, 2026

## Overview

This lab explores stable workload identity, ordered scaling, node-level coverage, storage lifecycle and automated workload validation. I used an existing local kind cluster and an isolated namespace, rather than deploying cloud infrastructure. NGINX serves as a disposable StatefulSet demonstration; the existing OpsPulse PostgreSQL database is inspected without modification.

## Results at a glance

| Experiment | Observed result |
|---|---|
| StatefulSet initial deployment | 2/2 Ready; sequential ordinal creation |
| Container restart | Same Pod UID and IP; restart count 0 → 1; emptyDir marker retained |
| Pod replacement | Same ordinal name, new UID and IP; marker lost |
| Ordered scaling | 2 → 4 → 2; original two Pod UIDs retained |
| DaemonSet coverage | kindnet, kube-proxy and node-observer each 1/1 Ready |
| Node eligibility | 1 → 0 → 1 without editing node labels |
| Revision history | DaemonSet revision 1 → 2 → 3; original template object reused |
| PostgreSQL | 1/1 Ready; existing 1 Gi PVC Bound |
| Positive smoke test | 19/19 passed, exit 0 |
| Negative smoke test | Missing context rejected, exit 1 |

## Environment

- Debian GNU/Linux 13 (trixie), WSL2; kind context `kind-opspulse`.
- Kubernetes client/server v1.34.11; one Linux amd64 control-plane node, `opspulse-control-plane`.
- Container runtime containerd 2.3.4; lab namespace `day46-lab`.
- NGINX `1.27`, BusyBox `1.36`; existing PostgreSQL `17-alpine`.
- No cloud resources provisioned. This is a single-node educational environment, not a production HA deployment.

## Controller selection

| Feature | Deployment | StatefulSet | DaemonSet |
|---|---|---|---|
| Desired count | Replicas | Replicas | Eligible nodes |
| Identity | Interchangeable Pods | Stable ordinal names | Node coverage |
| Scaling | No ordinal ordering guarantee | OrderedReady by default | Node eligibility |
| Per-replica claim templates | No | Yes | No |
| Typical use | Stateless APIs | Databases, distributed systems | Networking, logs, metrics |

## Architecture

```mermaid
flowchart TD
  subgraph LAB[day46-lab]
    DNS[dns-client] --> H[web-headless / DNS discovery]
    H --> P0[web-stateful-0]
    H --> P1[web-stateful-1]
    STS[StatefulSet web-stateful] -. manages .-> P0
    STS -. manages .-> P1
    P0 --> E0[emptyDir 0]
    P1 --> E1[emptyDir 1]
    DS[DaemonSet node-observer] -. manages .-> OBS[Observer Pod]
  end
  subgraph SYS[kube-system]
    K[kindnet]
    KP[kube-proxy]
    C[CoreDNS]
  end
  DNS -. resolves via .-> C
```

All illustrated Pods run on the same kind node. Headless Service arrows represent discovery rather than virtual-IP forwarding.

## Repository layout

```text
Day46/
├── README.md
├── manifests/
│   ├── namespace.yaml
│   ├── headless-service.yaml
│   ├── statefulset.yaml
│   ├── dns-client.yaml
│   └── daemonset.yaml
├── notes/                 # 24 recorded evidence files
├── scripts/
│   └── healthcheck.sh
└── screenshots/           # Optional genuine terminal captures
```

## Reproduce the lab

Prerequisites: running kind cluster, kubectl compatible with the server, Bash and access to the referenced container images. Commands assume the `Day46` directory and the original context. Adapt the script context and expected counts deliberately if using another cluster.

```bash
kubectl config current-context
kubectl --context kind-opspulse get nodes
kubectl --context kind-opspulse apply -f manifests/namespace.yaml
kubectl --context kind-opspulse apply -f manifests/headless-service.yaml
kubectl --context kind-opspulse apply -f manifests/statefulset.yaml
kubectl --context kind-opspulse -n day46-lab rollout status sts/web-stateful --timeout=180s
kubectl --context kind-opspulse apply -f manifests/dns-client.yaml
kubectl --context kind-opspulse -n day46-lab wait --for=condition=Ready pod/dns-client --timeout=120s
kubectl --context kind-opspulse apply -f manifests/daemonset.yaml
kubectl --context kind-opspulse -n day46-lab rollout status ds/node-observer --timeout=120s
```

### Manifest design

- `namespace.yaml`: isolates disposable resources.
- `headless-service.yaml`: `clusterIP: None`, selector `app: web-stateful`, named HTTP port 80.
- `statefulset.yaml`: two replicas, `serviceName: web-headless`, OrderedReady, RollingUpdate, NGINX readiness probe, CPU request/limit 50m/200m and memory 32Mi/128Mi. An init container writes a hostname-specific index into each independent emptyDir volume.
- `dns-client.yaml`: BusyBox, `sleep infinity`, final `restartPolicy: Always`, no service-account token automount.
- `daemonset.yaml`: Linux node selector, BusyBox heartbeat every 30 seconds, Downward API Pod/node names, non-root UID 1000, default seccomp, read-only root filesystem, no privilege escalation, all capabilities dropped, no hostPath or host networking. CPU request/limit 10m/50m, memory 16Mi/32Mi.

## Experiment 1 — Headless Service and stable DNS

```bash
kubectl -n day46-lab get sts,pods,svc
kubectl -n day46-lab get endpointslices
kubectl -n day46-lab exec dns-client -- nslookup web-headless.day46-lab.svc.cluster.local
for i in 0 1; do
  kubectl -n day46-lab exec dns-client -- wget -qO- -T 5 "http://web-stateful-${i}.web-headless"
done
```

Initially the headless Service had no matching Pods; its EndpointSlice later contained both ready addresses. The individual Pod hostnames resolved correctly and returned `Hello from web-stateful-0` and `Hello from web-stateful-1`. Fourteen observed requests to the shared Service hostname reached Pod 1; this does not establish round-robin behavior or prove the precise client address-selection mechanism.

Evidence: [initial Service](notes/headless-service-initial.txt), [creation watch](notes/statefulset-creation-watch.txt), [DNS verification](notes/statefulset-dns-verification.txt).

## Experiment 2 — Container restart versus Pod replacement

Create a disposable marker and gracefully stop NGINX inside Pod 0:

```bash
kubectl -n day46-lab exec web-stateful-0 -c nginx -- sh -c 'echo "Day 46 - Original Pod temporary data" > /usr/share/nginx/html/experiment.txt'
kubectl -n day46-lab exec web-stateful-0 -c nginx -- nginx -s quit
```

Observe the restart count increasing before checking the marker. Kubelet restarts the container under the Always policy. The StatefulSet controller is not responsible for this container-level restart.

Next, only in the disposable lab, delete the complete Pod and observe a new UID and Ready state:

```bash
kubectl --context kind-opspulse -n day46-lab delete pod web-stateful-0
kubectl --context kind-opspulse -n day46-lab rollout status sts/web-stateful --timeout=180s
kubectl -n day46-lab get pods -o custom-columns='NAME:.metadata.name,UID:.metadata.uid,IP:.status.podIP,RESTARTS:.status.containerStatuses[0].restartCount'
kubectl -n day46-lab exec web-stateful-0 -c nginx -- ls -l /usr/share/nginx/html
```

| Property | Original | Container restart | Pod replacement |
|---|---|---|---|
| Name | web-stateful-0 | Same | Same |
| UID | a8d11b52… | Same | 64abafb9… |
| IP | 10.244.0.15 | Same | 10.244.0.19 |
| Restarts | 0 | 1 | 0 |
| Marker | Present | Retained | Absent |
| index.html | Present | Retained | Regenerated |

The same DNS name resolved to the new IP; HTTP `/` worked and `/experiment.txt` returned the expected 404. Pod 1 retained its UID and IP. ControllerRevision remained 1. The marker's absence demonstrates emptyDir lifecycle, not a failure of StatefulSet identity.

Evidence: [before](notes/pod-identity-before.txt), [restart watch](notes/container-restart-watch.txt), [restart verification](notes/container-restart-verification.txt), [pre-deletion](notes/pod-before-deletion.txt), [replacement watch](notes/pod-recreation-watch.txt), [replacement verification](notes/pod-recreation-verification.txt).

## Experiment 3 — Ordered scaling

Watch Pods in another terminal while scaling:

```bash
kubectl -n day46-lab get pods -l app=web-stateful -w -o wide
```

```bash
kubectl --context kind-opspulse -n day46-lab scale sts/web-stateful --replicas=4
kubectl -n day46-lab rollout status sts/web-stateful --timeout=180s
# Verify all four Ready and individual HTTP responses before scaling down.
kubectl --context kind-opspulse -n day46-lab scale sts/web-stateful --replicas=2
kubectl -n day46-lab rollout status sts/web-stateful --timeout=180s
kubectl -n day46-lab get pods -l app=web-stateful
```

| UTC (Dec 8) | Observed event |
|---|---|
| 16:32:01 | Pod 2 first observed Pending |
| 16:32:05 | Pod 2 Ready; Pod 3 first observed Pending |
| 16:32:08 | Pod 3 Ready |
| 16:33:37 | Pod 3 terminating |
| 16:33:39 | Pod 2 terminating |
| 16:33:40 | Final observed Pod 2 completion transition |

Observed scale-up window: seven seconds. Termination watch window: three seconds, not a precise measurement of final API deletion or application downtime. All four HTTP endpoints worked at peak; endpoints returned to two after scale-down. Pods 0 and 1 retained their UIDs. Revision remained 1.

Evidence: [baseline](notes/ordered-scaling-before.txt), [watch](notes/ordered-scaling-watch.txt), [scale-up](notes/ordered-scale-up.txt), [scale-down](notes/ordered-scale-down.txt).

## Experiment 4 — DaemonSets and node eligibility

```bash
kubectl get ds -A -o wide
kubectl -n kube-system describe ds kindnet
kubectl -n kube-system describe ds kube-proxy
kubectl get nodes -L kubernetes.io/os,kubernetes.io/arch
kubectl -n day46-lab logs -l app=node-observer --tail=5
```

kindnet provides Pod networking; kube-proxy configures Service forwarding. Both system agents used host networking and broad Exists tolerations. The custom observer did not require host networking, host volumes or explicit template tolerations. Kubernetes may add standard DaemonSet Pod tolerations automatically. Downward API injected the actual Pod and node names. Heartbeat logs indicate script execution, not measured node health.

Change only the disposable DaemonSet selector, not the node:

```bash
kubectl --context kind-opspulse -n day46-lab patch ds node-observer --type=merge -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/os":"windows"}}}}}'
kubectl -n day46-lab get ds,pods
# Observe zero desired/current/ready and no observer Pod before restoring.
kubectl --context kind-opspulse apply -f manifests/daemonset.yaml
kubectl -n day46-lab rollout status ds/node-observer --timeout=120s
```

| Stage | Selector | Desired/current/ready | Pod | Revision |
|---|---|---|---|---|
| Initial | linux | 1/1/1 | node-observer-shg95 | 1 |
| Excluded | windows | 0/0/0 | None | 2 |
| Restored | linux | 1/1/1 | node-observer-m5ccv | 3 |

The controller reused `node-observer-77948f56bf` (original revision 1) as revision 3; the other object `node-observer-76f577d5bb` remained revision 2. A DaemonSet with no eligible nodes needs no Pods; a Deployment with replicas=1 and no matching nodes would typically have an unschedulable Pending Pod.

Runtime `id` confirmed UID 1000, but GID 0 remained because runAsGroup was not set. Explicit non-root GID and graceful signal handling are future improvements. The old observer displayed Error during intentional termination; the exact exit code was not captured. No ongoing failure was observed.

Evidence: [inspection](notes/daemonset-inspection.txt), [baseline](notes/daemonset-eligibility-before.txt), [watch](notes/daemonset-eligibility-watch.txt), [excluded](notes/daemonset-node-excluded.txt), [restored](notes/daemonset-eligibility-restored.txt).

## Experiment 5 — Existing OpsPulse PostgreSQL (read-only)

```mermaid
flowchart TD
  S[Headless Service db :5432] --> P[postgres-0]
  P --> M[/var/lib/postgresql/data/]
  M --> PVC[postgres-data-postgres-0 / 1 Gi RWO]
  PVC --> PV[Bound HostPath PV]
  SC[standard StorageClass] -. local-path provisioning .-> PV
  PV --> N[opspulse-control-plane local storage]
```

| Configuration | Observed value |
|---|---|
| Namespace / StatefulSet | opspulse / postgres |
| Ready | 1/1 |
| Service | db, ClusterIP None, TCP 5432 |
| Claim template | postgres-data |
| PVC | postgres-data-postgres-0, Bound, 1 Gi, RWO |
| Provisioner | rancher.io/local-path |
| Binding | WaitForFirstConsumer |
| Retention | whenDeleted Retain; whenScaled Retain |
| PV reclaim | Delete |
| Storage topology | HostPath with node affinity to opspulse-control-plane |

The embedded claim template showed Pending, whereas the actual generated claim was Bound. Retention policy governs claim deletion on StatefulSet deletion/scale-down; reclaim policy governs the released volume. RWO means read-write mounting by one node, not necessarily one Pod. Node-local storage is not portable or replicated. No database restart, deletion, SQL persistence test, backup or HA test was performed.

Evidence: [PostgreSQL inspection](notes/postgres-statefulset-inspection.txt).

## Experiment 6 — Automated smoke tests

```bash
bash -n scripts/healthcheck.sh
KUBECTL="$HOME/.local/bin/kubectl-1.34" ./scripts/healthcheck.sh
```

Use `KUBECTL=kubectl` if the PATH binary is compatible. Interactive aliases are not normally inherited by scripts.

| Check group | Passed |
|---|---:|
| Environment | 2/2 |
| StatefulSet | 4/4 |
| Service / EndpointSlice | 2/2 |
| DNS / HTTP | 5/5 |
| Custom DaemonSet | 4/4 |
| System DaemonSets | 2/2 |
| Total | **19/19** |

```text
Passed checks: 19
Failed checks: 0
Total checks:  19
RESULT: ALL HEALTH CHECKS PASSED
Healthcheck exit code: 0
```

Negative test (does not modify the real kubeconfig):

```bash
KUBECONFIG=/dev/null KUBECTL="$HOME/.local/bin/kubectl-1.34" ./scripts/healthcheck.sh
```

Observed: `[FAIL] Unexpected context:` and exit code 1. The intentional failure verifies the context guard, not every possible failure branch. The script is tailored to this single-node lab; it has not been integrated into CI/CD. When piping through tee, capture `${PIPESTATUS[0]}` immediately to obtain the script's exit code.

Evidence: [positive test](notes/healthcheck-results.txt), [negative test](notes/healthcheck-negative-test.txt).

## Troubleshooting and lessons learned

| Observation | Investigation and outcome |
|---|---|
| Client/server version mismatch | Used matching v1.34.11 kubectl binary |
| Empty EndpointSlice | Service existed before matching Pods; populated after deployment |
| Diagnostic Pod Completed | sleep 3600 exited successfully; recreated with sleep infinity |
| Diagnostic Pod Unknown after interruption | Actual phase Failed, exit 255, no Pod IP; other workloads restarted around same time. Exact cause unconfirmed; changed restartPolicy to Always and recreated client |
| HTTP 404 after Pod replacement | Expected loss of emptyDir marker; index regenerated by init container |
| DaemonSet 0/0/0 | Intentional selector mismatch; restored manifest |
| kube-proxy command not found in WSL | Container command was mistaken for local command; inspect with kubectl instead |

Evidence: [environment](notes/initial-environment.txt), [recovery before](notes/morning-recovery-before.txt), [recovery after](notes/morning-recovery-after.txt).

For troubleshooting: inspect controller desired/ready status, Pod events and logs, selectors, node capacity, taints/tolerations, PVC binding, and EndpointSlices. Use `kubectl logs --previous` for a restarted container when previous logs remain available. Do not delete a database Pod or PVC as a first diagnostic action.

## Interview questions

1. **Why use StatefulSet?** Stable ordinal identities, predictable discovery and optional per-replica storage.
2. **Does a StatefulSet guarantee a fixed IP?** No; the hostname can remain stable while IP and UID change.
3. **What does OrderedReady do?** Normal scale-up waits for lower ordinals to be Ready; scale-down proceeds in reverse order.
4. **What is a headless Service?** A Service without virtual ClusterIP; DNS discovers backend addresses.
5. **Does emptyDir survive restart?** Container restart within a Pod, yes; deletion of the Pod, no.
6. **Who heals a container versus a Pod?** Kubelet restarts containers; workload controllers replace missing Pods.
7. **What are volumeClaimTemplates?** Templates for per-ordinal PVCs.
8. **What is RWO?** Read-write mounting by a single node, potentially multiple Pods on that node.
9. **Retention versus reclaim?** Claim lifecycle versus released-volume lifecycle.
10. **Why DaemonSet has no replicas field?** Desired count derives from eligible nodes.
11. **Can DaemonSet desired count be zero?** Yes, if no nodes qualify.
12. **Selector versus toleration?** Selector requires matching labels; toleration allows matching taints but does not guarantee scheduling.
13. **What is Downward API?** Exposes selected Pod metadata and runtime fields to containers.
14. **What is ControllerRevision?** Historical workload configuration used by StatefulSet and DaemonSet controllers.
15. **Does a PVC guarantee database HA?** No; replication, backups and failover are separate concerns.

## Evidence and limitations

The notes directory contains the recorded experimental evidence. Screenshots are optional supporting captures; no synthetic terminal evidence is used. Exact Pod IPs are historical observations, not fixed configuration. Multi-node coverage, database durability under node loss, CI integration and all failure branches were not tested. The negative test validates missing-context handling only.

## Cleanup (after collecting evidence)

Delete only the disposable namespace, never the existing OpsPulse or system workloads:

```bash
kubectl --context kind-opspulse get namespace day46-lab
kubectl --context kind-opspulse delete namespace day46-lab --wait=true --timeout=180s
kubectl --context kind-opspulse get namespace day46-lab
kubectl --context kind-opspulse -n opspulse get sts,pvc
kubectl --context kind-opspulse get ds -n kube-system
```

Expected: lab namespace NotFound and existing database/system resources intact. Cleanup is pending at the time of this documentation.

## References

- [Day 46 reference lab](https://github.com/manasabitra1989/DevOps-Winter-Arc/tree/main/Week7-Kubernetes-Production/day46-StatefulSets-DaemonSets)
- [Kubernetes StatefulSets](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [Kubernetes DaemonSets](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/)
- [Kubernetes Volumes](https://kubernetes.io/docs/concepts/storage/volumes/)
- [Kubernetes Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)

**Key takeaway:** StatefulSets preserve logical identity; persistent storage preserves data independently of Pod lifetime; DaemonSets reconcile eligible node coverage. Automated checks make these operational expectations repeatable.
