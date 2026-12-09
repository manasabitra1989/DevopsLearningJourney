#!/usr/bin/env bash

# Day 46 - Kubernetes workload smoke tests

set -u
set -o pipefail

CONTEXT="kind-opspulse"
NAMESPACE="day46-lab"

KUBECTL="${KUBECTL:-kubectl}"

PASSED=0
FAILED=0

k() {
    "$KUBECTL" \
        --context "$CONTEXT" \
        --request-timeout=30s \
        -n "$NAMESPACE" "$@"
}

pass() {
    printf '[PASS] %s\n' "$1"
    PASSED=$((PASSED + 1))
}

fail() {
    printf '[FAIL] %s\n' "$1"
    FAILED=$((FAILED + 1))
}

check_equal() {
    local description="$1"
    local actual="$2"
    local expected="$3"

    if [[ "$actual" == "$expected" ]]; then
        pass "$description: $actual"
    else
        fail "$description: expected $expected, got $actual"
    fi
}

echo "=========================================="
echo " DAY 46 - KUBERNETES HEALTH CHECK"
echo "=========================================="
date -u

# Environment validation

echo
echo "===== ENVIRONMENT ====="

CURRENT_CONTEXT=$("$KUBECTL" config current-context 2>/dev/null)

if [[ "$CURRENT_CONTEXT" != "$CONTEXT" ]]; then
    fail "Unexpected context: $CURRENT_CONTEXT"
    exit 1
fi

pass "Kubernetes context: $CONTEXT"

if k get namespace "$NAMESPACE" >/dev/null 2>&1; then
    pass "Namespace exists: $NAMESPACE"
else
    fail "Namespace unavailable"
    exit 1
fi

# StatefulSet validation

echo
echo "===== STATEFULSET ====="

DESIRED=$(k get sts web-stateful \
    -o jsonpath='{.spec.replicas}' 2>/dev/null)

READY=$(k get sts web-stateful \
    -o jsonpath='{.status.readyReplicas}' 2>/dev/null)

check_equal "Desired replicas" "$DESIRED" "2"
check_equal "Ready replicas" "$READY" "2"

for i in 0 1; do
    POD="web-stateful-$i"

    if k wait --for=condition=Ready \
        "pod/$POD" --timeout=15s >/dev/null 2>&1; then
        pass "$POD is Ready"
    else
        fail "$POD is not Ready"
    fi
done

# Service validation

echo
echo "===== HEADLESS SERVICE ====="

CLUSTER_IP=$(k get svc web-headless \
    -o jsonpath='{.spec.clusterIP}' 2>/dev/null)

check_equal "Headless Service ClusterIP" \
    "$CLUSTER_IP" "None"

if ENDPOINTS=$(k get endpointslices \
    -l kubernetes.io/service-name=web-headless \
    -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' \
    2>/dev/null); then

    ENDPOINT_COUNT=$(printf '%s\n' "$ENDPOINTS" |
        awk 'NF' | sort -u | wc -l)

    check_equal "Ready endpoint addresses" \
        "$ENDPOINT_COUNT" "2"
else
    fail "Unable to retrieve EndpointSlices"
fi

# DNS and HTTP validation

echo
echo "===== DNS AND HTTP ====="

if k wait --for=condition=Ready \
    pod/dns-client --timeout=15s >/dev/null 2>&1; then

    pass "DNS client is Ready"

    for i in 0 1; do
        HOST="web-stateful-${i}.web-headless"
        FQDN="${HOST}.${NAMESPACE}.svc.cluster.local"

        if k exec dns-client -- \
            nslookup "$FQDN" >/dev/null 2>&1; then
            pass "DNS resolution: $HOST"
        else
            fail "DNS resolution: $HOST"
        fi

        if RESPONSE=$(k exec dns-client -- \
            wget -qO- -T 5 "http://$HOST" \
            2>/dev/null); then

            check_equal "HTTP response from $HOST" \
                "$RESPONSE" "Hello from web-stateful-$i"
        else
            fail "HTTP request failed: $HOST"
        fi
    done

else
    fail "DNS client unavailable"
fi

# Custom DaemonSet validation

echo
echo "===== CUSTOM DAEMONSET ====="

DS_DESIRED=$(k get ds node-observer \
    -o jsonpath='{.status.desiredNumberScheduled}' \
    2>/dev/null)

DS_CURRENT=$(k get ds node-observer \
    -o jsonpath='{.status.currentNumberScheduled}' \
    2>/dev/null)

DS_READY=$(k get ds node-observer \
    -o jsonpath='{.status.numberReady}' \
    2>/dev/null)

check_equal "DaemonSet desired" "$DS_DESIRED" "1"
check_equal "DaemonSet current" "$DS_CURRENT" "1"
check_equal "DaemonSet ready" "$DS_READY" "1"

if k wait --for=condition=Ready pod \
    -l app=node-observer \
    --timeout=15s >/dev/null 2>&1; then

    pass "Observer Pod is Ready"
else
    fail "Observer Pod is not Ready"
fi

# System DaemonSet validation

echo
echo "===== SYSTEM DAEMONSETS ====="

for DS in kindnet kube-proxy; do

    SYSTEM_DESIRED=$(k get ds "$DS" \
        -n kube-system \
        -o jsonpath='{.status.desiredNumberScheduled}' \
        2>/dev/null)

    SYSTEM_READY=$(k get ds "$DS" \
        -n kube-system \
        -o jsonpath='{.status.numberReady}' \
        2>/dev/null)

    if [[ "$SYSTEM_DESIRED" =~ ^[1-9][0-9]*$ ]] &&
       [[ "$SYSTEM_DESIRED" == "$SYSTEM_READY" ]]; then

        pass "$DS: $SYSTEM_READY/$SYSTEM_DESIRED Ready"
    else
        fail "$DS: $SYSTEM_READY/$SYSTEM_DESIRED Ready"
    fi

done

# Final result

echo
echo "=========================================="
echo " HEALTH CHECK SUMMARY"
echo "=========================================="

echo "Passed checks: $PASSED"
echo "Failed checks: $FAILED"
echo "Total checks:  $((PASSED + FAILED))"

if [[ "$FAILED" -eq 0 ]]; then
    echo "RESULT: ALL HEALTH CHECKS PASSED"
    echo "=========================================="
    exit 0
else
    echo "RESULT: HEALTH CHECK FAILED"
    echo "=========================================="
    exit 1
fi
