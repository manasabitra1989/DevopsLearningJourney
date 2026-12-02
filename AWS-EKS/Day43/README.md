# Day 43 — Deploying an Application on AWS EKS (Local Simulation)

> DevOps Winter Arc | AWS EKS · Kubernetes · Floci · Docker · k3s
>
> **Lab completed on 2 December 2026.** This implementation used a local AWS emulator and a real local Kubernetes runtime, not a managed AWS EKS cluster.

## Overview

I deployed a two-replica Nginx application, exposed it through an internal ClusterIP Service, verified health probes and DNS-based connectivity, deliberately deleted a Pod and observed automatic recovery. I also diagnosed image-pull failures and removed the lab infrastructure without affecting existing Docker projects.

| Final verification before cleanup | Observed result |
|---|---|
| Deployment / ReplicaSet | 2/2 Ready / 2 desired, current and ready |
| Nginx | 1.27.5 (manifest tag `nginx:1.27`) |
| ClusterIP | `10.100.79.216:80` |
| HTTP before and after replacement | `200 OK` |
| Ready endpoints | `10.42.0.7`, `10.42.0.10` |
| Container restarts at final check | 0 on both Pods |
| Simulated cluster and container cleanup | Verified removed |
| Real AWS resources provisioned | None in this local exercise |

## Architecture

![Local EKS application architecture](architecture.png)

Solid green arrows represent Service traffic; dashed and dotted relationships represent DNS, controller ownership or metadata. EndpointSlices do not forward packets. Both application Pods ran on the same local node, so this demonstrates Pod-level recovery rather than node-level high availability.

## Environment

| Component | Observed version / configuration |
|---|---|
| Host | Debian 13 on WSL2 |
| Docker | 29.9.2 |
| AWS CLI | 2.39.6 |
| Floci emulator | 2.5.0, `http://localhost:4566` |
| kubectl client | v1.37.2 |
| EKS metadata version | 1.29 |
| Actual Kubernetes server | v1.34.1+k3s1 |
| Container runtime | containerd 2.1.4-k3s2 |
| Cluster | `day43-eks`, region `us-east-1` |
| Kubernetes API | `https://localhost:6501` |
| Namespace | `default` |

The lab differed from a real EKS deployment: the AWS API, IAM metadata and availability-zone labels were simulated. The Kubernetes workload, probes, Service routing and controller reconciliation were real local operations. No external LoadBalancer or Ingress was created.

## Project structure

```text
Day43/
├── README.md
├── architecture.png
├── day43-web-deployment.yaml
├── day43-web-service.yaml
├── eks-trust-policy.json
└── screenshots/
```

## 1. Preflight and local AWS configuration

Commands below reconstruct the lab workflow; output examples are limited to observed results. Run from the Day43 directory in a dedicated shell. Do not use real AWS credentials. The existing Floci emulator was already running.

```bash
aws --version
docker version
kubectl version --client
docker ps
curl -I http://localhost:4566

unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN
export AWS_ENDPOINT_URL=http://localhost:4566
export AWS_DEFAULT_REGION=us-east-1 AWS_REGION=us-east-1
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
export AWS_EC2_METADATA_DISABLED=true AWS_PAGER=""
aws --endpoint-url http://localhost:4566 sts get-caller-identity
aws --endpoint-url http://localhost:4566 eks list-clusters --region us-east-1
```

The emulator returned account `000000000000` and initially listed no EKS clusters. Existing Docker projects were preserved.

## 2. IAM role and trust policy

`eks-trust-policy.json` defines who can assume the role:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Service": "eks.amazonaws.com"},
    "Action": "sts:AssumeRole"
  }]
}
```

```bash
aws --endpoint-url http://localhost:4566 iam create-role \
  --role-name floci-eks-cluster-role \
  --assume-role-policy-document file://eks-trust-policy.json
aws --endpoint-url http://localhost:4566 iam attach-role-policy \
  --role-name floci-eks-cluster-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonEKSClusterPolicy
aws --endpoint-url http://localhost:4566 iam get-role \
  --role-name floci-eks-cluster-role
