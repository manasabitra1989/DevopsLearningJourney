# Day 41 – AWS EKS: EBS & EFS Storage

**DevOps Winter Arc | Week 6 | 30 November 2026**

## Overview and completion status

Day 41 covers persistent Kubernetes storage, PV/PVC/StorageClass, CSI drivers, AWS EBS and EFS, provisioning, design, and production troubleshooting. The learning day is closed; practical execution is documented separately to avoid claiming unverified results.

| Activity | Status |
|---|---|
| Sections 1–4: storage fundamentals, EBS, EFS, CSI | Theory completed |
| Task A: four storage decisions | Completed as discussion |
| Task B: inspect existing Kubernetes storage | Deferred; no terminal outputs supplied |
| Task C: provisioning flow | Theory completed |
| Task D: two storage designs | Design completed; manifests not deployed |
| Task E: optional cloud lab | Skipped to avoid charges |
| Section 8: production troubleshooting | Scenarios discussed |
| Sections 9–12: interview and revision | Included in this README; independent practice not verified |

**Environment:** Intended practice environment is the existing WSL2/Docker/kind setup, if available. No live cluster state was verified. No new AWS resources were provisioned as part of this guided exercise. An account-wide cost audit was not performed.

## 1. Kubernetes storage fundamentals

Pods and containers are replaceable. Data written only into a container's writable layer can disappear when the container is replaced. Persistent storage separates the storage lifecycle from the Pod lifecycle.

| Component | Responsibility | Memory aid |
|---|---|---|
| PV | Cluster-scoped resource representing backing storage | Resource |
| PVC | Namespaced request for capacity and access mode | Request |
| StorageClass | Defines provisioner and storage parameters | Configuration |
| CSI driver | Implements storage-specific operations | Connector |
| Pod | References a claim and consumes its storage | Consumer |

Access modes: `ReadWriteOnce` (RWO) permits read-write mounting from one node; multiple Pods on that node may share it. `ReadWriteMany` (RWX) permits read-write mounting from multiple nodes. `ReadOnlyMany` (ROX) permits read-only mounting from multiple nodes. `ReadWriteOncePod` (RWOP) restricts read-write mounting to one Pod with supported CSI storage.

```mermaid
flowchart TD
 A[Original database Pod] --> B[PVC]
 C[Replacement database Pod] --> B
 B --> D[PV]
 D --> E[Persistent storage]
```

Persistence is not a backup. If storage is deleted, corrupted, or unavailable, recovery may require snapshots or backups.

## 2. Amazon EBS – Elastic Block Store

EBS provides persistent block devices, typically attached to EC2 worker nodes in the same Availability Zone. It is suitable for dedicated database disks and many stateful workloads. A typical design uses encrypted gp3 storage and RWO access.

- EBS volumes are AZ-specific; direct cross-AZ attachment is unsupported.
- A replacement Pod can use the same PVC on a healthy compatible node in the original AZ after safe detachment from the failed node.
- PV node affinity normally guides scheduling; explicit Pod node affinity is not always necessary.
- If the entire AZ fails, database replication or snapshot-based recovery into a new volume in another AZ is needed.
- Costs depend on provisioned capacity and applicable performance settings; snapshots can also incur charges.

```mermaid
flowchart LR
 subgraph AZA[Availability Zone A]
 A[Failed worker] -. old attachment .-> V[EBS volume]
 B[Healthy worker / replacement Pod] --> V
 end
 subgraph AZB[Availability Zone B]
 C[Worker in another AZ]
 end
 C -. Cannot attach directly .-> V
```

## 3. Amazon EFS – Elastic File System

EFS is managed network file storage using NFS. Regional EFS supports shared access from multiple nodes across AZs through appropriate mount targets and network configuration. Typical workloads include shared uploads, documents and website files.

```mermaid
flowchart TD
 A[Web Pod 1 / AZ A] --> M1[Mount target A]
 B[Web Pod 2 / AZ B] --> M2[Mount target B]
 C[Web Pod 3 / AZ C] --> M3[Mount target C]
 M1 --> E[Regional EFS shared filesystem]
 M2 --> E
 M3 --> E
```

Mount targets are network endpoints, not load balancer target groups. The NFS port is TCP 2049. The mount-target security group should allow inbound TCP 2049 from the appropriate client/worker security group; the client needs corresponding outbound access. Check DNS, routing, NACLs and POSIX/access-point permissions as applicable.

