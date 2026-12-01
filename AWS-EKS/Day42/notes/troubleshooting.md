# Troubleshooting notes
## Unknown metrics
Check metrics-server deployment, metrics API availability, kubectl top, CPU requests on relevant containers, and HPA conditions/events.
## Pending Pods
Inspect Pod events first. Check CPU/memory requests against allocatable capacity, selectors, taints, affinity and PVC/zone compatibility. Pending can also reflect startup failures; only unschedulable Pods that would fit suitable new nodes trigger capacity-based provisioning.
## Actual results
- Context: not verified
- Metrics API: not verified
- HPA status: not verified
- Pending Pod experiment: not verified
- AWS lab: not performed or verified in this conversation