aws --endpoint-url http://localhost:4566 iam list-attached-role-policies \
  --role-name floci-eks-cluster-role
```

The role and attached policy were verified. Trust policies define who may assume a role; permission policies define what the role may do.

## 3. Create the local simulated EKS cluster

```bash
aws --endpoint-url http://localhost:4566 eks create-cluster \
  --region us-east-1 --name day43-eks \
  --role-arn arn:aws:iam::000000000000:role/floci-eks-cluster-role \
  --resources-vpc-config '{}'
aws --endpoint-url http://localhost:4566 eks describe-cluster \
  --region us-east-1 --name day43-eks
docker ps --filter name=floci-aws-eks-day43-eks
```

Observed status: `ACTIVE`; API port `6501` mapped to container port `6443`; Service CIDR `10.100.0.0/16`. The empty VPC configuration is emulator-specific and is not a real AWS provisioning recipe. The local Docker ports were published on all interfaces; this lab should not be exposed to untrusted networks.

## 4. Authentication and isolated kubeconfig

The lab IAM user `day43-eks-admin` was confirmed during cleanup. For a fresh lab, create the user and generate a local key only if necessary. Never print or commit the secret.

```bash
aws --endpoint-url http://localhost:4566 iam create-user --user-name day43-eks-admin
# Bash: capture generated credentials without printing them
read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY < <(
  aws --endpoint-url http://localhost:4566 iam create-access-key \
    --user-name day43-eks-admin \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text
)
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
export KUBECONFIG="$HOME/.kube/day43-floci.yaml"
aws --endpoint-url http://localhost:4566 eks update-kubeconfig \
  --region us-east-1 --name day43-eks --alias day43-floci \
  --kubeconfig "$KUBECONFIG"
kubectl config current-context
kubectl --context=day43-floci get nodes -o wide
kubectl --context=day43-floci version
kubectl --context=day43-floci auth can-i create deployments -n default
kubectl --context=day43-floci auth can-i create services -n default
kubectl --context=day43-floci auth can-i create pods -n default
kubectl --context=day43-floci auth can-i delete pods -n default
```

All four authorization checks returned `yes`. The single control-plane node `i-6672b1b2226e3d148.ec2.internal` was Ready. The client/server version skew warning was observed; using a separate compatible 1.34 client was recommended but its installation was not confirmed.

## 5. CoreDNS troubleshooting

```bash
kubectl --context=day43-floci get pods -n kube-system
kubectl --context=day43-floci describe pod -n kube-system coredns-7896679cc-b6gjr
kubectl --context=day43-floci rollout restart deployment/coredns -n kube-system
kubectl --context=day43-floci rollout status deployment/coredns -n kube-system
kubectl --context=day43-floci get pods -n kube-system
```

CoreDNS initially showed `ImagePullBackOff`. The image download failed on DNS resolution of `production.cloudfront.docker.com`. A rollout restart succeeded and the new CoreDNS Pod `coredns-6b955f9985-2bgz4` became Running and Ready. Later Service-name HTTP testing verified internal DNS functionality. A permanent external DNS repair was not established.

## 6. Nginx Deployment

The planned manifest `day43-web-deployment.yaml`:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: day43-web
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: day43-web
  template:
    metadata:
      labels:
        app: day43-web
    spec:
      containers:
        - name: nginx
          image: nginx:1.27
          ports:
            - name: http
              containerPort: 80
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: 300m
              memory: 256Mi
          readinessProbe:
            httpGet:
              path: /
              port: http
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /
              port: http
            periodSeconds: 10
```

```bash
kubectl --context=day43-floci apply -f day43-web-deployment.yaml
kubectl --context=day43-floci get deployment,rs,pods -n default -l app=day43-web
kubectl --context=day43-floci get deployment day43-web -n default
kubectl --context=day43-floci get pods -n default -l app=day43-web -o wide
```

The Deployment selector matches the Pod labels. Requests guide scheduling; limits constrain runtime resource usage. CPU units are millicores: `100m` is 0.1 CPU. Readiness controls eligibility for Service traffic; liveness can trigger container restarts. The configured requests and limits are per container; for two replicas the total requests are 200m CPU and 256Mi memory.