| Feature | EBS | EFS |
|---|---|---|
| Storage | Block | File |
| Typical access | RWO | RWX |
| Capacity | Provisioned | Elastic usage |
| Availability | Single AZ per volume | Multi-AZ with Regional EFS |
| Use case | Database disk | Shared uploads/documents |
| Driver | `ebs.csi.aws.com` | `efs.csi.aws.com` |
| NFS port | Not applicable | TCP 2049 |
| Backup | EBS snapshots | AWS Backup or appropriate backup strategy |
| Trade-off | Attachment/topology limits | Network dependency, throughput and file permissions |

## 4. CSI drivers

Container Storage Interface is the standard interface for Kubernetes storage operations. The EBS CSI driver provisions EBS volumes; standard EFS CSI dynamic provisioning creates access points on an existing EFS filesystem.

| CSI Controller | CSI Node Plugin |
|---|---|
| Typically a Deployment | Typically a DaemonSet on eligible nodes |
| Provision/delete storage | Prepare and mount/unmount storage |
| AWS API calls and attachment operations where supported | Node-level storage operations |

Use a dedicated least-privilege IAM role through IRSA or EKS Pod Identity where supported. Example EBS API actions include `ec2:CreateVolume`, `ec2:AttachVolume`, `ec2:DetachVolume`, `ec2:DeleteVolume`; EFS access-point management may require `elasticfilesystem:CreateAccessPoint` and related permissions. These are examples, not complete IAM policies. A Running controller can still fail AWS API authorization.

## 5. Task A – Storage decisions

| Scenario | Choice and justification |
|---|---|
| Database with dedicated disk | EBS, RWO, low-latency block access; same-AZ recovery and backups required. |
| Multiple web Pods sharing uploads | Regional EFS, RWX, network file access across AZs; depends on mount targets, network and throughput. |
| Data survives Pod replacement | Either EBS or EFS, depending on access mode, performance and topology; reuse the correct PVC and protect underlying storage. |
| Shared documents folder | Regional EFS, RWX; multiple nodes access common files; manage POSIX permissions and concurrent writes. |

## 6. Task B – Read-only cluster inspection (practice pending)

Run only against the intended local cluster. The following commands were discussed, not executed during the guided session.

```bash
docker --version
kind version
kubectl version --client
kind get clusters
kubectl config get-contexts
kubectl config current-context
```

Confirm the active context is the intended local kind cluster before continuing. If no cluster exists, record that instead of provisioning AWS resources.

```bash
kubectl get nodes
kubectl get storageclass
kubectl get pv
kubectl get pvc -A
kubectl get csidrivers
kubectl get pods -A
kubectl get events -A --sort-by=.lastTimestamp
```

| Command | Purpose |
|---|---|
| `get nodes` | Node readiness |
| `get storageclass` | Available provisioning configurations |
| `get pv` | Existing storage resources |
| `get pvc -A` | Claims across namespaces |
| `get csidrivers` | Registered CSI drivers |
| `get pods -A` | Workload and component health |
| `get events` | Recent scheduling, provisioning and mounting errors |

If a PVC is available, substitute actual names below:

```bash
kubectl describe pvc PVC_NAME -n NAMESPACE
kubectl describe pv PV_NAME
kubectl get storageclass STORAGECLASS_NAME -o yaml
```

Record: namespace, PVC name, capacity, access mode, StorageClass, bound PV, status, reclaim policy and events. Empty results are valid; do not fabricate screenshots or create cloud storage merely to obtain output. A local provisioner is not evidence of AWS CSI functionality.

## 7. Task C – Storage provisioning flow

```mermaid
flowchart TD
 A[Pod references PVC] --> B[PVC requests capacity and access mode]
 B --> C[StorageClass identifies provisioner]
 C --> D[CSI controller]
 D --> E[AWS EBS volume or EFS access point]
 E --> F[PV created and bound to PVC]
 F --> G[Attachment if required and node mount]
 G --> H[Application reads and writes data]
```

### Static vs dynamic provisioning

| Static | Dynamic |
|---|---|
| Administrator creates backing storage and PV first | PVC triggers provisioning using a suitable StorageClass |
| Claim binds to an existing compatible PV | Provisioner creates backing resource and PV |
| Useful for existing storage migration | Useful for automated deployments |

PVCs abstract the storage implementation away from the Pod. Pods reference the claim name rather than the AWS volume ID.

