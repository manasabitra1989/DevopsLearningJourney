# Day 42 – AWS EKS: Autoscaling

## Overview
This exercise studies application replica scaling and worker-node capacity scaling in Kubernetes and Amazon EKS. The design is complete; practical execution and AWS inspection are not yet verified. Use a disposable local cluster for experiments. AWS scaling requires explicit approval.

## Task A – Autoscaler comparison
| Component | Scales | Trigger | Requirements |
|---|---|---|---|
| HPA | Pod replicas | CPU, memory or other configured metrics | Scalable target, metrics API, resource requests for utilization metrics, min/max replicas |
| Cluster Autoscaler | Configured node groups | Unschedulable Pods that could fit on added nodes | Compatible node groups, min/max, discovery, IAM on AWS |
| Karpenter | Worker compute capacity | Unschedulable Pod requirements | NodePool, EC2NodeClass, IAM and suitable EC2 capacity |

## Architecture
![Autoscaling flow](AutoscalingFlow.png)

Load increases → resource metrics → HPA → Deployment/ReplicaSet → scheduler → node autoscaler if suitable capacity is missing → new Ready nodes → scheduled Pods. The Service retains its stable address while EndpointSlices track matching backends.

## Task B – Read-only inspection
```bash
kubectl config current-context
kubectl get nodes
kubectl get pods -A
kubectl top nodes
kubectl top pods -A
kubectl get hpa -A
kubectl get deployment metrics-server -n kube-system
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl get events -A --sort-by=.lastTimestamp
```
Record actual outputs in screenshots/ or notes/. Missing HPA resources may be normal; missing metrics require investigation.

## Task C – HPA design
![HPA scaling guide](HPAScalingGuide.png)

Deployment: web-app; port 8080; CPU request 200m; memory request 64Mi; target CPU utilization 60%; min 2; max 6. Target usage is 120m per Pod on average. At 180m average usage, utilization is 90%; with two replicas the simplified recommendation is ceil(2 × 90/60) = 3. Actual decisions also depend on tolerance, readiness, missing metrics and scaling policies.

Confirm the context is a disposable local cluster before applying. Use a fresh namespace to avoid modifying existing workloads.
```bash
kubectl create namespace day42-docs
kubectl apply -n day42-docs -f web-app.yaml -f web-app-hpa.yaml -f web-app-service.yaml
kubectl rollout status deployment/web-app -n day42-docs
kubectl get hpa -n day42-docs
kubectl describe hpa web-app-hpa -n day42-docs
kubectl get pods -n day42-docs -o wide
kubectl top pods -n day42-docs
kubectl get endpointslices -n day42-docs -l kubernetes.io/service-name=web-app
```
The reference HTTP echo image is lightweight and may not generate sufficient CPU demand to demonstrate scale-up. The HPA design does not require a successful load test. Do not claim observed scaling without evidence.

## Task D – Node autoscaling
HPA adjusts desired replicas, not node count. Pods can be unschedulable due to insufficient CPU/memory requests capacity, node selectors, taints/tolerations, affinity or PVC/zone constraints. Scheduler evaluates requests against allocatable capacity. Cluster Autoscaler changes suitable managed node-group desired size within min/max. Karpenter selects suitable capacity under NodePool and EC2NodeClass constraints. Avoid uncoordinated overlapping provisioning.
```bash
kubectl get pods -A --field-selector=status.phase=Pending
kubectl describe pod POD_NAME -n NAMESPACE
kubectl describe nodes
kubectl get nodes --show-labels
kubectl get pvc -A
```
Replace placeholders before execution.

## Task E – Optional AWS inspection (existing approved cluster only)
```bash
aws eks list-nodegroups --cluster-name "$CLUSTER_NAME" --region "$REGION"
aws eks describe-nodegroup --cluster-name "$CLUSTER_NAME" --nodegroup-name "$NODEGROUP_NAME" --region "$REGION" --query 'nodegroup.scalingConfig'
kubectl get deployments -A | grep -Ei 'cluster-autoscaler|karpenter'
```
Set variables to actual approved cluster details first and verify kubectl context. Do not install autoscalers or increase node limits without approval. EC2, EKS, EBS, NAT, load balancers, public IPv4 and data transfer can incur charges. AWS Budgets alerts are not a hard cap.

## Task F – Troubleshooting
| Symptom | Checks |
|---|---|
| Unknown HPA metrics | Metrics Server, metrics API, CPU requests, HPA events |
| No scale-up | Actual utilization, target, replica limits, workload traffic |
| Pending Pods | Pod events, allocatable resources, selectors, taints, affinity, storage |
| No node scale-up | Autoscaler logs, node-group max, IAM, discovery tags, EC2 capacity |
| Unexpected costs | Running nodes, instance types, test workloads, scale-down policies |

## Task G – Interview revision
HPA decides how many Pods; ReplicaSet reconciles Pod count; scheduler decides where; node autoscaler provides capacity. Running is not necessarily Ready. EndpointSlices track backend addresses and readiness; Service existence alone does not prove connectivity.

## Evidence and cleanup
See screenshots/README.md for evidence checklist. All numeric scenarios are illustrative, not measured results. After collecting evidence, delete the namespace only if it was created exclusively for this lab:
```bash
kubectl delete namespace day42-docs
```
No AWS provisioning is required for the design exercise.

## References
- [Day 42 reference repository](https://github.com/manasabitra1989/DevOps-Winter-Arc/tree/main/Week6-AWS-EKS/day42-Autoscaling)
- DevOps Winter Arc Day 42 AWS EKS Autoscaling assignment PDF
