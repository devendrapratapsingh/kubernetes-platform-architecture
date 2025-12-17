# Scalability Guide

> How this platform scales from 10 pods to 10,000+ pods while maintaining performance and cost efficiency.

---

## Table of Contents
1. [Scaling Philosophy](#scaling-philosophy)
2. [Current Scale](#current-scale)
3. [Horizontal Pod Autoscaling](#horizontal-pod-autoscaling)
4. [Cluster Autoscaling](#cluster-autoscaling)
5. [Vertical Scaling](#vertical-scaling)
6. [Database Scaling](#database-scaling)
7. [Load Testing Results](#load-testing-results)
8. [Scaling Limits](#scaling-limits)
9. [Future Scale Planning](#future-scale-planning)

---

## Scaling Philosophy

### Principles

1. **Scale horizontally first:** Add more pods before bigger pods
2. **Automate scaling decisions:** Human-in-the-loop only for major changes
3. **Optimize before scaling:** Right-size resources before adding capacity
4. **Plan for 10x:** Design for 10x current load
5. **Cost-aware scaling:** Balance performance with cost

### Scaling Hierarchy

```
Application Layer (First)
├── HPA - Add/remove pod replicas
├── VPA - Right-size pod resources
└── PDB - Ensure availability during changes

Infrastructure Layer (Second)
├── Cluster Autoscaler - Add/remove nodes
├── Spot instances - Cost-effective scaling
└── Node pools - Workload-specific scaling

Data Layer (Third)
├── Read replicas - Scale reads
├── Sharding - Scale writes
└── Caching - Reduce database load
```

---

## Current Scale

### Production Cluster Metrics

| Metric | Value |
|--------|-------|
| **Total Nodes** | 11 |
| **Total Pods** | 450 |
| **Total CPU (allocatable)** | 88 vCPU |
| **Total Memory (allocatable)** | 352 GiB |
| **Namespaces** | 48 |
| **Services** | 120 |
| **Deployments** | 85 |
| **StatefulSets** | 12 |

### Resource Utilization

```
CPU Utilization:    ████████████████░░░░░░░░░░░░░░  55%
Memory Utilization: ██████████████████░░░░░░░░░░░░  62%
Pod Capacity:       ████████████░░░░░░░░░░░░░░░░░░  38%
```

### Traffic Patterns

| Time | Requests/sec | Peak Factor |
|------|-------------|-------------|
| Off-peak (2am-6am) | 2,000 | 0.2x |
| Normal (9am-5pm) | 8,000 | 0.8x |
| Peak (11am-1pm, 7pm-9pm) | 12,000 | 1.2x |
| Flash sale events | 50,000+ | 5x+ |

---

## Horizontal Pod Autoscaling

### Standard HPA Configuration

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: api-gateway-hpa
  namespace: platform
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: api-gateway
  minReplicas: 3
  maxReplicas: 100
  metrics:
    # Primary metric: CPU utilization
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
    # Secondary metric: Memory utilization
    - type: Resource
      resource:
        name: memory
        target:
          type: Utilization
          averageUtilization: 80
    # Custom metric: Request rate
    - type: Pods
      pods:
        metric:
          name: http_requests_per_second
        target:
          type: AverageValue
          averageValue: "1000"
    # External metric: Queue depth
    - type: External
      external:
        metric:
          name: sqs_queue_messages_visible
          selector:
            matchLabels:
              queue: orders-queue
        target:
          type: Value
          value: "100"
  behavior:
    # Scale up aggressively
    scaleUp:
      stabilizationWindowSeconds: 0
      policies:
        - type: Percent
          value: 100
          periodSeconds: 15
        - type: Pods
          value: 4
          periodSeconds: 15
      selectPolicy: Max
    # Scale down conservatively
    scaleDown:
      stabilizationWindowSeconds: 300
      policies:
        - type: Percent
          value: 10
          periodSeconds: 60
      selectPolicy: Min
```

### HPA Tuning Guidelines

| Workload Type | Target CPU | Scale Up Speed | Scale Down Speed |
|---------------|-----------|----------------|------------------|
| API Gateway | 70% | Immediate | 5 min stabilization |
| Web Services | 75% | 15 sec | 5 min stabilization |
| Background Workers | 85% | 1 min | 10 min stabilization |
| Batch Jobs | 90% | Manual | Manual |

### Custom Metrics for HPA

```yaml
# Prometheus adapter configuration
apiVersion: v1
kind: ConfigMap
metadata:
  name: adapter-config
  namespace: monitoring
data:
  config.yaml: |
    rules:
      # HTTP requests per second per pod
      - seriesQuery: 'http_requests_total{namespace!="",pod!=""}'
        resources:
          overrides:
            namespace: {resource: "namespace"}
            pod: {resource: "pod"}
        name:
          matches: "^(.*)_total$"
          as: "${1}_per_second"
        metricsQuery: 'sum(rate(<<.Series>>{<<.LabelMatchers>>}[2m])) by (<<.GroupBy>>)'
      
      # Queue depth
      - seriesQuery: 'sqs_queue_messages_visible{queue!=""}'
        resources:
          overrides:
            queue: {resource: "queue"}
        name:
          matches: "^(.*)$"
          as: "${1}"
        metricsQuery: 'avg(<<.Series>>{<<.LabelMatchers>>})'
```

---

## Cluster Autoscaling

### Cluster Autoscaler Configuration

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: cluster-autoscaler
  namespace: kube-system
spec:
  template:
    spec:
      containers:
        - name: cluster-autoscaler
          image: k8s.gcr.io/autoscaling/cluster-autoscaler:v1.28.0
          command:
            - ./cluster-autoscaler
            - --v=4
            - --cloud-provider=aws
            - --skip-nodes-with-local-storage=false
            - --expander=least-waste
            - --node-group-auto-discovery=asg:tag=k8s.io/cluster-autoscaler/enabled,k8s.io/cluster-autoscaler/production-cluster
            - --balance-similar-node-groups
            - --scale-down-enabled=true
            - --scale-down-delay-after-add=10m
            - --scale-down-unneeded-time=10m
            - --scale-down-utilization-threshold=0.5
            - --skip-nodes-with-system-pods=true
            - --max-node-provision-time=15m
            - --max-graceful-termination-sec=600
```

### Node Pool Configuration

```hcl
# Terraform configuration for node pools
module "eks_node_groups" {
  source = "./modules/eks-node-group"

  node_groups = {
    # On-demand nodes for critical workloads
    critical = {
      instance_types = ["m6i.2xlarge"]
      capacity_type  = "ON_DEMAND"
      min_size       = 3
      max_size       = 10
      desired_size   = 3
      
      labels = {
        "workload-type"     = "critical"
        "node.kubernetes.io/lifecycle" = "on-demand"
      }
      
      taints = []
    }

    # Spot nodes for cost optimization
    spot-general = {
      instance_types = ["m6i.2xlarge", "m5.2xlarge", "m5a.2xlarge", "m5n.2xlarge"]
      capacity_type  = "SPOT"
      min_size       = 3
      max_size       = 20
      desired_size   = 6
      
      labels = {
        "workload-type"     = "spot-friendly"
        "node.kubernetes.io/lifecycle" = "spot"
      }
      
      taints = [{
        key    = "spot"
        value  = "true"
        effect = "NO_SCHEDULE"
      }]
    }

    # High-memory nodes for data processing
    high-memory = {
      instance_types = ["r6i.2xlarge"]
      capacity_type  = "SPOT"
      min_size       = 0
      max_size       = 10
      desired_size   = 0
      
      labels = {
        "workload-type" = "high-memory"
      }
      
      taints = [{
        key    = "high-memory"
        value  = "true"
        effect = "NO_SCHEDULE"
      }]
    }
  }
}
```

### Scaling Scenarios

| Scenario | Node Action | Time to Scale | Trigger |
|----------|-------------|---------------|---------|
| Pod pending (CPU) | Add node | 3-5 min | Unschedulable pods |
| Low utilization | Remove node | 10+ min | <50% util for 10min |
| AZ imbalance | Rebalance | 5-10 min | Uneven distribution |
| Spot interruption | Replace node | 2-3 min | AWS notification |

---

## Vertical Scaling

### Vertical Pod Autoscaler (VPA)

```yaml
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: payment-service-vpa
  namespace: team-payments-prod
spec:
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: payment-service
  updatePolicy:
    updateMode: "Auto"  # Options: Off, Initial, Recreate, Auto
  resourcePolicy:
    containerPolicies:
      - containerName: "*"
        minAllowed:
          cpu: 100m
          memory: 128Mi
        maxAllowed:
          cpu: 4
          memory: 8Gi
        controlledResources: ["cpu", "memory"]
        controlledValues: RequestsAndLimits
```

### VPA Recommendations Analysis

```
Service: payment-service
Current Resources:
  requests: cpu=500m, memory=1Gi
  limits:   cpu=1000m, memory=2Gi

VPA Recommendation:
  requests: cpu=850m, memory=1.5Gi
  limits:   cpu=1700m, memory=3Gi

Analysis:
  CPU:    Underprovisioned by 70% → Scale up
  Memory: Underprovisioned by 50% → Scale up
  
Estimated Impact:
  - Fewer OOMKills (currently 3/day → 0)
  - Better performance (p99 latency -15%)
  - Cost increase: +$45/month per replica
```

### When to Use VPA vs HPA

| Scenario | Use HPA | Use VPA | Use Both |
|----------|---------|---------|----------|
| Stateless web services | ✅ | ❌ | ❌ |
| Memory-bound apps | ❌ | ✅ | ❌ |
| Unknown resource needs | ❌ | ✅ | ❌ |
| Variable traffic | ✅ | ❌ | ❌ |
| Batch processing | ❌ | ✅ | ❌ |
| Complex apps | ✅ | ✅ | ✅ (different metrics) |

---

## Database Scaling

### RDS Scaling Strategy

```
Read Scaling (Horizontal)
├── Primary instance (writes)
├── Read replica 1 (app reads)
├── Read replica 2 (analytics)
└── Read replica 3 (backup/failover)

Write Scaling (Vertical)
├── db.r6g.large   → Normal load
├── db.r6g.xlarge  → Peak periods
└── db.r6g.2xlarge → Flash sales
```

### Read Replica Configuration

```hcl
resource "aws_db_instance" "read_replica" {
  count                  = 2
  identifier             = "payments-db-replica-${count.index}"
  replicate_source_db    = aws_db_instance.primary.identifier
  instance_class         = "db.r6g.large"
  storage_encrypted      = true
  skip_final_snapshot    = true
  
  tags = {
    Name = "payments-db-replica-${count.index}"
    Role = count.index == 0 ? "app-reads" : "analytics"
  }
}
```

### Connection Pooling with PgBouncer

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pgbouncer
  namespace: database
spec:
  replicas: 3
  template:
    spec:
      containers:
        - name: pgbouncer
          image: bitnami/pgbouncer:1.21.0
          env:
            - name: POSTGRESQL_HOST
              value: "payments-db.cluster-xyz.eu-west-1.rds.amazonaws.com"
            - name: PGBOUNCER_POOL_MODE
              value: "transaction"
            - name: PGBOUNCER_MAX_CLIENT_CONN
              value: "1000"
            - name: PGBOUNCER_DEFAULT_POOL_SIZE
              value: "50"
            - name: PGBOUNCER_MIN_POOL_SIZE
              value: "10"
          resources:
            requests:
              cpu: 100m
              memory: 128Mi
            limits:
              cpu: 500m
              memory: 256Mi
```

### Caching Layer

```yaml
# Redis cluster for application caching
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: redis-cluster
  namespace: cache
spec:
  replicas: 6  # 3 masters + 3 replicas
  template:
    spec:
      containers:
        - name: redis
          image: redis:7.2-alpine
          command:
            - redis-server
            - --cluster-enabled yes
            - --cluster-config-file /data/nodes.conf
            - --cluster-node-timeout 5000
            - --appendonly yes
            - --maxmemory 2gb
            - --maxmemory-policy allkeys-lru
```

---

## Load Testing Results

### Test Configuration

```yaml
# k6 load test configuration
export default function() {
  const scenarios = {
    // Normal load
    normal: {
      executor: 'constant-arrival-rate',
      rate: 1000,
      timeUnit: '1s',
      duration: '10m',
      preAllocatedVUs: 100,
    },
    // Peak load
    peak: {
      executor: 'ramping-arrival-rate',
      startRate: 1000,
      timeUnit: '1s',
      stages: [
        { duration: '2m', target: 5000 },
        { duration: '5m', target: 5000 },
        { duration: '2m', target: 1000 },
      ],
      preAllocatedVUs: 500,
    },
    // Stress test
    stress: {
      executor: 'ramping-arrival-rate',
      startRate: 1000,
      stages: [
        { duration: '5m', target: 10000 },
        { duration: '10m', target: 10000 },
        { duration: '5m', target: 20000 },
        { duration: '5m', target: 1000 },
      ],
      preAllocatedVUs: 1000,
    },
  };
}
```

### Results Summary

| Test Type | Requests/sec | P95 Latency | Error Rate | Notes |
|-----------|-------------|-------------|------------|-------|
| Normal (1K rps) | 1,000 | 45ms | 0.01% | Baseline |
| Peak (5K rps) | 5,000 | 89ms | 0.02% | HPA scaled to 15 pods |
| Stress (10K rps) | 10,000 | 156ms | 0.05% | Added 4 nodes |
| Max (20K rps) | 18,500 | 450ms | 0.8% | Hit limits |

### Scaling Behavior During Load Test

```
Time    RPS      Pods    Nodes   CPU%    Latency(p95)
00:00   1,000    6       6       45%     45ms
05:00   3,000    12      6       65%     67ms
10:00   5,000    15      8       72%     89ms
15:00   10,000   28      10      78%     156ms
20:00   15,000   42      12      82%     289ms
25:00   18,500   50      15      88%     450ms  ← HPA max reached
30:00   10,000   50      15      55%     120ms
35:00   5,000    35      12      48%     78ms   ← Scale down starts
40:00   1,000    12      8       42%     45ms   ← Stabilized
```

---

## Scaling Limits

### Current Platform Limits

| Resource | Soft Limit | Hard Limit | Current | Headroom |
|----------|-----------|------------|---------|----------|
| Nodes | 15 | 25 | 11 | 127% |
| Pods/Cluster | 1,500 | 2,000 | 450 | 333% |
| Pods/Node | 58 | 110 | 40 | 45% |
| Services | 500 | 1,000 | 120 | 316% |
| ConfigMaps | 1,000 | 2,000 | 250 | 300% |
| Secrets | 1,000 | 2,000 | 180 | 455% |
| Ingress rules | 100 | 200 | 45 | 122% |

### Bottleneck Analysis

```
Scaling Bottlenecks (in order of impact):

1. etcd storage (current: 4GB, limit: 8GB)
   └── Mitigation: Prune old resources, increase limits

2. API server rate limits (current: 400 rps)
   └── Mitigation: Client-side caching, reduce API calls

3. Network bandwidth (current: 10 Gbps)
   └── Mitigation: VPC endpoints, regional traffic

4. RDS connections (current: 500, limit: 1000)
   └── Mitigation: Connection pooling (PgBouncer)

5. NAT Gateway throughput (current: 45 Gbps per NAT)
   └── Mitigation: Multiple NAT gateways, VPC endpoints
```

---

## Future Scale Planning

### 6-Month Projection

| Metric | Current | +6 Months | Growth |
|--------|---------|-----------|--------|
| Services | 50 | 80 | 60% |
| Pods | 450 | 800 | 78% |
| Traffic (rps) | 10K peak | 25K peak | 150% |
| Data storage | 2 TB | 5 TB | 150% |

### Recommended Investments

1. **Karpenter Migration** (Q1)
   - Replace Cluster Autoscaler
   - Better spot instance management
   - Faster scaling (30s vs 5min)

2. **Multi-Region Expansion** (Q2)
   - Deploy to eu-central-1
   - Global load balancing
   - Disaster recovery

3. **Service Mesh Optimization** (Q3)
   - Evaluate Cilium service mesh
   - eBPF for lower overhead
   - Better observability

4. **Database Sharding** (Q4)
   - Implement horizontal partitioning
   - Target: 100K writes/sec
   - Use Vitess or Citus

### Capacity Planning Automation

```python
# capacity_planner.py
def calculate_required_capacity(current_metrics, growth_rate, planning_months):
    """
    Calculate required capacity based on growth projections.
    """
    projected_load = current_metrics['peak_rps'] * (1 + growth_rate) ** planning_months
    
    # Each pod handles ~200 rps at 70% CPU
    required_pods = math.ceil(projected_load / 200)
    
    # Each node runs ~40 pods efficiently
    required_nodes = math.ceil(required_pods / 40)
    
    # Cost estimation
    on_demand_cost = required_nodes * 0.3 * 0.384 * 730  # 30% on-demand
    spot_cost = required_nodes * 0.7 * 0.384 * 0.3 * 730  # 70% spot, 70% discount
    
    return {
        'projected_rps': projected_load,
        'required_pods': required_pods,
        'required_nodes': required_nodes,
        'estimated_monthly_cost': on_demand_cost + spot_cost
    }
```

---

## Key Takeaways

1. **Start with HPA:** Most scalability comes from pod autoscaling
2. **Use custom metrics:** Request rate and queue depth are better than CPU
3. **Plan for burst:** Configure for 3-5x normal load
4. **Monitor scaling events:** Every scale event should be logged and analyzed
5. **Test regularly:** Monthly load tests catch issues before production

---

*Last Updated: December 2024*