### Binding modes

- `Immediate`: provisioning/binding begins when a claim is created, without waiting for consuming Pod scheduling constraints.
- `WaitForFirstConsumer`: waits until a consuming Pod exists and scheduling requirements are considered, helping choose compatible topology for EBS.
- Delayed binding is not itself an error; it does not move an existing EBS volume across AZs.

Pending PVC checks: events, StorageClass, driver health, IAM, capacity/quotas, access modes, parameters, topology, and consumer Pod scheduling.

## 8. Task D – Storage designs (not deployed)

All names, sizes and parameters below are illustrative design choices. Verify actual cluster configuration before use. The namespace `demo` must exist for namespaced resources. These examples target standard EBS CSI, not EKS Auto Mode-specific provisioning. Do not apply to AWS without approval.

### Design 1: EBS database PVC

`ebs-storageclass.yaml`

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: ebs-gp3
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  encrypted: "true"
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Retain
allowVolumeExpansion: true
```

`ebs-pvc.yaml`

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: database-pvc
  namespace: demo
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: ebs-gp3
  resources:
    requests:
      storage: 20Gi
```

Illustrative Pod mount configuration (not a complete PostgreSQL workload; database credentials and other production settings omitted):

```yaml
# Under the container specification:
volumeMounts:
  - name: database-storage
    mountPath: /var/lib/postgresql/data
# Under the Pod specification:
volumes:
  - name: database-storage
    persistentVolumeClaim:
      claimName: database-pvc
```

The StorageClass selects gp3, encryption and delayed provisioning. The PVC requests 20Gi with RWO. The mount name matches the volume name, and the claim name matches the PVC. `Retain` protects against automatic backing-storage deletion after claim removal, but requires manual lifecycle management and may incur continued charges.

### Design 2: EFS shared web storage

`efs-storageclass.yaml`

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: efs-sc
provisioner: efs.csi.aws.com
parameters:
  provisioningMode: efs-ap
  fileSystemId: fs-XXXXXXXX
  directoryPerms: "750"
reclaimPolicy: Retain
```

`efs-pvc.yaml`

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: web-efs-pvc
  namespace: demo
spec:
  accessModes:
    - ReadWriteMany
  storageClassName: efs-sc
  resources:
    requests:
      storage: 10Gi
```

`web-deployment.yaml`

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-app
  namespace: demo
spec:
  replicas: 3
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
        - name: nginx
          image: nginx:alpine
          volumeMounts:
            - name: shared-storage
              mountPath: /uploads
      volumes:
        - name: shared-storage
          persistentVolumeClaim:
            claimName: web-efs-pvc
```

Replace `fs-XXXXXXXX` with an approved existing EFS filesystem ID. `efs-ap` provisions an access point; `directoryPerms` configures the access-point root directory permissions. The 10Gi claim is not a hard EFS quota. All replicas reference one PVC. nginx here demonstrates mounting only, not upload functionality; spreading replicas across AZs requires additional scheduling configuration.

### IAM, networking and security

- EBS: correct CSI IAM role and AWS API connectivity; volume and node in same AZ; no NFS port requirement.
- EFS: correct CSI IAM role for access-point operations; mount targets, routing, DNS and NFS TCP 2049; verify applicable filesystem and access point permissions.
- EFS mount-target SG inbound TCP 2049 from appropriate worker/client SG; worker/client SG outbound TCP 2049 to mount-target SG. Security groups are stateful; NACLs are stateless and must allow appropriate return traffic.

## 9. Task E – Optional lab (skipped)

Cloud lab was not approved or executed. For later local practice, use an existing local StorageClass, a disposable namespace and test data only. Confirm context before creating anything. The following is a suggested extension, not a record of executed commands.

Create a PVC using a verified local StorageClass (replace `LOCAL_STORAGECLASS`):

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: persistence-test
  namespace: day41-lab
spec:
  storageClassName: LOCAL_STORAGECLASS
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
```

Save as `local-pvc.yaml`. Save the following as `local-pod.yaml`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: persistence-test
  namespace: day41-lab
