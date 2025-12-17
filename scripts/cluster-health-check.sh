#!/bin/bash
# Cluster Health Check Script
# Validates Kubernetes cluster health and reports issues

set -euo pipefail

NAMESPACE="${1:-}"
OUTPUT_FORMAT="${2:-text}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

ERRORS=0
WARNINGS=0

check_pass() { echo -e "${GREEN}✓${NC} $1"; }
check_fail() { echo -e "${RED}✗${NC} $1"; ((ERRORS++)); }
check_warn() { echo -e "${YELLOW}⚠${NC} $1"; ((WARNINGS++)); }

echo "=========================================="
echo "Kubernetes Cluster Health Check"
echo "=========================================="
echo ""

# Check kubectl connectivity
echo "Checking cluster connectivity..."
if kubectl cluster-info &>/dev/null; then
    check_pass "Cluster is reachable"
else
    check_fail "Cannot connect to cluster"
    exit 1
fi

# Check node status
echo ""
echo "Checking node status..."
NOT_READY=$(kubectl get nodes --no-headers | grep -v " Ready" | wc -l)
TOTAL_NODES=$(kubectl get nodes --no-headers | wc -l)

if [[ "$NOT_READY" -eq 0 ]]; then
    check_pass "All $TOTAL_NODES nodes are Ready"
else
    check_fail "$NOT_READY of $TOTAL_NODES nodes are not Ready"
    kubectl get nodes | grep -v " Ready"
fi

# Check system pods
echo ""
echo "Checking system pods..."
FAILED_SYSTEM=$(kubectl get pods -n kube-system --no-headers | grep -v "Running\|Completed" | wc -l)

if [[ "$FAILED_SYSTEM" -eq 0 ]]; then
    check_pass "All kube-system pods are healthy"
else
    check_fail "$FAILED_SYSTEM pods in kube-system are not healthy"
    kubectl get pods -n kube-system | grep -v "Running\|Completed"
fi

# Check for pods not running
echo ""
echo "Checking pod health..."
if [[ -n "$NAMESPACE" ]]; then
    NAMESPACES="$NAMESPACE"
else
    NAMESPACES=$(kubectl get ns -o jsonpath='{.items[*].metadata.name}')
fi

for ns in $NAMESPACES; do
    FAILED=$(kubectl get pods -n "$ns" --no-headers 2>/dev/null | grep -v "Running\|Completed\|Succeeded" | wc -l)
    if [[ "$FAILED" -gt 0 ]]; then
        check_warn "$FAILED unhealthy pods in namespace $ns"
    fi
done

# Check PVCs
echo ""
echo "Checking persistent volumes..."
PENDING_PVC=$(kubectl get pvc --all-namespaces --no-headers 2>/dev/null | grep -v "Bound" | wc -l)

if [[ "$PENDING_PVC" -eq 0 ]]; then
    check_pass "All PVCs are bound"
else
    check_warn "$PENDING_PVC PVCs are not bound"
fi

# Check deployments
echo ""
echo "Checking deployments..."
UNAVAILABLE=$(kubectl get deployments --all-namespaces -o json | jq '[.items[] | select(.status.unavailableReplicas > 0)] | length')

if [[ "$UNAVAILABLE" -eq 0 ]]; then
    check_pass "All deployments have available replicas"
else
    check_warn "$UNAVAILABLE deployments have unavailable replicas"
fi

# Check resource usage
echo ""
echo "Checking resource usage..."
HIGH_CPU_NODES=$(kubectl top nodes --no-headers 2>/dev/null | awk '$3 > 80 {print $1}' | wc -l)
HIGH_MEM_NODES=$(kubectl top nodes --no-headers 2>/dev/null | awk '$5 > 80 {print $1}' | wc -l)

if [[ "$HIGH_CPU_NODES" -gt 0 ]]; then
    check_warn "$HIGH_CPU_NODES nodes with CPU > 80%"
fi

if [[ "$HIGH_MEM_NODES" -gt 0 ]]; then
    check_warn "$HIGH_MEM_NODES nodes with Memory > 80%"
fi

# Summary
echo ""
echo "=========================================="
echo "Summary"
echo "=========================================="
echo "Errors:   $ERRORS"
echo "Warnings: $WARNINGS"

if [[ "$ERRORS" -gt 0 ]]; then
    echo -e "${RED}Health check FAILED${NC}"
    exit 1
elif [[ "$WARNINGS" -gt 0 ]]; then
    echo -e "${YELLOW}Health check PASSED with warnings${NC}"
    exit 0
else
    echo -e "${GREEN}Health check PASSED${NC}"
    exit 0
fi