The manifest above reflects the lab configuration discussed during implementation; the local file itself and a final live spec dump were not supplied for independent comparison.

## 7. Diagnose Nginx ImagePullBackOff

Initially both Pods were scheduled and assigned IP addresses but remained 0/1 Ready. Events showed `ErrImagePull` and `ImagePullBackOff`, with the root error:

```text
lookup production.cloudfront.docker.com: Try again
```

Diagnostic commands:

```bash
kubectl --context=day43-floci describe pod day43-web-fcc69bf9-2ckxx -n default
getent hosts production.cloudfront.docker.com
getent hosts registry-1.docker.io
docker exec floci-aws-eks-day43-eks cat /etc/resolv.conf
docker exec floci-aws-eks-day43-eks nslookup production.cloudfront.docker.com
docker exec floci-aws-eks-day43-eks sh -c 'find /run /var/run /var/lib -type s -name "*containerd*.sock" 2>/dev/null'
```

DNS resolved successfully during later sampling, but that does not establish that the intermittent issue was permanently fixed. The containerd socket was found at `/run/k3s/containerd/containerd.sock`. The `k3s ctr` subcommand failed; standalone `ctr` was available.

A possible local workaround investigated was importing images from Docker into the Kubernetes runtime. The following is a troubleshooting option, **not a verified successful action in this lab**:

```bash
EKS_CONTAINER=floci-aws-eks-day43-eks
CTR_SOCKET=/run/k3s/containerd/containerd.sock
docker exec "$EKS_CONTAINER" ctr --address "$CTR_SOCKET" --namespace k8s.io images list
# Only after a successful Docker pull, and with matching image architecture:
set -o pipefail
docker pull nginx:1.27 && docker save nginx:1.27 | docker exec -i "$EKS_CONTAINER" ctr --address "$CTR_SOCKET" --namespace k8s.io images import -
docker pull curlimages/curl:8.10.1 && docker save curlimages/curl:8.10.1 | docker exec -i "$EKS_CONTAINER" ctr --address "$CTR_SOCKET" --namespace k8s.io images import -
```

Verified recovery: both original Pods eventually became `1/1 Running` with zero restarts and unchanged names. Later events confirmed the images were already present on the node. The exact mechanism by which the images became available was not confirmed.

## 8. ClusterIP Service and EndpointSlices

`day43-web-service.yaml` (planned configuration):

```yaml
apiVersion: v1
kind: Service
metadata:
  name: day43-web
  namespace: default
spec:
  type: ClusterIP
  selector:
    app: day43-web
  ports:
    - name: http
      port: 80
      targetPort: http
      protocol: TCP
```

```bash
kubectl --context=day43-floci apply -f day43-web-service.yaml
kubectl --context=day43-floci get svc day43-web -n default
kubectl --context=day43-floci describe endpointslices -n default \
  -l kubernetes.io/service-name=day43-web
```

The actual Service IP was `10.100.79.216`. The named target port resolves to container port 80. The Service name provides stable discovery; the EndpointSlice controller maintains backend addresses and readiness metadata.

## 9. Internal HTTP connectivity

```bash
kubectl --context=day43-floci run day43-curl -n default \
  --image=curlimages/curl:8.10.1 --restart=Never --rm -it \
  -- curl -I http://day43-web
```

Observed response on 2 December 2026 at 10:45:37 UTC:

```http
HTTP/1.1 200 OK
Server: nginx/1.27.5
Content-Type: text/html
Content-Length: 615
```

The first test produced an attach warning because the container had exited; kubectl fell back to logs and displayed the successful response. The temporary Pod was deleted. A HEAD request retrieves headers without a response body.

## 10. Self-healing demonstration

In an authenticated terminal, watch Pods using the isolated kubeconfig. A second terminal needs its own local credentials and kubeconfig selection. A new shell initially returned `context "day43-floci" does not exist`; it was not a cluster failure.

```bash
# Terminal 1
kubectl --context=day43-floci get pods -n default -l app=day43-web -w
# Terminal 2 (after confirming correct context and credentials)
kubectl --context=day43-floci delete pod day43-web-fcc69bf9-2ckxx -n default
```

