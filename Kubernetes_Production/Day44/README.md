# DevOps Winter Arc — Day 44 | Kubernetes Ingress & Traffic Management

> Hands-on learning journal • 4 December 2026 • Local kind cluster on WSL2 • HTTP, HTTPS, Helm, Traefik, TLS and systematic troubleshooting

## Contents

- [Learning objectives and evidence](#learning-objectives-and-evidence)
- [Task A — Architecture and networking fundamentals](#task-a--architecture-and-networking-fundamentals)
- [Task B — Cluster inspection and recovery](#task-b--cluster-inspection-and-recovery)
- [Helm fundamentals and controller installation](#helm-fundamentals-and-controller-installation)
- [Task C — Applications and Service discovery](#task-c--applications-and-service-discovery)
- [Task D — HTTP Ingress](#task-d--http-ingress)
- [Task E — TLS and HTTPS](#task-e--tls-and-https)
- [Task F — Troubleshooting playbook](#task-f--troubleshooting-playbook)
- [Task G — Interview revision](#task-g--interview-revision)
- [Task H — Evidence, safety and reproducibility](#task-h--evidence-safety-and-reproducibility)

## Learning objectives and evidence

The Day 44 assignment covers Ingress, IngressClass, controller reconciliation, HTTP host/path routing, TLS termination, Service mapping and DNS/TLS/backend troubleshooting. The assignment permits a design-only submission if a compatible controller is unavailable. I went further and implemented the complete local lab, preserving my existing OpsPulse project.

| Item | Observed result |
|---|---|
| Cluster / context | kind `opspulse` / `kind-opspulse` |
| Kubernetes client and server | v1.34.11 after compatibility fix |
| Node | `opspulse-control-plane`, Ready, single node |
| Helm release | `traefik`, revision 1, deployed |
| Chart / application | 43.0.0 / Traefik v3.8.0 |
| Controller Service | ClusterIP 10.96.1.182, ports 80 and 443 |
| IngressClass | `traefik`, controller `traefik.io/ingress-controller` |
| Applications | frontend 2/2, backend 2/2; four Pods, zero restarts at inspection |
| Internal Service tests | Both HTTP 200 |
| HTTP Ingress tests | Three expected 200 responses, two expected 404 responses |
| HTTPS tests | HTTP/2 200 for frontend, backend and backend prefix |
| Certificate validation | OpenSSL verification 0 (ok), hostname verified |
| TLS protocol / cipher | TLS 1.3 / TLS_AES_128_GCM_SHA256 |
| Existing OpsPulse | Application and PostgreSQL remained 1/1 Ready at latest inspection |
| Mock interview | 15/15 correct (submitted assessment) |
| AWS resources | None required or provisioned as part of this local lab |

**Scope:** Tasks A–E are demonstrated. Task F includes observed incidents and additional proposed exercises, not all executed. Task G includes theory and a completed mock assessment. AWS EKS and Gateway API are interview extensions, not deployments. This is a single-node learning environment, not a production-ready or highly available deployment.

## Task A — Architecture and networking fundamentals

### The problem Ingress solves

A Kubernetes Service provides a stable logical address for changing Pods. A ClusterIP Service is intended for cluster-internal connectivity. Publishing every HTTP application through a separate cloud load balancer may increase costs and configuration overhead. Ingress lets applications share an HTTP(S) entry point and select backends by host or path.

| Component | Responsibility | Memory trick |
|---|---|---|
| Ingress | API object containing HTTP(S) routing rules | Rule book |
| Ingress Controller | Watches API resources and implements routing through a proxy or external load balancer | Traffic director |
| IngressClass | Identifies the intended controller implementation | Controller selection |
| Service | Stable logical backend, port and selector | Stable address |
| EndpointSlice | Endpoint addresses, ports and readiness conditions | Backend directory |
| CoreDNS | Resolves cluster DNS names | Internal phone book |
| Deployment | Desired replica count and rollout management | Application manager |
| ReplicaSet | Maintains desired Pods | Replica keeper |

An Ingress object alone does not route any traffic. Kubernetes can store it without a controller. IngressClass is cluster-scoped; Ingress, Services, Pods and TLS Secrets are namespaced. The controller uses its ServiceAccount and RBAC to watch relevant API resources and reconcile its routing configuration as resources change. It is not necessary to restart the controller after every Ingress change.

### Production conceptual traffic flow

```mermaid
flowchart TD
  C[Client] -. DNS lookup .-> DNS[DNS resolver / record]
  DNS -. Address returned .-> C
  C --> LB[External load balancer or ingress entry point]
  LB --> IC[Ingress controller / data plane]
  I[Ingress rules and class] -. Configuration .-> IC
  S[Service and EndpointSlices] -. Backend discovery .-> IC
  T[TLS Secret or certificate reference] -. Certificate .-> IC
  IC --> P1[Ready frontend Pods]
  IC --> P2[Ready backend Pods]
```

DNS resolves names; it is not an inline HTTP proxy. Ingress rules and EndpointSlices are configuration/discovery objects, not packet-forwarding hops. The Service is the stable logical backend; a controller may proxy directly to Pod IPs or use native Service load balancing. A cloud load balancer controller may configure an external data plane rather than proxy traffic itself.

### Actual local architecture

```mermaid
flowchart TD
  U[WSL curl: shop.example.test] -->|HTTP local 8081| W[Port-forward Service port 80]
  U -->|HTTPS local 8443| WS[Port-forward Service port 443]
  subgraph K[kind-opspulse single node]
    subgraph TR[traefik namespace]
      W --> P[Traefik v3.8.0]
      WS --> P
      TS[Traefik Service 10.96.1.182 ports 80 and 443] -. selects Pod .-> P
    end
    subgraph D[day44 namespace]
      H[day44-shop HTTP Ingress] -. web rules .-> P
      HT[day44-shop-tls HTTPS Ingress] -. websecure rules .-> P
      SEC[shop-tls certificate and key] -. TLS termination .-> P
      P -->|/ logical backend| F[frontend Service 10.96.143.101:80]
      P -->|/api logical backend| B[backend Service 10.96.155.178:8080]
      F --> F1[10.244.0.8]
      F --> F2[10.244.0.9]
      B --> B1[10.244.0.10]
      B --> B2[10.244.0.11]
    end
    subgraph O[opspulse namespace - preserved]
      OA[OpsPulse app] 
      DB[PostgreSQL]
    end
  end
```

The Service-to-Pod arrows represent logical backend relationships, not a measured packet trace. `kubectl port-forward svc/traefik` selects a backing Pod and forwards to its target port via Kubernetes; it does not require a public load balancer or traverse the Service virtual IP as a normal client would. Actual HTTP forwarding was `127.0.0.1:8081 -> 8000`.

### Service exposure comparison

| Resource | Main role | Typical layer | Exposure |
|---|---|---|---|
| ClusterIP | Stable virtual Service IP | L4 | Internal |
| NodePort | Service via a port on nodes | L4 | Node IP and allocated port, subject to network reachability |
| LoadBalancer Service | Requests external load balancer integration | Usually L4, implementation-dependent | External or internal LB |
| Ingress | HTTP(S) host/path routing | L7 | Depends on controller exposure |

A LoadBalancer may still be required to expose an Ingress in production. Ingress is not a Service type. Standard Ingress is HTTP(S)-oriented, not a generic TCP/UDP routing API.

### Routing design

| Host | Path | PathType | Service port |
|---|---|---|---|
| shop.example.test | / | Prefix | frontend:80 |
| shop.example.test | /api | Prefix | backend:8080 |
| shop.example.test | /api/users | Matches /api | backend:8080 |
| wrong.example.test | /api | No matching host | Expected controller 404 |

Standard Kubernetes Prefix matching is by slash-separated path elements, case-sensitive. `/api` matches `/api`, `/api/`, `/api/users`, not `/apiv2` or `/API`. The longest matching path wins; Exact wins over Prefix when lengths tie. `ImplementationSpecific` delegates semantics to the implementation. Traefik's path matching behavior can depend on its version and configuration; only `/`, `/api`, `/api/users` and unmatched hosts were tested here. Test edge cases before relying on strict segment semantics. Matching is not rewriting: `/api/users` remains `/api/users` unless explicitly rewritten. A frontend fallback route can match a request yet the frontend itself may return 404.

A real domain requires DNS pointing at the reachable ingress address, a valid hostname-matching certificate trusted by clients, and appropriate network access. `.test` is reserved for testing; our curl mapping bypasses real DNS. No public DNS was configured.

## Task B — Cluster inspection and recovery

### Starting state and actual incidents

- Docker 29.9.2 was available; Minikube was not installed. `kind get clusters` returned `opspulse`.
- `kubectl` v1.37.2 had no current context. Existing kubeconfig entries included `kind-winter-arc` and an earlier mock AWS context. `kubectl get nodes` attempted localhost:8080 and failed.
- The existing Docker container `opspulse-control-plane` was running Kubernetes v1.34.11. No need to create a new cluster or delete a database.

```bash
kind get clusters
docker ps --filter name=opspulse-control-plane
kind get nodes --name opspulse
kubectl config get-contexts
kubectl config current-context
kind export kubeconfig --name opspulse
kubectl config use-context kind-opspulse
kubectl cluster-info
kubectl get nodes -o wide
```

Observed API server: local loopback port 41177 at that point; node IP 172.18.0.2; Pod CIDR 10.244.0.0/24; containerd 2.3.4; Debian 13 node image on WSL2. Addresses may change on recreation.

### Read-only inventory (assignment Task B)

```bash
kubectl get ingress -A
kubectl get ingressclass
kubectl get svc -A
kubectl get pods -A -o wide
kubectl get namespaces
kubectl get deployments -A
kubectl get endpointslices -A
kubectl get events -A --sort-by=.lastTimestamp
kubectl get events -A --field-selector type=Warning --sort-by=.lastTimestamp
kubectl describe node opspulse-control-plane
```

Initial inspection reported no Ingress, no IngressClass and no Pods in ingress-nginx namespace. Existing namespaces: default, kube-node-lease, kube-public, kube-system, local-path-storage, opspulse. CoreDNS 2/2, storage provisioner 1/1, OpsPulse deployment 1/1. The database Pod `postgres-0` was Ready.

| Existing Service | ClusterIP | Port | Endpoint |
|---|---|---|---|
| opspulse-app | 10.96.18.103 | 8080 | 10.244.0.2 |
| db | None (headless) | 5432 | 10.244.0.6 |
| kube-dns | 10.96.0.10 | 53 TCP/UDP, 9153 | 10.244.0.3, 10.244.0.4 |

A headless Service has no virtual ClusterIP; DNS may return endpoint addresses. This is useful for direct discovery of stateful workloads. The OpsPulse application's database connection itself was not independently tested today.

### Node capacity

| Metric | Actual |
|---|---|
| Allocatable CPU | 4 cores (4000m) |
| Allocatable memory | 3899036 Ki (~3.72 GiB) |
| CPU requests | 1050m (~26%) |
| Memory requests | 418Mi (~11%) |
| Unallocated CPU requests | 2950m |
| Unallocated memory requests | ~3.31 GiB |
| Existing Pods | 11 |
| Taints / Unschedulable | None / false |
| Ready / MemoryPressure / DiskPressure / PIDPressure | True / False / False / False |

Requests are scheduler accounting, not measured live usage. Historical restarts were present in existing workloads but their causes were not established. Node events showed none at inspection. No pressure conditions were reported. This supported a lightweight local controller and four application Pods.

### Fix kubectl version compatibility

Kubernetes supports kubectl within one minor version of the API server. v1.37.2 versus v1.34.11 was outside that range. A separate binary avoids overwriting the original. An early alias pointed at a missing file; remove it before installing.

```bash
unalias kubectl 2>/dev/null || true
hash -r
type -a kubectl
mkdir -p "$HOME/bin"
cd "$HOME/bin"
curl -fL --retry 3 https://dl.k8s.io/release/v1.34.11/bin/linux/amd64/kubectl -o kubectl-1.34 &&
curl -fL --retry 3 https://dl.k8s.io/release/v1.34.11/bin/linux/amd64/kubectl.sha256 -o kubectl-1.34.sha256 &&
echo "$(cat kubectl-1.34.sha256)  kubectl-1.34" | sha256sum --check &&
chmod +x kubectl-1.34 &&
./kubectl-1.34 version --client
```

Only after the file exists and runs:

```bash
alias kubectl="$HOME/bin/kubectl-1.34"
kubectl version
kubectl get nodes
kubectl config current-context
```

Observed final client and server v1.34.11, Kustomize v5.7.1, Ready node and context `kind-opspulse`. Alias is shell-local. Use the absolute binary path in another terminal or recreate the alias. An alternative if the download fails is to inspect `docker exec opspulse-control-plane command -v kubectl`, verify the container binary version and copy the confirmed path; this alternative was suggested, not verified as the method used.

## Helm fundamentals and controller installation

### Why Helm?

Helm is a Kubernetes package manager, similar in purpose to apt for Ubuntu. It is optional. We need an Ingress Controller to implement routing; we chose Traefik and used Helm to install it. Simple frontend/backend YAML can be applied directly with kubectl. Helm is not part of runtime traffic. Closing the shell or removing the Helm executable does not stop running Kubernetes resources; uninstalling the release removes its managed resources.

| Concept | Definition | Example |
|---|---|---|
| Repository | Distribution location for charts | https://traefik.github.io/charts |
| Chart | Package of templates, metadata, defaults and optional dependencies | traefik/traefik |
| Chart version | Packaging version | 43.0.0 |
| App version | Application version | v3.8.0 |
| Values | Overrides used to render templates | traefik-values.yaml |
| Release | Installed instance | traefik, revision 1 |

Typical chart structure (illustrative): `Chart.yaml` (metadata), `values.yaml` (defaults), `values.schema.json` (optional schema), `templates/` (Go templates), `charts/` (dependencies). For example `replicas: {{ .Values.deployment.replicas }}` renders to `replicas: 1` with `deployment.replicas: 1`. Kubernetes receives rendered manifests, not Helm expressions. Values can differ for dev, QA and production, e.g. 1, 2 and 4 replicas. Helm supports version pinning, configuration reuse, dependency management, upgrades, history, rollback and uninstall. Rollback does not automatically undo all external side effects or database changes.

```mermaid
flowchart LR
  R[Helm repository] --> C[Chart templates and defaults]
  V[Custom values] --> H[Helm render and schema validation]
  C --> H
  H --> Y[Rendered Kubernetes YAML]
  Y -->|helm install| A[Kubernetes API]
  A --> P[Running controller resources]
```

### Install Helm and prepare the chart

Helm initially returned `command not found`. The session used the official Helm 3 installer approach. Inspect scripts before running; confirm your local install and permissions.

```bash
cd /tmp
curl -fsSLo get_helm.sh https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3
less get_helm.sh  # q to quit
chmod 700 get_helm.sh && ./get_helm.sh
helm version
helm list -A
helm repo add traefik https://traefik.github.io/charts
helm repo update
helm repo list
helm search repo traefik/traefik --versions | head
mkdir -p ~/DevopsLearningJourney/Kubernetes_Production/Day44
cd ~/DevopsLearningJourney/Kubernetes_Production/Day44
```

The exact Helm CLI version was not supplied; the installed release confirms Helm worked. The reference lab uses Minikube and ingress-nginx; this lab uses existing kind and Traefik. The community ingress-nginx project was retired in March 2026; distinguish it from other NGINX products. No cloud-backed controller or load balancer was installed.

### Custom values (chart 43.0.0)

```yaml
deployment:
  replicas: 1
ingressClass:
  enabled: true
  isDefaultClass: false
  name: traefik
providers:
  kubernetesIngress:
    enabled: true
    ingressClass: traefik
    namespaces:
      - day44
  kubernetesCRD:
    enabled: false
  kubernetesGateway:
    enabled: false
service:
  spec:
    type: ClusterIP
ingressRoute:
  dashboard:
    enabled: false
resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 256Mi
```

Save as `traefik-values.yaml` (standalone copy supplied). The namespace filter restricts watched Ingress resources; it is not full RBAC or network isolation. The IngressClass is not default. CRD and Gateway providers and dashboard route are disabled for this lab. One replica is not HA. ClusterIP avoids requesting external infrastructure.

### Actual Helm schema failure and fix

```text
Error: values don't meet the specifications of the schema(s) in the following chart(s):
traefik:
- at '/service': additional properties 'type' not allowed
```

The earlier configuration used `service.type: ClusterIP`. Chart 43.0.0 accepts `service.spec.type: ClusterIP`. Schema validation rejected the obsolete structure before any installation. Inspect the installed chart rather than assuming older examples apply. Do not bypass validation.

```bash
helm show chart traefik/traefik
helm show values traefik/traefik --version 43.0.0
CHART_VERSION=$(helm show chart traefik/traefik | awk '/^version:/ {print $2}')
echo "$CHART_VERSION" # observed 43.0.0
helm template traefik traefik/traefik --version 43.0.0 \
  --namespace traefik --kube-version 1.34.11 \
  -f traefik-values.yaml > traefik-rendered.yaml
ls -lh traefik-rendered.yaml
grep -n '^kind:' traefik-rendered.yaml
grep -n 'type: ClusterIP' traefik-rendered.yaml
grep -n 'type: LoadBalancer' traefik-rendered.yaml
```

Observed 7.2K file; six definitions: ServiceAccount (line 3), ClusterRole (18), ClusterRoleBinding (86), Service (107), Deployment (135), IngressClass (281). ClusterIP at line 119; no LoadBalancer match. Render success does not prove server admission or runtime readiness. A failed redirected render can leave an empty output file, so check exit status.

| Resource | Purpose |
|---|---|
| ServiceAccount | Controller API identity |
| ClusterRole | Cluster-scoped permissions definition |
| ClusterRoleBinding | Grants permissions to the identity |
| Service | Stable controller access |
| Deployment | Runs and manages the controller Pod |
| IngressClass | Selects controller implementation |

### Install pinned release

```bash
kubectl config current-context  # kind-opspulse
kubectl --context kind-opspulse get namespace day44 || kubectl --context kind-opspulse create namespace day44
helm install traefik traefik/traefik --version 43.0.0 \
  --namespace traefik --create-namespace --kube-context kind-opspulse \
  -f traefik-values.yaml --wait --timeout 5m
helm list -A
kubectl get deployments -n traefik
kubectl get pods -n traefik -o wide
kubectl get svc -n traefik
kubectl get ingressclass
kubectl describe ingressclass traefik
kubectl logs -n traefik deployment/traefik --tail=50
kubectl get serviceaccount -n traefik
kubectl get clusterrole | grep traefik
kubectl get clusterrolebinding | grep traefik
```

Observed release deployed, Pod `traefik-d95d67d5b-h6c9n` 1/1 Running with zero restarts, Service 10.96.1.182 ports 80/443, class `traefik`. OpsPulse app and PostgreSQL remained Ready. No public IP was requested.

### Helm command reference

| Command | Purpose |
|---|---|
| helm repo add / update / list | Register, refresh, inspect repositories |
| helm search repo | Discover chart versions |
| helm show chart / values | Metadata and supported defaults |
| helm template | Render without installation |
| helm lint | Check local chart structure |
| helm install | Deploy release and record it |
| helm list -A | Inspect releases |
| helm get values traefik -n traefik | Inspect custom values |
| helm get values traefik -n traefik --all | Inspect computed values |
| helm get manifest traefik -n traefik | Inspect release manifests |
| helm history traefik -n traefik | Inspect release revisions |
| helm upgrade / rollback / uninstall | Lifecycle operations (not executed in this lab) |

## Task C — Applications and Service discovery

The assignment requires host/path design; we implemented two Deployments and Services for practical tests. The application manifest matches the reference design. NGINX here is a frontend web server, **not** the Ingress Controller. The backend HTTP Echo returns a fixed response on port 8080, making routing easy to identify. These learning image versions are not a production security recommendation.

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: day44
spec:
  replicas: 2
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      containers:
        - name: nginx
          image: nginx:1.27
          ports:
            - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: frontend
  namespace: day44
spec:
  type: ClusterIP
  selector:
    app: frontend
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend
  namespace: day44
spec:
  replicas: 2
  selector:
    matchLabels:
      app: backend
  template:
    metadata:
      labels:
        app: backend
    spec:
      containers:
        - name: http-echo
          image: hashicorp/http-echo:1.0.0
          args:
            - '-text=Hello from Day 44 Backend API'
            - '-listen=:8080'
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: backend
  namespace: day44
spec:
  type: ClusterIP
  selector:
    app: backend
  ports:
    - port: 8080
      targetPort: 8080
```

`apiVersion: apps/v1` identifies Deployment API; `replicas` is desired Pod count; selector and template labels must match. `containerPort` documents intended container port but does not start a listener. The process must listen. Service selectors match labels and Kubernetes creates EndpointSlices. `port` is the Service-facing port; `targetPort` is the backend port. Ingress references Service `port` even if it differs from `targetPort` (e.g. Service 80 → application 8080). Deployment controllers replace deleted Pods; Pod IPs may change while Service name remains stable. No explicit readiness probes were configured in this simple lab: Running/Ready and successful requests are useful evidence but not production health checks.

```bash
kubectl --context kind-opspulse apply --dry-run=client -f day44-apps.yaml
kubectl --context kind-opspulse apply -f day44-apps.yaml
kubectl rollout status deployment/frontend -n day44
kubectl rollout status deployment/backend -n day44
kubectl get deployments -n day44
kubectl get pods -n day44 -o wide
kubectl get svc -n day44
kubectl get pods -n day44 --show-labels
kubectl get endpointslices -n day44
kubectl get endpointslices -n day44 -l kubernetes.io/service-name=frontend -o wide
kubectl get endpointslices -n day44 -l kubernetes.io/service-name=backend -o wide
```

Actual sanitized output:

```text
NAME       READY   UP-TO-DATE   AVAILABLE
backend    2/2     2            2
frontend   2/2     2            2

NAME                        READY  STATUS   RESTARTS  IP
backend-6d94fb677c-nxjqg      1/1    Running  0         10.244.0.10
backend-6d94fb677c-wz5sp      1/1    Running  0         10.244.0.11
frontend-f475cb89c-8vmjb      1/1    Running  0         10.244.0.8
frontend-f475cb89c-g8gxp      1/1    Running  0         10.244.0.9

NAME       TYPE       CLUSTER-IP      PORT(S)
backend    ClusterIP  10.96.155.178   8080/TCP
frontend   ClusterIP  10.96.143.101   80/TCP

NAME             ADDRESSTYPE  PORTS  ENDPOINTS
backend-r52ld    IPv4         8080   10.244.0.11,10.244.0.10
frontend-qp2sh   IPv4         80     10.244.0.8,10.244.0.9
```

### Test applications independently of Ingress

```bash
kubectl run frontend-test -n day44 --image=curlimages/curl:8.12.1 \
  --restart=Never --rm -i -- curl -sS -i --max-time 10 http://frontend:80/
kubectl run backend-test -n day44 --image=curlimages/curl:8.12.1 \
  --restart=Never --rm -i -- curl -sS -i --max-time 10 http://backend:8080/api
```

Actual frontend response: `HTTP/1.1 200 OK`, `Server: nginx/1.27.5`, `Content-Type: text/html`, body includes `Welcome to nginx!`. Actual backend response: `HTTP/1.1 200 OK`, `X-App-Name: http-echo`, `X-App-Version: 1.0.0`, body `Hello from Day 44 Backend API`. Both temporary test Pods were deleted.

Short Service names resolve within the namespace (e.g. `backend.day44.svc.cluster.local` with default cluster domain). DNS returns the ClusterIP for a normal Service; Service networking selects eligible endpoints. CoreDNS and EndpointSlices do not carry HTTP packets. These tests proved internal DNS/Service/application connectivity, not Ingress or every individual Pod's response.

**Troubleshooting principle: test Service first, Ingress second.**

## Task D — HTTP Ingress

The assignment's `day44-ingress.yaml` is adapted to class `traefik`, namespace `day44`, with a Traefik-specific `web` entry point annotation. The Ingress references Services in its namespace. Host and path are evaluated by the controller; no rewrite is configured.
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: day44-shop
  namespace: day44
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web
spec:
  ingressClassName: traefik
  rules:
    - host: shop.example.test
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: backend
                port:
                  number: 8080
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend
                port:
                  number: 80
```

```bash
kubectl --context kind-opspulse apply --dry-run=client -f day44-ingress.yaml
kubectl --context kind-opspulse apply -f day44-ingress.yaml
kubectl get ingress -n day44
kubectl describe ingress day44-shop -n day44
kubectl logs -n traefik deployment/traefik --tail=50
```

Observed class `traefik`, host `shop.example.test`, port 80, empty ADDRESS, no events. Rules listed backend:8080 (10.244.0.11:8080,10.244.0.10:8080) and frontend:80 (10.244.0.8:80,10.244.0.9:80).

### Terminal 1 — Keep the tunnel alive

```bash
~/bin/kubectl-1.34 --context kind-opspulse port-forward -n traefik svc/traefik 8081:80
```

Observed `Forwarding from 127.0.0.1:8081 -> 8000` and `[::1]:8081 -> 8000`. Keep this foreground process running and use a second terminal for curl. `Ctrl+C` stops the tunnel. No public load balancer is created. Empty ADDRESS means no published external ingress address; it is acceptable in this local design but not automatically acceptable in production.

### Terminal 2 — HTTP tests

```bash
curl -i http://127.0.0.1:8081/
curl -i -H 'Host: shop.example.test' http://127.0.0.1:8081/
curl -i -H 'Host: shop.example.test' http://127.0.0.1:8081/api
curl -i -H 'Host: shop.example.test' http://127.0.0.1:8081/api/users
curl -i -H 'Host: wrong.example.test' http://127.0.0.1:8081/api
```

| Request | Observed result | Explanation |
|---|---|---|
| localhost without custom Host | 404 page not found | No matching host |
| shop.example.test / | HTTP/1.1 200, NGINX HTML | Frontend route |
| shop.example.test /api | HTTP/1.1 200, backend text | Backend route |
| shop.example.test /api/users | HTTP/1.1 200, backend text | Prefix match |
| wrong.example.test /api | HTTP/1.1 404 | Incorrect host |

Before rules existed, localhost also returned 404, confirming the HTTP listener was reachable. Some later curl attempts returned error 7 after the port-forward terminal had returned to its prompt; a stopped tunnel is the likely cause, not proven by logs. Later successful requests confirm restored connectivity.

The connection address (`127.0.0.1:8081`), HTTP Host header (`shop.example.test`) and URL path (`/api`) are different pieces of information. Production DNS resolves the real hostname to a reachable entry point; a browser supplies its Host header automatically. Use curl's local mapping without modifying `/etc/hosts`:

```bash
curl -i --resolve shop.example.test:8081:127.0.0.1 http://shop.example.test:8081/
curl -i --resolve shop.example.test:8081:127.0.0.1 http://shop.example.test:8081/api
```

These are alternative commands; the recorded successful HTTP tests used `-H Host`. The TLS tests below used `--resolve`. Traefik can discover endpoints and proxy directly to Pods (unless configured for native Service load balancing). We did not capture packets or measure per-Pod traffic distribution.

## Task E — TLS and HTTPS

HTTPS is HTTP protected by TLS. TLS protects confidentiality and integrity and authenticates the server when the certificate is verified. HTTP default port 80; HTTPS default 443. Our local ports are 8081 and 8443.

| Concept | Explanation |
|---|---|
| Certificate | Public identity, public key, issuer, validity and signature |
| Private key | Confidential proof of ownership of the corresponding public key |
| Session keys | Symmetric keys established during handshake for traffic protection |
| SAN | Subject Alternative Name specifies valid DNS identities |
| SNI | Server Name Indication supplies intended hostname during handshake |
| CA | Certificate Authority; trusted issuer or trust anchor |
| Self-signed | Signed with its own key; not automatically trusted |
| TLS termination | Controller decrypts client TLS and forwards HTTP or starts separate TLS upstream |
| Passthrough | Backend terminates original TLS; proxy cannot inspect encrypted HTTP path |
| Re-encryption | Separate TLS sessions from client to proxy and proxy to backend |

```mermaid
sequenceDiagram
  participant C as curl client
  participant T as Traefik websecure
  participant B as Backend application
  C->>T: TCP connection and ClientHello with SNI
  T-->>C: TLS handshake and certificate
  Note over C: Verify trust, validity and hostname
  C->>T: Complete handshake and establish keys
  C->>T: Encrypted HTTP/2 GET /api
  T->>B: HTTP request
  B-->>T: HTTP response
  T-->>C: Encrypted HTTP/2 200
```

DNS answers where to connect; SNI helps choose a TLS certificate; HTTP Host or HTTP/2 authority selects the website; path selects the application. TLS terminates at Traefik in our lab; upstream communication is ordinary HTTP. No end-to-end TLS, mutual TLS or HTTP-to-HTTPS redirect was configured.

### Create certificate and private key safely

```bash
openssl version
cd ~/DevopsLearningJourney/Kubernetes_Production/Day44
# Add ignore patterns before generating secrets; inspect existing .gitignore first.
printf '\n# Local TLS material\ntls/\n*.key\n' >> .gitignore
mkdir -p tls
chmod 700 tls
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout tls/shop.key -out tls/shop.crt \
  -subj '/CN=shop.example.test/O=Day44' \
  -addext 'subjectAltName=DNS:shop.example.test'
chmod 600 tls/shop.key
ls -lh tls/
openssl x509 -in tls/shop.crt -noout -subject -issuer -dates
openssl x509 -in tls/shop.crt -noout -ext subjectAltName
```

If OpenSSL is missing on Ubuntu WSL, install with `sudo apt update && sudo apt install -y openssl`. `-x509` makes a self-signed certificate, `-nodes` leaves the key unencrypted for the server to use (protect permissions), `-days` sets validity, `-newkey rsa:2048` creates an RSA key, `-subj` supplies subject, `-addext` sets SAN. Never regenerate unnecessarily after creating a Secret because the local trust file and server certificate may diverge.

### Create TLS Secret

```bash
kubectl --context kind-opspulse create secret tls shop-tls \
  --cert=tls/shop.crt --key=tls/shop.key -n day44
kubectl get secret shop-tls -n day44
kubectl describe secret shop-tls -n day44
```

Observed `shop-tls kubernetes.io/tls 2`. Keys are `tls.crt` and `tls.key`. The controller reads the referenced Secret through the API with RBAC permissions. Secret data is base64-encoded in serialized manifests, not necessarily encrypted at rest. Configure appropriate encryption, access controls and certificate rotation in production. Do not export real Secret YAML to Git or print private keys.

### HTTPS Ingress

We retained `day44-shop` on `web` and created a separate `day44-shop-tls` on `websecure`, rather than replacing the working HTTP manifest. This differs from the reference's single Ingress with TLS; both satisfy the learning design. Entry-point and TLS annotations are Traefik-specific.
```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: day44-shop-tls
  namespace: day44
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: 'true'
spec:
  ingressClassName: traefik
  tls:
    - hosts:
        - shop.example.test
      secretName: shop-tls
  rules:
    - host: shop.example.test
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: backend
                port:
                  number: 8080
          - path: /
            pathType: Prefix
            backend:
              service:
                name: frontend
                port:
                  number: 80
```

```bash
kubectl --context kind-opspulse apply --dry-run=client -f day44-ingress-tls.yaml
kubectl --context kind-opspulse apply -f day44-ingress-tls.yaml
kubectl get ingress -n day44
kubectl describe ingress day44-shop-tls -n day44
```

Actual sanitized inspection:

```text
NAME             CLASS    HOSTS              ADDRESS   PORTS
 day44-shop      traefik  shop.example.test            80
 day44-shop-tls  traefik  shop.example.test            80, 443
TLS:
  shop-tls terminates shop.example.test
Rules:
  shop.example.test
    /api  backend:8080 (10.244.0.11:8080,10.244.0.10:8080)
    /     frontend:80 (10.244.0.8:80,10.244.0.9:80)
Annotations:
  traefik.ingress.kubernetes.io/router.entrypoints: websecure
  traefik.ingress.kubernetes.io/router.tls: true
Events: <none>
```

The displayed 80,443 reflects Ingress spec reporting; the annotation selects the HTTPS listener for this router.

### Port-forward and test trusted HTTPS

Terminal 1 (keep running):

```bash
~/bin/kubectl-1.34 --context kind-opspulse port-forward -n traefik svc/traefik 8443:443
# Alternative: after stopping existing conflicting tunnels, forward both:
# ~/bin/kubectl-1.34 --context kind-opspulse port-forward -n traefik svc/traefik 8081:80 8443:443
```

Terminal 2 (project directory):

```bash
cd ~/DevopsLearningJourney/Kubernetes_Production/Day44
curl -i --cacert tls/shop.crt --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/
curl -i --cacert tls/shop.crt --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/api
curl -i --cacert tls/shop.crt --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/api/users
```

Observed HTTP/2 200 for all three, frontend HTML and backend `Hello from Day 44 Backend API`. The pasted frontend command was visually garbled, but its successful response and independent backend/TLS verification support the result. `--resolve` preserves the URL hostname for SNI, hostname verification and HTTP routing, while connecting to loopback. `--cacert` explicitly trusts the local certificate. `-i` includes response headers; `-v` gives diagnostics; `-k` skips certificate verification and is not a secure permanent fix.

Initial curl error 77 occurred from the home directory because `tls/shop.crt` was a relative path. Changing to the project directory resolved it. Alternatively:

```bash
curl -i --cacert "$HOME/DevopsLearningJourney/Kubernetes_Production/Day44/tls/shop.crt" \
  --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/api
```

### Negative certificate trust test

```bash
curl -i --resolve shop.example.test:8443:127.0.0.1 https://shop.example.test:8443/api
```

Actual `curl: (60) SSL certificate problem: self-signed certificate`. This is expected: the system does not automatically trust our certificate. The TLS connection is rejected before the HTTP request completes. Error 77 is loading the local CA file; error 60 is verification of the server identity/trust.

### OpenSSL verification

Use a concise output for public evidence (the original verbose command exposed session resumption material, which is intentionally omitted here):

```bash
openssl s_client -connect 127.0.0.1:8443 -servername shop.example.test \
  -CAfile tls/shop.crt -verify_hostname shop.example.test -verify_return_error \
  -brief </dev/null
openssl s_client -connect 127.0.0.1:8443 -servername shop.example.test \
  </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -dates
```

Actual full-handshake results (sanitized):

```text
subject=CN=shop.example.test, O=Day44
issuer=CN=shop.example.test, O=Day44
notBefore=Dec 4 14:08:04 2026 GMT
notAfter=Dec 4 14:08:04 2027 GMT
RSA public key: 2048 bit
Certificate signature: sha256WithRSAEncryption
Peer signature type: rsa_pss_rsae_sha256
Negotiated TLS1.3 group: X25519MLKEM768
Protocol: TLSv1.3
Cipher: TLS_AES_128_GCM_SHA256
Verification: OK
Verified peername: shop.example.test
Verify return code: 0 (ok)
```

The negotiated hybrid group combines X25519 with ML-KEM-768 key establishment. RSA is the certificate authentication key, not necessarily the session key exchange. AES-128-GCM provides authenticated encryption; SHA-256 is used in the TLS 1.3 cipher suite's key derivation. The separate OpenSSL command reported no ALPN negotiated because it did not offer an application protocol; curl negotiated HTTP/2 over TLS. HTTP/2 enables multiplexing and compressed headers. Traefik can accept HTTP/2 from clients while using HTTP/1.1 upstream. No packet capture was performed.

### Production certificate considerations

A public site normally uses a publicly trusted CA, automated renewal (e.g. cert-manager/ACME) or managed certificates (e.g. ACM for ALB). Monitor expiration, restrict Secret access, rotate keys, enforce TLS policy and consider upstream TLS/mTLS. Our self-signed certificate expires December 4, 2027 and is intentionally local; do not install it globally just to make a test pass. HTTPS availability alone does not mean HTTP is redirected, every backend is encrypted, or access is authenticated/authorized.

## Task F — Troubleshooting playbook

### Layer-by-layer diagnostic workflow

1. DNS: resolve hostname; verify intended address. For this local lab use `--resolve`, not public DNS.
2. TCP: check the listener and port-forward process (`ss -ltnp`, curl).
3. TLS: inspect certificate validity, SAN, trust, SNI, Secret name and namespace.
4. Controller: check Pod readiness, IngressClass, watched namespaces, RBAC and logs.
5. Rules: compare host, path, pathType, entry points and backend references.
6. Service: compare names, ports, targetPorts and selectors.
7. EndpointSlices: inspect addresses and ready/serving/terminating conditions.
8. Pods: inspect readiness, application listening port, logs, events and dependencies.
9. NetworkPolicy and network path: check permitted controller-to-backend traffic; policy enforcement depends on CNI. Avoid changing policies blindly.

### Actual troubleshooting journal

| Symptom | Diagnosis | Action / outcome |
|---|---|---|
| localhost:8080 connection refused from kubectl | Current context unset | Exported existing kind kubeconfig and selected kind-opspulse |
| Client/server three minor versions apart | Unsupported client skew | Matched v1.34.11 |
| `/home/.../bin/kubectl-1.34` not found | Alias pointed to missing binary | Removed alias, installed and verified binary before alias |
| Helm command not found | CLI missing | Installed Helm |
| Chart rejects `/service` additional property `type` | Chart schema mismatch | Changed to `service.spec.type`; pinned 43.0.0; rendered successfully |
| Curl error 7 to 8081 | Likely stopped port-forward; prompt returned | Kept tunnel running; later HTTP responses successful |
| 404 with localhost or wrong Host | No matching route | Correct hostname returned 200; negative tests passed |
| Ingress ADDRESS empty | No published external ingress address | Local port-forward worked; no cloud LB needed |
| Curl error 77 | Local certificate path issue | Changed directory to Day44; trusted HTTPS succeeded |
| Curl error 60 | Self-signed certificate untrusted by default | Used --cacert; verified trust and hostname |

### Distinguish error types

| Symptom | Meaning / possible causes | Diagnostic |
|---|---|---|
| curl 6 | Name resolution failure | DNS / spelling / resolver |
| curl 7 | TCP connection failure | Listener, tunnel, address, firewall |
| curl 28 | Operation timed out | Network path and application latency |
| curl 35 | TLS handshake failure | Protocol, cipher, SNI, logs |
| curl 60 | Certificate verification failure | Trust, validity, hostname |
| curl 77 | Local CA file loading issue | Path, permissions, format |
| HTTP 404 | No matching router or backend resource | Compare response body, host/path and application logs |
| HTTP 502 | Proxy cannot obtain valid upstream response | Target port, upstream protocol, connectivity, Pod health |
| HTTP 503 | Temporarily unavailable, possibly no usable backends | Readiness, endpoint discovery, capacity |
| HTTP 504 | Upstream response timeout | Dependency latency, resource saturation, network, timeout configuration |

Missing endpoints do not guarantee a specific status code: Traefik may omit a route for an empty Service or return 503 depending on configuration. Do not claim to have reproduced 502/503/504 today; we studied them. An Ingress with no ADDRESS can work locally, but a production missing address warrants checking controller status and provisioning prerequisites, cloud permissions, subnets, events and quota.

```bash
# Read-only diagnostics
kubectl get ingress -A
kubectl get ingressclass
kubectl describe ingress day44-shop -n day44
kubectl describe ingress day44-shop-tls -n day44
kubectl get svc -n traefik
kubectl get pods -n traefik
kubectl get svc -n day44 -o wide
kubectl get svc backend -n day44 -o yaml
kubectl get svc frontend -n day44 -o yaml
kubectl get pods -n day44 --show-labels
kubectl get deployments -n day44
kubectl get endpointslices -n day44
kubectl get endpointslices -n day44 -l kubernetes.io/service-name=backend -o yaml
kubectl logs -n traefik deployment/traefik --tail=100
kubectl logs -n traefik deployment/traefik --tail=200 | grep -Ei 'error|warning|failed|denied'
kubectl logs deployment/backend -n day44
kubectl logs deployment/frontend -n day44
kubectl get events -n day44 --sort-by=.lastTimestamp
kubectl get events -n traefik --sort-by=.lastTimestamp
kubectl get networkpolicy -n day44
kubectl get secret shop-tls -n day44
ss -ltnp | grep -E ':8081|:8443'
pwd
ls -l tls/shop.crt
```

For specific failed Pods use `kubectl describe pod POD_NAME -n day44` and logs; Pending suggests scheduling or volume constraints, ImagePullBackOff suggests image/registry problems, CrashLoopBackOff requires process/log investigation. No log matches or events are not proof of health. Access logs may require explicit enablement. Compare Service selectors `app: frontend` and `app: backend` with corresponding Pod labels. EndpointSlice conditions commonly show `ready: true`, `serving: true`, `terminating: false` for healthy nonterminating endpoints; inspect actual values rather than assuming.

### Optional safe exercises (not all executed)

```bash
# Previously demonstrated wrong HTTP host: expected 404 if HTTP tunnel runs.
curl -i --resolve wrong.example.test:8081:127.0.0.1 http://wrong.example.test:8081/api
# Expected certificate rejection; unmatched SNI may receive Traefik default certificate.
curl -i --cacert tls/shop.crt --resolve wrong.example.test:8443:127.0.0.1 https://wrong.example.test:8443/api
# Check unused local port before testing expected error 7.
ss -ltnp | grep ':18081'
curl -i --max-time 5 http://127.0.0.1:18081/
```

No workload deletion, selector corruption, scale-to-zero or deliberate outage was performed. For deeper future failure testing, use isolated disposable resources and a restoration plan, not OpsPulse or shared production workloads.

## Task G — Interview revision

### Fundamentals and routing (Q1–13)

1. **What is Ingress?** A namespaced API resource for HTTP(S) routes to Services; a compatible controller implements the rules.
2. **Ingress vs controller vs class?** Ingress is the desired routing configuration, controller implements it, class selects the implementation.
3. **Ingress without controller?** Object may exist but does not route traffic by itself.
4. **ClusterIP vs NodePort vs LoadBalancer vs Ingress?** Internal virtual Service address, node-level port, LB integration, and L7 rules respectively. Ingress is not a Service type.
5. **Why Ingress with LoadBalancer available?** Share an entry point across HTTP applications, centralize host/path and TLS routing, potentially reduce LB count and cost. A load balancer may still expose the controller.
6. **Host routing?** Select website by HTTP Host/authority, e.g. shop versus admin hostname.
7. **Path routing?** Select backend by path such as `/api` or `/payments` on one hostname.
8. **Prefix vs Exact vs ImplementationSpecific?** Standard segment-based prefix, exact case-sensitive path, or controller-defined matching. Verify implementation edge cases.
9. **Overlapping rules?** Standard longest path wins; Exact wins a tie. `/api/users` matched `/api` in the lab.
10. **Automatic rewrite?** No. Match and rewrite are separate; backend receives original path unless configured otherwise.
11. **EndpointSlice?** Endpoint addresses, ports and conditions; discovery metadata, not a proxy.
12. **Service port vs targetPort?** Ingress uses Service port; Service maps it to backend targetPort. Container must actually listen there.
13. **Pod deleted?** ReplicaSet restores desired replicas, EndpointSlices update, controller discovers new endpoints. Service remains stable. Not tested by deliberate deletion today.

### TLS and HTTPS (Q14–22)

14. **TLS termination?** Proxy decrypts client TLS; forwards HTTP or creates a separate upstream TLS connection. Our termination point is Traefik.
15. **TLS Secret?** `kubernetes.io/tls` with `tls.crt` and `tls.key` in the Ingress namespace.
16. **Secrets encrypted by default?** Base64 is not encryption; at-rest protection depends on cluster/platform configuration. Use RBAC, encryption and external secret management as appropriate.
17. **Termination vs passthrough vs re-encryption?** Decrypt at proxy; forward original TLS to backend; or establish a separate encrypted upstream connection respectively.
18. **Self-signed certificate?** Signed by its own key, not automatically trusted. Explicit local trust is suitable for controlled testing.
19. **SNI?** TLS extension carrying intended hostname for certificate selection.
20. **DNS vs SNI vs Host vs path?** Address discovery, certificate selection, HTTP website selection, application route selection.
21. **`-k` vs `--cacert`?** Bypass verification vs supply explicit trust anchor; prefer verification.
22. **Verify certificate?** OpenSSL s_client with `-servername`, `-CAfile`, `-verify_hostname`, `-verify_return_error`; observed verification 0 (ok).

### Helm and controller (Q23–27)

23. **Why Helm?** Reusable templates for controller Deployment, Service, identity, permissions and class, plus release management; optional, not runtime proxy.
24. **Chart vs release?** Packaged templates versus installed instance. Chart 43.0.0, app v3.8.0, release traefik revision 1.
25. **Schema error?** Inspect chart version/default values/schema, correct field, render before installing. Actual `service.type` → `service.spec.type` fix.
26. **How does controller discover resources?** API watches and reconciliation using ServiceAccount and RBAC; reads Ingress, Services, EndpointSlices, Secrets as authorized.
27. **Must Helm run continuously?** No. Kubernetes runs the deployed application independently.

### Troubleshooting (Q28–35)

28. **ADDRESS empty?** Check controller/class, Service exposure, status publication, events and cloud prerequisites; local tunnel can work without an address.
29. **404?** Determine controller versus application response; inspect host, path, class and logs.
30. **502?** Upstream connection/response issue; check ports, protocol, health, network.
31. **503?** Unavailable service; inspect eligible endpoints, readiness, overload and controller behavior.
32. **504?** Upstream timeout; investigate latency, resource constraints and dependencies before increasing timeout.
33. **No endpoints?** Compare selectors, labels, Pod existence and endpoint readiness.
34. **Works only with `-k`?** Certificate verification problem; fix trust, SAN, expiry or chain rather than bypassing checks.
35. **General strategy?** DNS → TCP → TLS → controller → rules → Services → endpoints → Pods → logs and events.

### AWS EKS and production (Q36–40; theory only)

36. **How to implement AWS EKS Ingress?** Common approach: AWS Load Balancer Controller reconciles an ALB-class Ingress and configures AWS listeners, rules, target groups and load balancer infrastructure. It is a control-plane reconciler, not an inline proxy. Requires approved IAM permissions, networking/subnets and cost review.
37. **ALB vs NLB?** ALB is L7 HTTP/HTTPS (including supported gRPC routing); NLB operates mainly at L4 TCP/UDP/TLS, not HTTP path matching.
38. **ALB instance vs IP targets?** Instance registers nodes and routes through NodePort; IP registers routable Pod addresses directly, subject to network support.
39. **HTTPS with ALB?** Use appropriate ACM certificate on HTTPS listener, DNS points at ALB; differs from Traefik's Kubernetes TLS Secret approach.
40. **High availability?** Multiple replicas/nodes/zones where applicable, topology spread, readiness/liveness, resources, disruption planning, health checks, monitoring, certificate renewal and appropriate security. Single node/one controller is not HA.

```mermaid
flowchart LR
  C[Client] -. DNS resolution .-> R[Route 53]
  C --> A[ALB HTTPS listener]
  L[AWS Load Balancer Controller] -. AWS API reconciliation .-> A
  I[Ingress class and rules] -. watches .-> L
  ACM[ACM certificate] -. listener certificate .-> A
  A --> TG[Target groups]
  TG --> P[Pod IP targets or node NodePorts]
```

Cloud architecture is conceptual; no AWS deployment occurred. AWS ALB/NLB, public IPv4, DNS, data processing and networking may incur charges. Never apply cloud-backed Ingress or install a cloud controller without approval. Shared ALB can reduce count but introduces shared limits and blast radius; review access control and tenancy.

### Gateway API (Q41–44; theory only)

41. **Gateway API?** Role-oriented networking APIs separating infrastructure listeners and application routes, implemented by a compatible controller.
42. **Ingress vs Gateway API?** Ingress uses IngressClass and Ingress, often annotations for advanced behavior. Gateway API uses GatewayClass, Gateway and route resources, with structured listener configuration, header matching and weighted HTTP backends. Ingress API is stable but feature-frozen; Gateway API is the forward-looking alternative. Support depends on controller and conformance.
43. **GatewayClass/Gateway/HTTPRoute?** Controller implementation, listener/TLS infrastructure, and attached host/path/header rules to Services respectively. Cross-namespace references have authorization rules (e.g. allowedRoutes, ReferenceGrant where applicable).
44. **Canary routing?** Weighted backendRefs can distribute traffic approximately 90/10 between stable and canary Services; monitor and progressively adjust. We simulated it in the learning UI, not deployed it.

```yaml
# Illustrative HTTPRoute rule excerpt; not a complete deployable object.
backendRefs:
  - name: app-v1
    port: 80
    weight: 90
  - name: app-v2
    port: 80
    weight: 10
```

### Mock interview assessment — verified 15/15

| Question theme | Correct answer |
|---|---|
| Ingress without controller | Rules not implemented |
| Controller identifier | IngressClass |
| /api/users route | /api |
| Ingress port | Service port |
| EndpointSlice role | Endpoint addresses and conditions |
| TLS termination in lab | Traefik |
| Verify self-signed certificate | --cacert |
| curl 77 | Local CA file problem |
| curl 60 | Certificate verification failure |
| Render Helm manifests | helm template |
| Controller 404 | Host/path mismatch |
| Missing endpoints | Compare selectors, labels, readiness |
| AWS HTTP host/path LB | ALB |
| ALB IP target | Pod IP |
| Gateway API HTTP routing | HTTPRoute |

Submitted mock assessment: all 15 correct (100%). An earlier Helm quiz was offered; its score is not independently documented here.

### Interview-ready project narrative

I implemented HTTP and HTTPS routing in my existing kind cluster on Kubernetes v1.34.11. I recovered kubeconfig access, corrected kubectl version skew and installed Traefik v3.8.0 with pinned Helm chart 43.0.0. I resolved a real chart schema validation error using rendered manifests before deployment. I deployed two frontend and two backend replicas with ClusterIP Services and verified Service discovery through EndpointSlices and internal curl tests. I implemented host/path rules for shop.example.test and verified correct routes return 200 and unmatched hosts return 404. I generated a self-signed certificate, created a TLS Secret, configured HTTPS termination and validated certificate trust and hostname with curl and OpenSSL, negotiating TLS 1.3 and HTTP/2. I preserved existing OpsPulse workloads and used no cloud load balancer. I learned to troubleshoot the failing layer instead of randomly reinstalling resources.

## Task H — Evidence, safety and reproducibility

### Repository structure

```text
Day44/
├── README.md
├── traefik-values.yaml
├── day44-apps.yaml
├── day44-ingress.yaml
├── day44-ingress-tls.yaml
├── .gitignore
├── traefik-rendered.yaml    # generated locally; optional sanitized evidence
├── screenshots/           # add your own sanitized screenshots
└── tls/                    # ignored, never committed
    ├── shop.crt
    └── shop.key
```

The downloadable package contains authored manifests and documentation; it does not contain the locally generated certificate, key, rendered release, screenshots or kubeconfig. Those are not accessible from this chat. Mermaid diagrams in this README render on GitHub. Apply manifests only in your approved local context; check image availability and chart compatibility if reproducing later.

### Evidence checklist for portfolio

- [ ] Cluster context and matching kubectl client/server versions
- [ ] Initial absence of Ingress resources/classes (sanitized)
- [ ] Helm schema error and correction; pinned chart render showing ClusterIP
- [ ] Helm release and Traefik Pod, Service, IngressClass
- [ ] Four application Pods, Deployments, two Services, EndpointSlices
- [ ] Internal frontend and backend HTTP 200
- [ ] Ingress manifest / describe output
- [ ] HTTP frontend, backend, prefix and expected unmatched host 404
- [ ] TLS Secret metadata (type and count only), TLS Ingress describe
- [ ] HTTPS HTTP/2 200 responses
- [ ] Concise OpenSSL verification and certificate dates
- [ ] Expected untrusted certificate error and relative-path error (sanitized)
- [ ] Existing OpsPulse app and database Ready
- [ ] Architecture diagram and mock assessment

### Git safety and optional cleanup

```bash
git check-ignore -v tls/shop.key
git status --short
git diff --cached --stat
```

Inspect staged files carefully before committing. `.gitignore` does not untrack files already committed. Never publish private keys, kubeconfig credentials, raw Secret manifests, TLS session resumption PSKs, session tickets or authentication tokens. Public certificates are not private keys, but no actual TLS material is bundled. Redact private identifiers and credentials in screenshots; use concise `openssl s_client -brief` output. The internal lab IPs shown here are local private addresses, not public ingress endpoints.

No cleanup was executed. If you later want to remove only this disposable lab, first confirm context, list namespace contents and ensure no other resources rely on Traefik. Stop port forwards with Ctrl+C. `kubectl --context kind-opspulse delete -f day44-ingress-tls.yaml -f day44-ingress.yaml -f day44-apps.yaml` removes the lab application resources. Delete the specific `shop-tls` Secret only when no longer needed. `helm uninstall traefik -n traefik --kube-context kind-opspulse` removes the controller release if no other routes depend on it. Namespace deletion is optional and should be done only after verifying its contents. Never delete the `opspulse` namespace or the kind cluster to clean up this exercise.

### Production improvements (not implemented)

- Add explicit readiness/liveness probes and resource requests/limits for applications, security contexts and current supported image versions.
- Add controller redundancy, multiple nodes, topology spread and disruption planning.
- Use trusted CA certificates, automated renewal, TLS policy and HTTPS redirection where appropriate.
- Use least privilege, Secret encryption at rest, network segmentation and upstream TLS/mTLS if needed.
- Monitor controller and app metrics, logs, latency, error rates and certificate expiry; configure access logs appropriately.
- Evaluate Gateway API for new traffic management designs, test strict path boundaries and controller conformance.
- Review AWS cost, IAM and network prerequisites before deploying a cloud-backed controller.

### Learning references

- Day 44 assignment: DevOps Winter Arc — Kubernetes Production: Ingress & Traffic Management, Tasks A–E, troubleshooting, deliverables and cost/safety notes.
- [Reference lab repository](https://github.com/manasabitra1989/DevOps-Winter-Arc/tree/main/Week7-Kubernetes-Production/day44-Ingress-Traffic-Management) — Minikube/ingress-nginx reference; adapted here to kind/Traefik.
- [Kubernetes Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/) · [Service](https://kubernetes.io/docs/concepts/services-networking/service/) · [EndpointSlices](https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/) · [Secrets](https://kubernetes.io/docs/concepts/configuration/secret/) · [Version skew](https://kubernetes.io/releases/version-skew-policy/) · [kubectl install](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/)
- [Helm documentation](https://helm.sh/docs/) · [Traefik Helm chart](https://github.com/traefik/traefik-helm-chart) · [Traefik Kubernetes Ingress provider](https://doc.traefik.io/traefik/providers/kubernetes-ingress/)
- [curl certificate verification](https://curl.se/docs/sslcerts.html) · [OpenSSL documentation](https://docs.openssl.org/) · [Gateway API](https://gateway-api.sigs.k8s.io/) · [Amazon EKS ALB Ingress](https://docs.aws.amazon.com/eks/latest/userguide/alb-ingress.html)

### Final memory map

Helm installs. Kubernetes reconciles. DNS resolves. Ingress defines. IngressClass selects. Traefik routes. Service identifies. EndpointSlice discovers. Pods respond. TLS authenticates and encrypts. Troubleshooting isolates.

**Day 44 result:** a verified local HTTP/HTTPS ingress implementation, practical troubleshooting experience, and a 15/15 mock interview assessment. No cloud infrastructure provisioned.
