# Day 45/90 — Kubernetes Production: HPA & Advanced Autoscaling

![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.34.11-326CE5?logo=kubernetes&logoColor=white) ![kind](https://img.shields.io/badge/Cluster-kind-blue) ![NGINX](https://img.shields.io/badge/NGINX-1.27-009639?logo=nginx&logoColor=white) ![Environment](https://img.shields.io/badge/Environment-WSL2-lightgrey)

> **DevOps Winter Arc | Week 7 — Kubernetes Production**  
> **Lab dates:** December 5–7, 2026  
> **Objective:** Automatically scale application Pods based on CPU demand, inspect scaling decisions, configure advanced HPA behavior, and troubleshoot the metrics pipeline.

## 1. Project overview

This lab implements CPU-based Horizontal Pod Autoscaling (HPA) on an existing single-node kind cluster. Instead of copying the reference Minikube implementation, I adapted it to my `kind-opspulse` environment, preserved existing workloads, and isolated the experiment in `day45-lab`.

**Verified results:** CPU utilization peaked at **301%** relative to CPU requests; HPA scaled the application **2 → 4 → 5**; all five Pods became Ready; the Service EndpointSlice expanded from two to five addresses. After the load ended, HPA reported `ScaleDownStabilized`. A later inspection confirmed two Ready replicas. On December 7, a second, timestamped 120-second CPU test verified the advanced policies: **2 → 4 → 5 → 4 → 3 → 2**, with a 30-second scale-up interval and two 60-second scale-down intervals.

| Objective | Evidence / status |
|---|---|
| Inspect cluster and metrics | Verified; Metrics Server initially absent |
| Configure resource requests and limits | Verified in Deployment describe output |
| Configure CPU-based HPA | Verified: min 2, max 5, target 50% |
| Observe CPU-based scale-up | Verified: 2 → 4 → 5 |
| Observe stabilization | Verified: `ScaleDownStabilized` |
| Return to minimum replica count | Two Ready replicas verified on Dec 7; advanced repeat captured all reductions |
| Advanced scaling policies | Completed: configuration and timestamped rate-limited repeat verified |
| HPA vs node autoscaling | Explained conceptually; no node autoscaler provisioned |
| Cleanup | Pending confirmation; instructions provided below |

## 2. Environment and repository structure

| Component | Configuration |
|---|---|
| Platform | WSL2, local kind cluster |
| Cluster / context | `opspulse` / `kind-opspulse` |
| Node | `opspulse-control-plane` |
| Kubernetes server / compatible kubectl | v1.34.11 / v1.34.11 |
| Original kubectl | v1.37.2 (unsupported version skew) |
| Metrics Server | v0.8.1 installation procedure |
| Namespace | `day45-lab` |
| Deployment / HPA / Service | `web-demo` |
| Container | `nginx:1.27` |
| Service | ClusterIP, port 80 → 80 |
| Cloud infrastructure | None provisioned for this lab |

```text
Kubernetes_Production/Day45/
├── README.md
├── manifests/
│   ├── namespace.yaml
│   ├── deployment.yaml
│   ├── service.yaml
│   ├── hpa.yaml
│   └── hpa-advanced.yaml
├── scripts/
│   └── hpa-healthcheck.sh
└── notes/
    ├── hpa-healthcheck-output.txt
    ├── hpa-final-verification.txt
    ├── hpa-live-output.yaml
    ├── deployment-live-output.yaml
    ├── advanced-hpa-watch.txt
    └── advanced-pods-watch.txt
```

Both HPA manifests manage the **same resource**; apply one at a time. Files in `notes/` are diagnostic snapshots, not deployment manifests. Screenshots can be added separately; no screenshot files are assumed to exist.

## 3. Architecture and core concepts

```mermaid
flowchart TD
    P[Application containers] -->|CPU and memory usage| K[Kubelet]
    K -->|Resource metrics| M[Metrics Server]
    M --> A[Metrics API: metrics.k8s.io]
    A --> T[kubectl top]
    A --> H[HPA controller]
    R[CPU requests and HPA target] --> H
    H -->|Update scale subresource| D[Deployment web-demo]
    D --> RS[ReplicaSet]
    RS -->|Create or remove| P
    P -->|Matching labels and readiness| E[EndpointSlice controller]
    E --> S[Service backend information]
    C[In-cluster client] --> V[ClusterIP Service]
    V -->|Data plane routes connections| P
    S -.-> V
```

The arrows illustrate logical information flow, not every network hop. EndpointSlice is API metadata, not a traffic proxy.

| Concept | Role |
|---|---|
| HPA | Adjusts desired replicas using observed metrics |
| Metrics Server | Collects recent resource usage from kubelets; not historical monitoring |
| Metrics API | Exposes CPU/memory metrics to HPA and kubectl top |
| CPU request | Scheduling baseline and utilization denominator |
| CPU limit | Restricts CPU consumption through throttling |
| Memory limit | Can lead to OOM termination if exceeded |
| Deployment | Reconciles desired workload state |
| ReplicaSet | Maintains the required Pod count |
| Service | Stable virtual address and DNS name |
| EndpointSlice | Tracks backend addresses, ports and readiness |

### HPA calculation

```text
CPU utilization (%) = actual CPU usage / CPU request × 100
raw desired replicas = ceil(current replicas × current metric / target metric)
```

The formula is simplified: tolerance, missing metrics, readiness, stabilization, scaling history and rate policies can change the final decision. The configured minimum and maximum constrain active autoscaling.

For a 100m CPU request and 50% target, desired average usage is 50m per Pod. At 200m usage per Pod, utilization is 200%. With two replicas, the raw recommendation is `ceil(2 × 200 / 50) = 8`, capped at five before other constraints. One CPU core equals 1000m; utilization may exceed 100% because it is relative to the request, not the limit.

## 4. Task A — Inspect autoscaling and fix the metrics pipeline

### Initial inspection (read-only)

```bash
kubectl config current-context
kubectl version
kubectl get nodes -o wide
kubectl get hpa -A
kubectl top nodes
kubectl top pods -A
kubectl get deployments -A
kubectl get events -A --sort-by=.lastTimestamp
kubectl get deployment metrics-server -n kube-system
kubectl get apiservice v1beta1.metrics.k8s.io
```

Initial findings: node Ready, no HPA resources, Metrics Server Deployment and APIService not found, `kubectl top nodes` returned `error: Metrics API not available`.

### Issue 1 — kubectl version skew

Initial client v1.37.2 and server v1.34.11 differed by three minor versions. Kubernetes supports kubectl within one minor version of the API server. I used a separate compatible binary instead of overwriting the original client.

```bash
mkdir -p ~/.local/bin
# For x86_64 Linux; use arm64 on aarch64 systems.
ARCH=amd64
curl -fL "https://dl.k8s.io/release/v1.34.11/bin/linux/${ARCH}/kubectl" \
  -o ~/.local/bin/kubectl-1.34
curl -fL "https://dl.k8s.io/release/v1.34.11/bin/linux/${ARCH}/kubectl.sha256" \
  -o ~/.local/bin/kubectl-1.34.sha256
printf '%s  %s\n' "$(cat ~/.local/bin/kubectl-1.34.sha256)" \
  "$HOME/.local/bin/kubectl-1.34" | sha256sum --check
# Continue only if the checksum succeeds.
chmod +x ~/.local/bin/kubectl-1.34
alias kubectl="$HOME/.local/bin/kubectl-1.34"
kubectl version
```

The checksum step is a recommended reproducibility improvement; its execution was not captured in the original terminal evidence. The alias is session-local unless configured persistently.

Verified client and server: `v1.34.11`.

### Issue 2 — Missing Metrics Server

For kind, install the official manifest rather than using a Minikube addon:

```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.8.1/components.yaml
kubectl logs -n kube-system deployment/metrics-server --tail=30
```

### Issue 3 — Kubelet TLS validation failure

Observed error (abbreviated):

```text
Failed to scrape node
x509: cannot validate certificate for 172.18.0.2 because it doesn't contain any IP SANs
Failed probe: metric-storage-ready — no metrics to serve
```

Metrics Server could not authenticate the kubelet certificate when connecting to its IP address. The local-only workaround was to disable kubelet certificate verification:

```bash
kubectl patch deployment metrics-server -n kube-system --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
```

> **Security:** Apply only once, and only when the TLS issue is confirmed in a trusted local lab. HTTPS encryption remains, but server identity verification is bypassed. Production requires correctly issued and trusted kubelet serving certificates. Do not use this flag as a general production fix.

```bash
kubectl rollout status deployment/metrics-server -n kube-system --timeout=180s
kubectl get deployment metrics-server -n kube-system
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl top nodes
kubectl top pods -A
```

Verified output:

```text
metrics-server   1/1   1   1
v1beta1.metrics.k8s.io   kube-system/metrics-server   True
opspulse-control-plane   258m   6%   1155Mi   30%
```

## 5. Task B — Prepare isolated test Deployment

Original imperative implementation:

```bash
kubectl create namespace day45-lab
kubectl create deployment web-demo --image=nginx:1.27 -n day45-lab
kubectl set resources deployment/web-demo -n day45-lab \
  --requests=cpu=100m,memory=64Mi --limits=cpu=300m,memory=128Mi
kubectl describe deployment web-demo -n day45-lab
kubectl top pods -n day45-lab
```

Equivalent reproducible manifests (use instead of the imperative creation commands on a fresh lab):

**`manifests/namespace.yaml`**

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: day45-lab
```

**`manifests/deployment.yaml`**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-demo
  namespace: day45-lab
  labels:
    app: web-demo
spec:
  selector:
    matchLabels:
      app: web-demo
  template:
    metadata:
      labels:
        app: web-demo
    spec:
      containers:
        - name: nginx
          image: nginx:1.27
          ports:
            - containerPort: 80
          resources:
            requests:
              cpu: 100m
              memory: 64Mi
            limits:
              cpu: 300m
              memory: 128Mi
```

`replicas` is omitted so declarative updates do not continually override HPA's desired replica count. The declared container port documents the listener; it does not expose the application by itself.

```bash
kubectl apply -f manifests/namespace.yaml
kubectl apply -f manifests/deployment.yaml
kubectl rollout status deployment/web-demo -n day45-lab
```

Observed: updating resource configuration changed the Pod template, resulting in revision 2 and a rolling update from `web-demo-6bc9bd4d4` (zero replicas) to `web-demo-bb4f4b5c9` (one replica). Initial `kubectl top` returned `metrics not available yet`; a later query reported `0m` CPU and `4Mi` memory. New Pods need metric samples before usage can be displayed.

## 6. Task C — Configure CPU-based HPA

**`manifests/hpa.yaml`**

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: web-demo
  namespace: day45-lab
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: web-demo
  minReplicas: 2
  maxReplicas: 5
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 50
```

```bash
kubectl apply -f manifests/hpa.yaml
kubectl get hpa -n day45-lab
kubectl describe hpa web-demo -n day45-lab
kubectl get deployment,rs,pods -n day45-lab
```

Actual initial HPA result:

```text
NAME       REFERENCE             TARGETS       MINPODS   MAXPODS   REPLICAS
web-demo   Deployment/web-demo   cpu: 0%/50%   2         5         2
```

Event: `SuccessfulRescale — New size: 2; reason: Current number of replicas below Spec.MinReplicas`.

This proves minimum-replica enforcement even with idle CPU. The existing ReplicaSet created another Pod without requiring a new Pod template or ReplicaSet.

## 7. Task D — Service integration and controlled CPU load

**`manifests/service.yaml`**

```yaml
apiVersion: v1
kind: Service
metadata:
  name: web-demo
  namespace: day45-lab
spec:
  type: ClusterIP
  selector:
    app: web-demo
  ports:
    - port: 80
      targetPort: 80
```

```bash
kubectl apply -f manifests/service.yaml
kubectl get svc -n day45-lab
kubectl get endpointslices -n day45-lab -l kubernetes.io/service-name=web-demo
```

Observed ClusterIP: `10.96.109.33`; initial endpoints: `10.244.0.15`, `10.244.0.16`.

### Controlled CPU test

Use separate terminals for watches. Confirm the current context is `kind-opspulse` in every terminal. Use the compatible kubectl binary as necessary.

```bash
# Terminal 1
kubectl get hpa -n day45-lab --watch
# Terminal 2 (separate shell)
kubectl get pods -n day45-lab --watch
```

In terminal 3, use Bash. The following repeatable version selects the current two running lab Pods rather than stale names. Confirm they are both Ready before starting.

```bash
kubectl get pods -n day45-lab -l app=web-demo
mapfile -t PODS < <(kubectl get pods -n day45-lab -l app=web-demo \
  --field-selector=status.phase=Running \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
if [[ ${#PODS[@]} -eq 2 ]]; then
  for pod in "${PODS[@]}"; do
    kubectl exec -n day45-lab "$pod" -- sh -c 'command -v timeout' || break
  done
  # Proceed with the next loop only if both checks succeeded.
fi
```

```bash
if [[ ${#PODS[@]} -eq 2 ]]; then
  for pod in "${PODS[@]}"; do
    kubectl exec -n day45-lab "$pod" -- timeout 90s sh -c 'while :; do :; done' &
  done
  wait
else
  echo 'Expected exactly two running lab Pods; aborting.'
fi
```

The actual experiment targeted `web-demo-bb4f4b5c9-dh2xh` and `web-demo-bb4f4b5c9-hrj2x`. Both had `/usr/bin/timeout` and returned exit code 124 when the 90-second limit elapsed. Combined configured CPU limits of the two stressed containers were 600m. This was artificial CPU activity, not an HTTP throughput benchmark. Do not run it on shared or production applications.

### Actual HPA watch results — December 5

| Observation | CPU utilization | Target | Reported replicas |
|---:|---:|---:|---:|
| 1 | 0% | 50% | 2 |
| 2 | 101% | 50% | 2 |
| 3 | 230% | 50% | 4 |
| 4 | 301% | 50% | 5 |
| 5 | 150% | 50% | 5 |
| 6 | 120% | 50% | 5 |
| 7 | 59% | 50% | 5 |
| 8 | 0% | 50% | 5 |

```mermaid
xychart-beta
    title "Observed HPA CPU utilization by sample"
    x-axis [1,2,3,4,5,6,7,8]
    y-axis "CPU utilization (%)" 0 --> 350
    line [0,101,230,301,150,120,59,0]
    line [50,50,50,50,50,50,50,50]
```

Samples are ordered observations, not equally spaced timestamps. CPU utilization of 301% is approximately consistent with a 300m limit and a 100m request; the exact accounting deviation was not investigated. Watch rows alone cannot reconstruct every controller decision because status, metrics and replica updates may occur at different times.

Verified events:

```text
Normal SuccessfulRescale  New size: 4; reason: cpu resource utilization (percentage of request) above target
Normal SuccessfulRescale  New size: 5; reason: cpu resource utilization (percentage of request) above target
```

The two rescale events were approximately 15 seconds apart. All five Pods became Ready, with zero restarts at that snapshot. Three additional Pods were created by the same ReplicaSet.

| Pod suffix | IP on Dec 5 | Role |
|---|---|---|
| hrj2x | 10.244.0.15 | Original |
| dh2xh | 10.244.0.16 | Original |
| 6244w | 10.244.0.17 | Added by HPA |
| 9c9k2 | 10.244.0.18 | Added by HPA |
| 8npgh | 10.244.0.19 | Added by HPA |

```mermaid
flowchart LR
    subgraph Before[Before load]
        S1[Service] --> P1[Pod 1]
        S1 --> P2[Pod 2]
    end
    subgraph After[After scale-up]
        S2[Same Service] --> Q1[Pod 1]
        S2 --> Q2[Pod 2]
        S2 --> Q3[Pod 3]
        S2 --> Q4[Pod 4]
        S2 --> Q5[Pod 5]
    end
    Before -->|HPA: 2 to 4 to 5| After
```

EndpointSlice expanded from two to five addresses. The stable Service identity avoids clients needing to track individual Pod IPs. Actual request distribution was not measured.

### Stabilization observed

After load ended, all five Pods reported 0m CPU but HPA retained five replicas. `AbleToScale=True / ScaleDownStabilized` explicitly confirmed recent higher recommendations were being retained. The default scale-down stabilization window is 300 seconds unless overridden. It considers recent recommendations rather than starting a simple fixed countdown when the load stops.

| Condition | Observed reason | Interpretation |
|---|---|---|
| AbleToScale=True | ScaleDownStabilized | Recent higher recommendations retained |
| ScalingActive=True | ValidMetricFound | CPU metric calculation succeeded |
| ScalingLimited=True | TooManyReplicas | Recommendation restricted by maximum |

On December 7, two Ready replicas were confirmed. Exact historical scale-down timing and intermediate transitions were not captured.

## 8. Task E — Advanced HPA behavior

**`manifests/hpa-advanced.yaml`**

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: web-demo
  namespace: day45-lab
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: web-demo
  minReplicas: 2
  maxReplicas: 5
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 50
  behavior:
    scaleUp:
      stabilizationWindowSeconds: 0
      selectPolicy: Max
      policies:
        - type: Pods
          value: 2
          periodSeconds: 30
    scaleDown:
      stabilizationWindowSeconds: 120
      selectPolicy: Min
      policies:
        - type: Pods
          value: 1
          periodSeconds: 60
```

```bash
kubectl apply --dry-run=server -f manifests/hpa-advanced.yaml
kubectl diff -f manifests/hpa-advanced.yaml
# Exit code 1 from diff means differences exist; review before applying.
kubectl apply -f manifests/hpa-advanced.yaml
kubectl describe hpa web-demo -n day45-lab
```

| Setting | Default behavior | Advanced lab configuration |
|---|---|---|
| Scale-up stabilization | 0s | 0s |
| Scale-down stabilization | 300s | 120s |
| Scale-up rate | Default policies | At most 2 additional Pods per rolling 30s |
| Scale-down rate | Default policies | At most 1 fewer Pod per rolling 60s |

- **Stabilization** controls recent recommendation history; **policies** control permitted rate of change.
- `Pods` means a fixed replica change; `Percent` means a relative change.
- `Max` selects the policy allowing the largest change; `Min` the smallest; `Disabled` disables a scaling direction. With one policy in each direction, Min and Max have the same effect.
- The advanced values are a local learning design, not universal production tuning. The shorter scale-down stabilization reduces the observation delay, while the one-Pod rate limit makes removal gradual.

### 8.1 Advanced test — baseline and monitoring (December 7)

The live HPA configuration was confirmed before testing: 2 current / 2 desired, CPU 0% / 50%, `AbleToScale=True`, `ScalingActive=True`, and `ScalingLimited=True / TooFewReplicas`. Both existing NGINX Pods were Ready. The earlier Metrics API warnings were historical, not an active failure.

Run each watch in a separate Bash/WSL terminal from the Day45 directory. Use the compatible client alias in each session. Verify `kubectl config current-context` returns `kind-opspulse` before running commands.

**Terminal 1 — HPA watch:**

```bash
cd ~/DevopsLearningJourney/Kubernetes_Production/Day45
alias kubectl="$HOME/.local/bin/kubectl-1.34"
mkdir -p notes
kubectl get hpa web-demo -n day45-lab -w \
  | while IFS= read -r line; do
      printf '%s %s\n' "$(date '+%H:%M:%S')" "$line"
    done \
  | tee notes/advanced-hpa-watch.txt
```

**Terminal 2 — Pod lifecycle watch:**

```bash
cd ~/DevopsLearningJourney/Kubernetes_Production/Day45
alias kubectl="$HOME/.local/bin/kubectl-1.34"
kubectl get pods -n day45-lab -w \
  | while IFS= read -r line; do
      printf '%s %s\n' "$(date '+%H:%M:%S')" "$line"
    done \
  | tee notes/advanced-pods-watch.txt
```

| Command element | Explanation |
|---|---|
| `get hpa web-demo` | Reads the named autoscaler, not all workloads |
| `-n day45-lab` | Limits the operation to the isolated lab |
| `-w` | Streams resource changes after the initial listing |
| `IFS= read -r line` | Reads each output line without stripping whitespace or interpreting backslashes |
| `date '+%H:%M:%S'` | Records the local shell clock when each line is received |
| `printf` | Adds the timestamp to the observation |
| `tee` | Displays and saves output; overwrites the named file on a new run |
| `Ctrl+C` | Stops the local watch; does not delete resources |

### 8.2 Terminal 3 — bounded 120-second CPU test

The actual run used the two existing Pods below. For a future run, obtain fresh names with `kubectl get pods -n day45-lab -l app=web-demo`; confirm both are Ready and `timeout` exists before substituting their names. Do not run on production or shared applications.

```bash
cd ~/DevopsLearningJourney/Kubernetes_Production/Day45
alias kubectl="$HOME/.local/bin/kubectl-1.34"
echo "Load started: $(date '+%F %T')"
kubectl exec -n day45-lab web-demo-bb4f4b5c9-dh2xh \
  -- timeout 120s sh -c 'while :; do :; done' &
kubectl exec -n day45-lab web-demo-bb4f4b5c9-hrj2x \
  -- timeout 120s sh -c 'while :; do :; done' &
wait
echo "Load finished: $(date '+%F %T')"
```

| Element | Purpose |
|---|---|
| `kubectl exec` | Starts a process in the existing container |
| `--` | Separates kubectl options from the container command |
| `timeout 120s` | Bounds the synthetic CPU load to two minutes |
| `sh -c` | Runs the supplied shell program |
| `while :; do :; done` | A busy loop consuming CPU without generating HTTP traffic |
| `&` | Runs both local exec commands concurrently |
| `wait` | Waits for background jobs to finish |
| Exit code `124` | Expected timeout expiration, not evidence of an NGINX crash |

Actual load start: `2026-12-07 06:06:29`; finish: `2026-12-07 06:08:29`. Both commands reported exit code 124. The two stressed containers had a combined configured CPU limit of 600m. New replicas were not directly stressed, so their idle CPU helped reduce the measured average. This experiment validates scaling behavior, not HTTP throughput.

### 8.3 Actual timestamped HPA results

All times below are copied from the terminal clock (timezone not independently established). They are watch receipt times, not exact API-server reconciliation timestamps.

| Time | CPU utilization | Target | Reported replicas |
|---|---:|---:|---:|
| 06:06:06 | 0% | 50% | 2 |
| 06:06:51 | 180% | 50% | 2 |
| 06:07:06 | 300% | 50% | 4 |
| 06:07:21 | 300% | 50% | 4 |
| 06:07:36 | 150% | 50% | 5 |
| 06:08:06 | 120% | 50% | 5 |
| 06:08:36 | 119% | 50% | 5 |
| 06:08:51 | 52% | 50% | 5 |
| 06:09:06 | 0% | 50% | 5 |
| 06:10:51 | 0% | 50% | 5 |
| 06:11:06 | 0% | 50% | 4 |
| 06:11:51 | 0% | 50% | 4 |
| 06:12:06 | 0% | 50% | 3 |
| 06:12:51 | 0% | 50% | 3 |
| 06:13:06 | 0% | 50% | 2 |

```mermaid
xychart-beta
    title "Advanced HPA: actual CPU watch samples"
    x-axis ["06:06:06", "06:06:51", "06:07:06", "06:07:21", "06:07:36", "06:08:06", "06:08:36", "06:08:51", "06:09:06", "06:10:51", "06:11:06", "06:11:51", "06:12:06", "06:12:51", "06:13:06"]
    y-axis "CPU utilization (%)" 0 --> 320
    line [0,180,300,300,150,120,119,52,0,0,0,0,0,0,0]
    line [50,50,50,50,50,50,50,50,50,50,50,50,50,50,50]
```

The two lines represent measured CPU and the 50% target. Sample spacing is categorical, not proportional to elapsed time.

```mermaid
flowchart LR
    A[2 replicas] -->|06:07:06| B[4 replicas]
    B -->|30 seconds| C[5 replicas]
    C -->|Stabilization| D[4 replicas]
    D -->|60 seconds| E[3 replicas]
    E -->|60 seconds| F[2 replicas]
```

### 8.4 Independent Pod lifecycle evidence

| Pod suffix | Created / Pending | Ready | Terminating | Completed |
|---|---|---|---|---|
| `8t69s` | 06:06:51 | 06:06:54 | 06:11:51 | 06:11:51–52 |
| `7sr5c` | 06:06:51 | 06:06:54 | 06:12:51 | 06:12:51–52 |
| `47htf` | 06:07:21 | 06:07:22 | 06:10:51 | 06:10:52 |

All three new Pods reported zero restarts and became Ready in one to three seconds. The two existing Pods had one historical restart each before the test. The new Pods were created by the existing ReplicaSet, and all three were later observed terminating. Repeated watch lines are updates to the same object, not additional Pods.

```mermaid
sequenceDiagram
    participant H as HPA controller
    participant D as Deployment / ReplicaSet
    participant P as Lab Pods
    Note over H,P: CPU load starts 06:06:29
    H->>D: Increase desired capacity
    D->>P: Create 2 Pods at 06:06:51
    Note over H,P: 30 seconds between creation batches
    H->>D: Increase desired capacity again
    D->>P: Create 1 Pod at 06:07:21
    Note over H,P: Load stops 06:08:29; CPU reaches 0% at 06:09:06
    H->>D: Reduce by 1 after stabilization permits
    D->>P: Terminate at 06:10:51
    H->>D: Reduce by 1
    D->>P: Terminate at 06:11:51
    H->>D: Reduce by 1
    D->>P: Terminate at 06:12:51
    Note over H,P: HPA reports 2 replicas at 06:13:06
```

### 8.5 Rate-limit verification and interpretation

| Measurement | HPA watch interval | Pod watch interval | Result |
|---|---|---|---|
| First +2, then +1 | 06:07:06 → 06:07:36 = 30s | 06:06:51 → 06:07:21 = 30s | Consistent with +2 per 30s |
| First to second removal | 06:11:06 → 06:12:06 = 60s | 06:10:51 → 06:11:51 = 60s | Consistent with −1 per 60s |
| Second to third removal | 06:12:06 → 06:13:06 = 60s | 06:11:51 → 06:12:51 = 60s | Consistent with −1 per 60s |
| First zero CPU to first reported reduction | 06:09:06 → 06:11:06 = 120s | First termination 06:10:51 | Consistent with stabilization; not a direct controller timer measurement |

The Pod changes appear 15 seconds before the corresponding reported HPA replica changes. HPA's reported current replica count and the independently watched Pod objects need not update simultaneously. The agreement of the intervals in both watches is strong practical evidence of rate-limited behavior. Exact controller action timestamps and transient `ScaleUpLimit` / `ScaleDownLimit` reasons were not captured in this repeat; do not invent them.

From load start to final HPA report: **6m 37s**. From load stop to final report: **4m 37s**. Peak advanced CPU utilization: **300%**, distinct from the earlier basic test's 301%. The first zero CPU reading arrived 37 seconds after the load ended; metrics are sampled, not instantaneous.

The 120-second stabilization window is a history of recommendations, not a fixed timer beginning at load termination. The rate policies limit changes in rolling windows, not automatic periodic scaling commands. HPA may retain extra capacity or make smaller changes when demand warrants it.

### 8.6 Basic vs advanced experiment comparison

| Property | Basic test (Dec 5) | Advanced test (Dec 7) |
|---|---|---|
| Synthetic load duration | 90s | 120s |
| Peak CPU | 301% | 300% |
| Scale-up | 2 → 4 → 5 | 2 → 4 → 5 |
| Interval between scale-up steps | Approx. 15s from events | 30s in both watches |
| Scale-down stabilization setting | Default 300s | 120s |
| Scale-down sequence | Intermediate steps not captured | 5 → 4 → 3 → 2 |
| Interval between reductions | Not captured | 60s, 60s |
| Final HPA replica count | Later confirmed 2 | 2 observed at 06:13:06 |

**Task E result: completed.** Configuration, CPU-driven scale-up, return to minimum, and gradual rate-limited scale-down are all evidenced. A fresh post-test Deployment readiness check and exact HPA event timestamps are optional additional evidence, not claimed as captured.

### 8.7 Save final evidence (optional additional verification)

```bash
kubectl get hpa web-demo -n day45-lab
kubectl get deployment,pods -n day45-lab
kubectl describe hpa web-demo -n day45-lab
kubectl get endpointslices -n day45-lab -l kubernetes.io/service-name=web-demo
kubectl get events -n day45-lab \
  --field-selector involvedObject.kind=HorizontalPodAutoscaler,involvedObject.name=web-demo \
  --sort-by=.lastTimestamp -o yaml > notes/advanced-hpa-events.yaml
./scripts/hpa-healthcheck.sh 2>&1 | tee notes/advanced-hpa-final-verification.txt
```

The watch logs already exist from the executed `tee` commands. The additional event and final verification files above are suggested, not confirmed present.

## 9. HPA vs VPA vs node autoscaling

| Feature | HPA | VPA | Cluster Autoscaler |
|---|---|---|---|
| Changes | Pod count | Resource requests per Pod | Node capacity/count |
| Typical input | CPU/memory/custom metrics | Resource usage history | Unschedulable Pods and node utilization/constraints |
| Purpose | Application capacity | Resource right-sizing | Infrastructure capacity |

```mermaid
flowchart TD
    A[Application demand increases] --> B[HPA increases desired replicas]
    B --> C{Can scheduler place Pods?}
    C -->|Yes| D[Pods run on existing nodes]
    C -->|No| E[Unschedulable Pods]
    E --> F[Configured node autoscaler evaluates constraints]
    F --> G[Supported infrastructure adds node if feasible]
    G --> D
```

HPA does not provision EC2 nodes. Node autoscaling may help when adding a node can resolve scheduling constraints, but not every Pending Pod is a capacity issue. VPA and CPU-utilization HPA can interact because changing requests changes the utilization denominator. The single-node kind lab demonstrates Pod autoscaling only.

When `maxReplicas` is reached, further demand may cause latency, throttling or request failures. Review workload performance, capacity, resource requests and scaling targets before raising the maximum.

## 10. Production troubleshooting

| Symptom | Investigation | Possible remediation |
|---|---|---|
| Unknown CPU metrics | Metrics API, Metrics Server logs, HPA events | Restore metrics collection; check TLS and aggregation |
| CPU utilization cannot be computed | CPU requests for relevant containers | Configure appropriate requests |
| CPU high, replicas unchanged | HPA target, min/max, tolerance, policies, workload activity | Tune only after understanding constraints |
| New Pods remain Pending | Pod events, allocatable resources, taints, selectors, affinity, PVC/AZ constraints | Resolve placement issue or add capacity when appropriate |
| Frequent scaling changes | Metric noise, stabilization and policies | Tune targets and scaling behavior |
| New Pods not receiving traffic | Service selector, readiness, EndpointSlices | Correct labels/readiness/network configuration |

```bash
kubectl top nodes
kubectl top pods -n day45-lab --containers
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl logs -n kube-system deployment/metrics-server --tail=30
kubectl describe hpa web-demo -n day45-lab
kubectl describe deployment web-demo -n day45-lab
kubectl get pods -n day45-lab -o wide
kubectl describe node opspulse-control-plane
kubectl get events -n day45-lab --sort-by=.lastTimestamp
kubectl get endpointslices -n day45-lab -o yaml
```

### Additional real incident — Pod sandbox recreation and temporary metrics failure (December 7)

The diagnostic output recorded `SandboxChanged` for both surviving Pods, followed by `Pulled`, `Created` and `Started` events. Both containers showed one restart. HPA briefly reported `FailedGetResourceMetric` and `FailedComputeMetricsReplicas` with `the server is currently unable to handle the request (get pods.metrics.k8s.io)`.

The evidence is consistent with cluster recovery; the exact cause of the restart was not independently established. Sandbox recreation explains why the Pod objects retained their names while their network addresses changed.

| Pod suffix | Dec 5 IP | Dec 7 IP |
|---|---|---|
| dh2xh | 10.244.0.16 | 10.244.0.9 |
| hrj2x | 10.244.0.15 | 10.244.0.13 |

Latest verification: Metrics Server 1/1 Ready, HPA `ScalingActive=True / ValidMetricFound`, two Ready Pods, CPU 0m each, memory 7Mi and 6Mi, and EndpointSlice listing both new addresses. Old warnings remained in the event history but did not indicate an ongoing failure at verification time. No Metrics Server reinstall was necessary.

## 11. Diagnostic automation and evidence

The repository contains a read-only Bash diagnostic script, `scripts/hpa-healthcheck.sh`, which checks the expected context, uses the compatible kubectl binary when present, and collects cluster version, metrics, HPA conditions, resource requests, replicas, Pods, Services, EndpointSlices and events.

```bash
chmod +x scripts/hpa-healthcheck.sh
./scripts/hpa-healthcheck.sh 2>&1 | tee notes/hpa-final-verification.txt
kubectl get hpa web-demo -n day45-lab -o yaml > notes/hpa-live-output.yaml
kubectl get deployment web-demo -n day45-lab -o yaml > notes/deployment-live-output.yaml
```

Advanced experiment evidence: [HPA watch](notes/advanced-hpa-watch.txt) and [Pod watch](notes/advanced-pods-watch.txt), captured through `tee` on December 7.

Evidence files: [initial diagnostic output](notes/hpa-healthcheck-output.txt), [final diagnostic output](notes/hpa-final-verification.txt), [live HPA YAML](notes/hpa-live-output.yaml), [live Deployment YAML](notes/deployment-live-output.yaml). These are observed files in the local directory, not independently inspected contents. Review them for sensitive values before publishing. Do not apply live-output snapshots back to the cluster.

### Suggested screenshots (add only genuine captures)

| Suggested filename | Evidence |
|---|---|
| `01-metrics-api-unavailable.png` | Initial missing Metrics API |
| `02-kubelet-tls-error.png` | x509 failure |
| `03-metrics-server-ready.png` | Successful rollout and API availability |
| `04-deployment-resources.png` | CPU/memory requests and limits |
| `05-hpa-scale-up.png` | Actual 2 → 4 → 5 watch output |
| `06-hpa-stabilization.png` | ScaleDownStabilized condition |
| `07-endpointslice-expansion.png` | Five backend addresses |
| `08-advanced-hpa.png` | Verified advanced policy configuration |
| `09-final-verification.png` | Two Ready Pods and recovered metrics |
| `10-advanced-hpa-watch.png` | Timestamped full advanced scaling sequence |
| `11-advanced-pods-watch.png` | Pod creation and termination intervals |
| `12-advanced-load-test.png` | 120-second test and exit code 124 |

## 12. Interview questions and answers

| Question | Answer |
|---|---|
| What does HPA scale? | Desired replica count of a supported workload, such as a Deployment. |
| Why are CPU requests needed? | They provide the denominator for utilization-based CPU metrics. |
| Current vs desired replicas? | Current is reported existing replicas; desired is the target count the controller wants. |
| Can utilization exceed 100%? | Yes; 300m usage relative to 100m request is 300%. |
| Does HPA create Pods directly? | No; workload controllers reconcile the scale change. |
| What happens at maxReplicas? | HPA cannot increase desired replicas beyond the configured maximum. |
| How does stabilization reduce flapping? | It considers recent recommendations rather than reacting immediately to transient changes. |
| What is a scaling policy? | A rate limit on permitted replica changes within a time window. |
| Why might Pods remain Pending? | Scheduling constraints, insufficient resources, storage or placement issues. |
| HPA vs Cluster Autoscaler? | HPA scales application replicas; Cluster Autoscaler adjusts node capacity. |
| What is ScalingLimited=True? | A scaling recommendation is constrained; inspect the reason, e.g. TooFewReplicas or TooManyReplicas. |
| Why did HPA retain five Pods at 0% CPU? | The observed ScaleDownStabilized condition indicates higher recent recommendations were retained. |
| Does Metrics Server replace Prometheus? | No; it exposes recent resource metrics, not comprehensive historical monitoring. |
| Can HPA use custom metrics? | Yes, with suitable custom/external metrics APIs and adapters. |
| Why use a Service with HPA? | Stable discovery and routing to eligible backends while Pod addresses change. |
| What did exit code 124 mean? | The bounded CPU test reached its timeout. |
| Is insecure kubelet TLS production-safe? | No; configure trusted kubelet serving certificates. |

### Project explanation for interviews

I implemented CPU-based autoscaling on a local kind cluster using Kubernetes v1.34.11. I resolved kubectl version skew, installed Metrics Server, diagnosed a kubelet TLS certificate issue and restored the resource metrics pipeline using a local-only workaround. I deployed NGINX with explicit CPU and memory requests and limits, configured HPA for two to five replicas with a 50% CPU target, and ran a bounded 90-second CPU test. HPA reported a peak utilization of 301% and automatically scaled from two to four and then five Pods. I verified EndpointSlice expansion, observed scale-down stabilization and later confirmed the return to two Ready replicas. I also configured advanced scale-up and scale-down rate policies and documented production troubleshooting. I then repeated the experiment for 120 seconds with advanced scaling policies, observed a peak of 300%, and captured the complete 2 → 4 → 5 → 4 → 3 → 2 sequence. Both HPA and Pod watches showed 30 seconds between scale-up batches and 60 seconds between each scale-down step.

## 13. Cleanup and cost safety

After saving evidence, verify the expected context and namespace. Delete only the disposable lab namespace when it is no longer required:

```bash
kubectl config current-context
kubectl get all -n day45-lab
# Execute only after confirming kind-opspulse and that the namespace is disposable.
kubectl --context kind-opspulse delete namespace day45-lab
kubectl --context kind-opspulse get namespace day45-lab
```

A NotFound response after deletion completes is expected. Cleanup has not been verified as of the recorded final inspection. Keep Metrics Server, the kind cluster, OpsPulse, PostgreSQL, Traefik and other existing workloads for later assignments. Do not delete shared or production resources.

No AWS resources were provisioned for this local exercise. On EKS, node autoscaling can launch billable EC2 instances; EKS, load balancers, NAT, public IPv4 and data transfer can incur charges. AWS Budgets alerts are not hard spending caps.

## 14. Completion checklist

- [x] Inspected HPA, Metrics Server and existing cluster.
- [x] Resolved version skew and local kubelet TLS issue.
- [x] Created test Deployment with CPU/memory requests and limits.
- [x] Configured HPA: minimum 2, maximum 5, target 50%.
- [x] Observed CPU-based scaling and captured events.
- [x] Observed scale-down stabilization and later verified two Ready replicas.
- [x] Verified advanced scaling policy configuration.
- [x] Explained node autoscaling and production troubleshooting.
- [x] Saved diagnostic evidence files.
- [x] Completed advanced rate-limited scaling experiment: 30s scale-up interval and 60s scale-down intervals verified in timestamped watches.
- [ ] Review and commit documentation and evidence.
- [ ] Delete only the lab namespace after evidence capture.

## 15. References

- Day 45 assignment: *DevOps Winter Arc — Kubernetes Production: HPA & Advanced Autoscaling*, Tasks A–E, troubleshooting and deliverables.
- [Reference Day 45 lab](https://github.com/manasabitra1989/DevOps-Winter-Arc/tree/main/Week7-Kubernetes-Production/day45-HPA-Advanced-Autoscaling) — adapted from Minikube to kind.
- [Kubernetes HPA documentation (v1.34)](https://v1-34.docs.kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/)
- [Resource management for Pods and containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [Metrics Server](https://github.com/kubernetes-sigs/metrics-server)
- [Kubernetes version skew policy](https://kubernetes.io/releases/version-skew-policy/)
- [EndpointSlices](https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/)
- [Node autoscaling](https://kubernetes.io/docs/concepts/cluster-administration/node-autoscaling/)
- [kind](https://kind.sigs.k8s.io/)

---

**Memory map:** Kubelet measures → Metrics Server collects → Metrics API exposes → HPA decides → Deployment scales → ReplicaSet reconciles → EndpointSlice tracks.

**Day 45 outcome:** Verified local CPU-based autoscaling, resource management, service discovery integration, stabilization and advanced HPA rate-limited scaling (2 → 4 → 5 → 4 → 3 → 2), with real troubleshooting evidence. No cloud infrastructure provisioned.