spec:
  containers:
    - name: test
      image: busybox:1.36
      command: ["sh", "-c", "sleep 3600"]
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: persistence-test
```

```bash
# Only after confirming local context and that day41-lab does not already exist
kubectl config current-context
kubectl get storageclass
kubectl create namespace day41-lab
kubectl apply -f local-pvc.yaml
kubectl apply -f local-pod.yaml
kubectl wait --for=condition=Ready pod/persistence-test -n day41-lab --timeout=120s
kubectl get pvc -n day41-lab
kubectl exec -n day41-lab persistence-test -- sh -c 'echo day41-persistent-data > /data/test.txt'
kubectl delete pod persistence-test -n day41-lab
kubectl apply -f local-pod.yaml
kubectl wait --for=condition=Ready pod/persistence-test -n day41-lab --timeout=120s
kubectl exec -n day41-lab persistence-test -- cat /data/test.txt
```

Expected output (not observed): `day41-persistent-data`. This demonstrates local Pod replacement persistence, not AWS EBS/EFS or cross-AZ behaviour. If any step fails, stop and inspect events rather than proceeding blindly.

Cleanup only disposable resources created by this lab, after checking the bound PV reclaim policy:

```bash
kubectl get pvc -n day41-lab -o wide
kubectl get pv
# After verifying ownership and reclaim policy:
kubectl delete pod persistence-test -n day41-lab
kubectl delete pvc persistence-test -n day41-lab
kubectl delete namespace day41-lab
kubectl get pv
```

If a retained PV/backing resource remains, investigate it separately; do not delete shared storage.

## 10. Section 8 – Production troubleshooting runbook

All errors below are illustrative scenarios, not observed terminal errors.

| Symptom | Likely causes | First checks / resolution |
|---|---|---|
| PVC Pending | Missing StorageClass, unhealthy CSI, IAM deny, invalid parameters, quota, unsupported access mode | Describe PVC; inspect events and controller logs; correct identified cause |
| Waiting for first consumer | No consuming Pod or scheduling issue | Create/inspect intended consuming workload; check scheduling |
| EBS FailedAttachVolume | AZ mismatch, attachment limit, old attachment, IAM | Check PV topology, node labels, VolumeAttachment and controller logs; safe same-AZ recovery |
| Pod ContainerCreating | Attachment/mount failure, unhealthy node plugin; possibly non-storage issue | Describe Pod; check FailedMount, node plugin, image/network events |
| EFS mount timeout | Missing/unavailable mount target, NFS blocked, DNS/routing/NACL issue | Verify mount target and TCP 2049 from affected worker; check CSI node plugin |
| Data missing after Pod replacement | Writable layer used, wrong claim or mount path, storage reclaimed | Verify original claim and app data directory; investigate backups; do not delete claims blindly |

### Command reference and why

```bash
# Identify affected Pod and node
kubectl get pods -A -o wide
kubectl describe pod POD_NAME -n NAMESPACE
# Inspect storage and topology
kubectl get pvc -A
kubectl describe pvc PVC_NAME -n NAMESPACE
kubectl get pv
kubectl describe pv PV_NAME
kubectl get storageclass -o yaml
kubectl get nodes -L topology.kubernetes.io/zone
kubectl get volumeattachments
# Inspect drivers and recent errors
kubectl get csidrivers
kubectl get deployments -n kube-system
kubectl get daemonsets -n kube-system
kubectl get pods -n kube-system -o wide
kubectl get events -A --sort-by=.lastTimestamp
# Inspect actual application configuration and filesystem
kubectl get pod POD_NAME -n NAMESPACE -o yaml
kubectl exec POD_NAME -n NAMESPACE -- df -h
```

For standard EBS add-on names (confirm names first):

```bash
kubectl logs -n kube-system deployment/ebs-csi-controller -c ebs-plugin --tail=100
kubectl get serviceaccount ebs-csi-controller-sa -n kube-system -o yaml
```

For EFS, from an appropriate worker-node diagnostic environment with tools installed (replace the placeholder with the actual DNS name):

```bash
nslookup EFS_DNS_NAME
nc -vz -w 5 EFS_DNS_NAME 2049
```

DNS resolution confirms name lookup; netcat tests TCP connectivity, not successful NFS mounting. `df -h` requires a running container with the utility available.

### Answer practice and corrections from today's discussion

1. **Database data loss:** Identified the container writable layer and lack of persistence. Improvement: verify Bound PVC, original PV, correct mount path and database data directory. Adding a PVC cannot recover already lost records.
2. **Cross-AZ EBS failure:** Correctly identified AZ mismatch and same-AZ scheduling. Improvement: ensure healthy worker capacity in the original AZ; PV node affinity normally enforces topology. Use replication or snapshot recovery for full AZ loss.
3. **EFS mount timeout:** Correctly identified network storage, NFS and security groups. Improvement: terminology is *mount target*, not target group; also check DNS, routes, NACLs, CSI node plugin and access-point configuration.
4. **CSI UnauthorizedOperation:** The controller may be Running but lack `ec2:CreateVolume` authorization. Inspect role association, IRSA/Pod Identity, permissions boundaries and explicit denies; correct least-privilege permissions and verify PVC binding.
5. **WaitForFirstConsumer:** Pending without a consumer is expected; create the intended consuming workload and inspect scheduling rather than treating it as a broken CSI driver.

## 11. Section 9 – Interview questions and answers

1. **What is a PV?** A cluster-scoped storage resource representing backing storage.
2. **What is a PVC?** A namespaced storage request specifying capacity, access mode and optionally StorageClass.
3. **What is a StorageClass?** A definition of dynamic provisioning configuration and provisioner.
4. **What is a CSI driver?** Storage-specific integration implementing supported provisioning, attachment and mounting operations.
5. **What is EBS?** Persistent AWS block storage, commonly used for database disks.
6. **What is EFS?** Managed shared NFS file storage accessible from multiple clients.
7. **EBS vs EFS?** EBS is typically dedicated AZ-specific block storage; EFS is shared network file storage.
8. **EBS CSI driver?** `ebs.csi.aws.com`, supporting EBS volume lifecycle operations.
9. **EFS CSI driver?** `efs.csi.aws.com`, supporting EFS mounts and access-point provisioning.
10. **RWO?** Read-write mounting by one node at a time; not necessarily one Pod.
11. **RWX?** Read-write mounting by multiple nodes when supported.
12. **Why is EBS AZ-specific?** A volume can directly attach only to compatible instances in its AZ.
13. **Why EFS for multiple web Pods?** It provides shared files across nodes and configured AZs.
14. **Dynamic provisioning?** Automated provisioning triggered by a PVC using a suitable StorageClass.
15. **Static provisioning?** An administrator provides backing storage and a PV beforehand.
16. **Why PVC Pending?** Check events, class, driver, access mode, capacity, IAM, topology and delayed binding.
17. **Why TCP 2049?** EFS uses NFS for filesystem access.
18. **Does deleting a PVC always delete storage?** No. It depends on reclaim policy and provisioner. Retain requires manual management; Delete normally removes the provisioned backing resource as supported by the driver.

## 12. Final verification and deliverables

- [x] Explain PV, PVC, StorageClass and CSI.
- [x] Compare EBS and EFS and answer four storage scenarios.
- [x] Document static/dynamic provisioning and topology.
- [x] Design EBS and EFS manifests (theory).
- [x] Discuss production troubleshooting scenarios.
- [x] Include interview questions and practice commands.
- [ ] Capture actual local StorageClass/PV/PVC/CSI outputs (Task B deferred).
- [ ] Optional local persistence demonstration (not performed).
- [ ] Verify account-wide AWS inventory/cost if needed (not performed).

**Cost and safety:** No cloud provisioning was undertaken in this exercise. EKS, EC2, EBS, snapshots, EFS and networking can incur costs. Retained storage may remain billable. Budget alerts are not a hard cap. Never delete production or shared storage for practice.

## References and existing diagrams

- [Day 41 repository reference](https://github.com/manasabitra1989/DevOps-Winter-Arc/tree/main/Week6-AWS-EKS/day41-EBS-EFS-Storage)
- Day 41 assignment PDF: `DevOps_Winter_Arc_Day41_EKS_EBS_EFS_Storage.pdf`
- [Storage concepts](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/StorageConcepts.png)
- [EBS architecture](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/AmazonEBS.png)
- [EFS architecture](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/AmazonEFS.png)
- [CSI architecture](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/EBS-CSI_%20EFS-CSI.png)
- [Provisioning flow](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/Kubernetes%20Storage%20Provisioning.png)
- [Storage designs](https://github.com/manasabitra1989/DevOps-Winter-Arc/blob/main/Week6-AWS-EKS/day41-EBS-EFS-Storage/EKS%20Storage%20Designs_%20EBS%20and%20EFS.png)

**Key takeaway:** EBS = dedicated block storage; EFS = shared network storage; PV = resource; PVC = request; StorageClass = configuration; CSI = storage integration.