For a rerun, select an actual current Pod name instead of the historical name above.

| Backend | Before | After |
|---|---|---|
| Deleted Pod | `2ckxx` / `10.42.0.8` | Absent from endpoints |
| Surviving Pod | `dm2sx` / `10.42.0.7` | Unchanged |
| Replacement | — | `rr67p` / `10.42.0.10` |

The ReplicaSet created the replacement automatically; the scheduler assigned it, kubelet started the container, and the EndpointSlice controller reflected the new ready backend.

```bash
kubectl --context=day43-floci get deployment day43-web -n default
kubectl --context=day43-floci get rs -n default -l app=day43-web
kubectl --context=day43-floci get pods -n default -l app=day43-web -o wide
kubectl --context=day43-floci get svc day43-web -n default
kubectl --context=day43-floci describe endpointslices -n default -l kubernetes.io/service-name=day43-web
```

Observed final Deployment: `2/2`, two up-to-date and two available replicas. ReplicaSet: `2 desired / 2 current / 2 ready`. EndpointSlice `day43-web-42wrh` contained both endpoints with `Ready: true`. The final Service-name curl test at 11:10:50 UTC returned `200 OK` again. This demonstrates recovery, not continuous zero-downtime availability.

## 11. Logs and events

```bash
kubectl --context=day43-floci logs -n default -l app=day43-web --prefix --tail=20
kubectl --context=day43-floci get events -n default --sort-by=.lastTimestamp
```

Both Pods logged successful `GET /` requests from `kube-probe/1.34`. The identical paths and user agents mean individual readiness and liveness requests cannot be distinguished from access logs alone.

The surviving Pod logged the final curl request:

```text
10.42.0.12 - - [02/Dec/2026:11:10:50 +0000] "HEAD / HTTP/1.1" 200 0 "-" "curl/8.10.1" "-"
```

The zero represents body bytes sent for HEAD, not an error. Events showed `Killing`, `SuccessfulCreate`, `Scheduled`, `Pulled` (image already present), `Created` and `Started`. This independently supports the replacement lifecycle. One curl request does not prove traffic distribution across both backends.

## 12. Safe cleanup

Capture evidence first. In a repeat lab, delete application resources before deleting the cluster:

```bash
kubectl --context=day43-floci delete -f day43-web-service.yaml
kubectl --context=day43-floci delete -f day43-web-deployment.yaml
```

Separate application deletion output was not supplied. The cluster itself was confirmed removed, including its Docker container.

```bash
# Local emulator credentials only
unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_SESSION_TOKEN AWS_SECURITY_TOKEN
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test
export AWS_ENDPOINT_URL=http://localhost:4566 AWS_DEFAULT_REGION=us-east-1
aws --endpoint-url http://localhost:4566 eks delete-cluster --name day43-eks --region us-east-1
aws --endpoint-url http://localhost:4566 eks list-clusters --region us-east-1
docker ps -a --filter name=floci-aws-eks-day43-eks
```

Observed `DELETING`, followed by `{"clusters": []}` and no matching Docker container.

After confirming cluster removal, delete only IAM credentials belonging exclusively to this lab:

```bash
aws --endpoint-url http://localhost:4566 iam list-access-keys --user-name day43-eks-admin
# For each lab-created key, substitute its actual ID:
aws --endpoint-url http://localhost:4566 iam delete-access-key --user-name day43-eks-admin --access-key-id YOUR_KEY_ID
aws --endpoint-url http://localhost:4566 iam delete-user --user-name day43-eks-admin
aws --endpoint-url http://localhost:4566 iam get-user --user-name day43-eks-admin
aws --endpoint-url http://localhost:4566 iam get-role --role-name floci-eks-cluster-role
```

Both final IAM lookups returned `NoSuchEntity`. The role was already absent before the explicit detach/delete attempts; the reason for its earlier removal is unknown. If the role exists in a future lab, detach the attached policy and delete the role only after verifying that it is not shared.

