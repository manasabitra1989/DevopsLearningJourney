#!/usr/bin/env bash

NAMESPACE="day45-lab"
APP="web-demo"

KUBECTL="${HOME}/.local/bin/kubectl-1.34"

if [[ ! -x "$KUBECTL" ]]; then
  KUBECTL="kubectl"
fi

CONTEXT=$("$KUBECTL" config current-context)

if [[ "$CONTEXT" != "kind-opspulse" ]]; then
  echo "Unexpected Kubernetes context: $CONTEXT"
  exit 1
fi

section() {
  printf '\n===== %s =====\n' "$1"
}

section "Kubernetes Context"
echo "$CONTEXT"

section "Kubernetes Version"
"$KUBECTL" version

section "Metrics Server"
"$KUBECTL" get deployment metrics-server \
  -n kube-system

section "Metrics API"
"$KUBECTL" get apiservice \
  v1beta1.metrics.k8s.io

section "HPA Status"
"$KUBECTL" get hpa -n "$NAMESPACE"

section "HPA Conditions and Events"
"$KUBECTL" describe hpa "$APP" \
  -n "$NAMESPACE"

section "Deployment Status"
"$KUBECTL" get deployment "$APP" \
  -n "$NAMESPACE"

section "Resource Requests and Limits"
"$KUBECTL" get deployment "$APP" \
  -n "$NAMESPACE" \
  -o jsonpath='{.spec.template.spec.containers[*].resources}'
echo

section "ReplicaSets"
"$KUBECTL" get rs -n "$NAMESPACE"

section "Pods"
"$KUBECTL" get pods -n "$NAMESPACE" -o wide

section "Pod Metrics"
"$KUBECTL" top pods -n "$NAMESPACE"

section "Node Metrics"
"$KUBECTL" top nodes

section "Services"
"$KUBECTL" get svc -n "$NAMESPACE"

section "EndpointSlices"
"$KUBECTL" get endpointslices -n "$NAMESPACE"

section "Recent Events"
"$KUBECTL" get events -n "$NAMESPACE" \
  --sort-by=.lastTimestamp

section "Diagnostics Finished"