```bash
rm -f "$HOME/.kube/day43-floci.yaml"
unset KUBECONFIG AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_ENDPOINT_URL
unset AWS_DEFAULT_REGION AWS_REGION AWS_EC2_METADATA_DISABLED AWS_PAGER
unalias kubectl 2>/dev/null || true
kubectl config unset current-context
kubectl config get-contexts
test ! -e "$HOME/.kube/day43-floci.yaml" && echo 'Day 43 kubeconfig removed'
```

No active context was verified, and `day28-floci` and `kind-winter-arc` configurations remained. The earlier interactive file removal consumed pasted input; final removal of the isolated kubeconfig was not yet confirmed. The Floci emulator, ECR registry and OpsPulse control-plane container remained running. No global Docker prune was used.

## 13. Screenshot evidence guide

The `screenshots/` directory exists; filenames and contents have not been independently inspected. Add only screenshots actually captured. Suggested names below are not live image links; replace them with actual filenames before embedding images in this README.

| Suggested filename | Evidence to show |
|---|---|
| `01-environment.png` | CLI versions and Floci health |
| `02-iam-role.png` | Trust role and attached policy |
| `03-eks-active.png` | Simulated cluster and endpoint |
| `04-node-ready.png` | Node and Kubernetes versions |
| `05-coredns-error.png` | Image pull error |
| `06-coredns-recovery.png` | CoreDNS Running |
| `07-nginx-image-error.png` | Original Pod failure |
| `08-nginx-ready.png` | Two Ready original Pods |
| `09-service.png` | ClusterIP Service |
| `10-http-before.png` | Initial HTTP 200 |
| `11-self-healing.png` | Deletion and replacement |
| `12-endpointslice.png` | Updated ready endpoints |
| `13-final-deployment.png` | Final Deployment and Pod state |
| `14-http-after.png` | HTTP 200 after replacement |
| `15-logs.png` | Probe and HEAD logs |
| `16-events.png` | Replacement lifecycle |
| `17-cleanup.png` | Empty cluster list, preserved containers |
| `18-iam-cleanup.png` | IAM resources absent |

Example Markdown to use **only when the corresponding screenshot exists**:

```markdown
![Final application health](screenshots/13-final-deployment.png)
```

Redact credentials, tokens and signed image registry URL query parameters before committing evidence. Never commit kubeconfig or credential files.

## 14. Interview preparation

| Question | Answer |
|---|---|
| Deployment vs ReplicaSet? | Deployment manages rollout strategy and ReplicaSets; ReplicaSet maintains Pod count. |
| What happens when a managed Pod is deleted? | The controller creates a replacement to reconcile desired state. |
| Readiness vs liveness? | Readiness controls traffic eligibility; failed liveness checks can trigger container restarts. |
| Requests vs limits? | Requests inform scheduling; limits constrain consumption. |
| CPU 100m means? | One tenth of a CPU core. |
| Why use ClusterIP? | Stable internal Service discovery without external exposure. |
| Port vs targetPort? | Service listening port vs backend destination port. |
| What is EndpointSlice? | API object describing backend addresses, ports and conditions. |
| How does CoreDNS help? | Resolves Kubernetes Service DNS names. |
| ErrImagePull vs ImagePullBackOff? | Immediate pull failure vs delayed retry after repeated failures. |
| Why did a new terminal fail? | Shell-specific kubeconfig and credentials were not available. |
| Why does HEAD log zero bytes? | HEAD returns headers without the response body. |
| Does unsetting a context delete a cluster? | No; it only clears configuration selection. |
| Is two replicas on one node highly available? | Not against node failure. |
| Did this lab prove real AWS EKS provisioning? | No, it exercised an emulator and real local Kubernetes. |

## Conclusion

This lab demonstrated declarative deployment, resource configuration, health checking, Service discovery, troubleshooting, automatic Pod replacement and verified infrastructure cleanup in a local environment. The most important lesson was that application state is maintained by controllers, while Service discovery decouples clients from changing Pod addresses.

Remaining evidence limitations: permanent external DNS repair, successful manual image import, compatible kubectl installation, final live resource-spec inspection and isolated kubeconfig file removal were not independently confirmed. No real AWS billing claim is made beyond the fact that the demonstrated infrastructure was local.
