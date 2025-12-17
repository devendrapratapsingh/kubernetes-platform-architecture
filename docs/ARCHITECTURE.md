# Kubernetes Platform Architecture Deep Dive

> Complete technical documentation of the platform architecture, component interactions, and design rationale.

---

## Table of Contents
1. [Overview](#overview)
2. [Infrastructure Layer](#infrastructure-layer)
3. [Kubernetes Layer](#kubernetes-layer)
4. [Platform Services](#platform-services)
5. [Networking Architecture](#networking-architecture)
6. [Storage Architecture](#storage-architecture)
7. [Security Architecture](#security-architecture)
8. [Scaling Strategy](#scaling-strategy)
9. [Data Flow](#data-flow)
10. [Failure Modes](#failure-modes)

---

## Overview

### Design Principles

1. **Reliability First:** Every component designed for failure
2. **Security by Default:** Zero-trust, defense in depth
3. **Automation Over Documentation:** If it's manual, it's wrong
4. **Observability Built-In:** Metrics, logs, traces from day one
5. **Cost Awareness:** FinOps integrated into architecture decisions

### Technology Stack

| Layer | Technology | Version | Purpose |
|-------|------------|---------|---------|
| Cloud Provider | AWS | - | Infrastructure foundation |
| Container Orchestration | EKS | 1.28 | Managed Kubernetes |
| Infrastructure as Code | Terraform | 1.6+ | Reproducible infrastructure |
| Configuration Management | Helm + Kustomize | 3.12+ | Application packaging |
| GitOps | ArgoCD | 2.9+ | Continuous deployment |
| Service Mesh | Istio | 1.20+ | Traffic management, mTLS |
| Observability | Prometheus + Loki + Grafana | - | Metrics, logs, visualization |
| Secrets | HashiCorp Vault | 1.15+ | Secrets management |
| Policy | OPA Gatekeeper | 3.14+ | Policy enforcement |

---

## Infrastructure Layer

### AWS Account Structure

```
AWS Organization
├── Production Account (prod-123456789)
│   ├── VPC: production-vpc
│   ├── EKS: production-cluster
│   └── RDS: production-databases
├── Staging Account (staging-123456789)
│   ├── VPC: staging-vpc
│   ├── EKS: staging-cluster
│   └── RDS: staging-databases
├── Development Account (dev-123456789)
│   ├── VPC: dev-vpc
│   ├── EKS: dev-cluster
│   └── RDS: dev-databases
└── Shared Services Account (shared-123456789)
    ├── ECR: Container registry
    ├── S3: Terraform state, backups
    └── IAM: Cross-account roles
```

### VPC Architecture

```
VPC: 10.0.0.0/16 (65,536 IPs)
│
├── Public Subnets (Internet-facing)
│   ├── AZ-a: 10.0.1.0/24 (256 IPs)
│   │   ├── NAT Gateway
│   │   ├── Bastion Host (jump server)
│   │   └── ALB endpoints
│   ├── AZ-b: 10.0.2.0/24 (256 IPs)
│   │   ├── NAT Gateway
│   │   └── ALB endpoints
│   └── AZ-c: 10.0.3.0/24 (256 IPs)
│       ├── NAT Gateway
│       └── ALB endpoints
│
├── Private Subnets (EKS Workers)
│   ├── AZ-a: 10.0.10.0/24 (256 IPs)
│   ├── AZ-b: 10.0.11.0/24 (256 IPs)
│   └── AZ-c: 10.0.12.0/24 (256 IPs)
│
├── Database Subnets (Isolated)
│   ├── AZ-a: 10.0.20.0/24 (256 IPs)
│   ├── AZ-b: 10.0.21.0/24 (256 IPs)
│   └── AZ-c: 10.0.22.0/24 (256 IPs)
│
└── VPC Endpoints (AWS Services)
    ├── S3 Gateway Endpoint
    ├── ECR API Interface Endpoint
    ├── ECR DKR Interface Endpoint
    ├── STS Interface Endpoint
    └── CloudWatch Logs Interface Endpoint
```

### Why This VPC Design?

| Decision | Rationale |
|----------|-----------|
| /16 CIDR | Sufficient IPs for growth, supports VPC peering |
| 3 AZs | High availability, handles AZ failure |
| Separate subnet tiers | Security isolation, network policies |
| NAT per AZ | Avoid single point of failure |
| VPC Endpoints | Reduce NAT costs, improve latency |

---

## Kubernetes Layer

### EKS Cluster Configuration

```hcl
# Core cluster settings
cluster_version     = "1.28"
cluster_endpoint    = "private"  # API server not public
authentication_mode = "API_AND_CONFIG_MAP"

# Node groups
node_groups = {
  # Critical workloads - always available
  on_demand = {
    instance_types = ["m6i.2xlarge"]
    capacity_type  = "ON_DEMAND"
    min_size       = 3
    max_size       = 6
    desired_size   = 3
    labels = {
      "workload-type" = "critical"
    }
    taints = []
  }

  # Cost-optimized workloads
  spot = {
    instance_types = ["m6i.2xlarge", "m5.2xlarge", "m5a.2xlarge"]
    capacity_type  = "SPOT"
    min_size       = 3
    max_size       = 15
    desired_size   = 6
    labels = {
      "workload-type" = "spot-friendly"
    }
    taints = [{
      key    = "spot"
      value  = "true"
      effect = "NO_SCHEDULE"
    }]
  }

  # GPU workloads (ML/AI)
  gpu = {
    instance_types = ["g4dn.xlarge"]
    capacity_type  = "ON_DEMAND"
    min_size       = 0
    max_size       = 4
    desired_size   = 2
    labels = {
      "workload-type" = "gpu"
      "nvidia.com/gpu" = "true"
    }
    taints = [{
      key    = "nvidia.com/gpu"
      value  = "true"
      effect = "NO_SCHEDULE"
    }]
  }
}
```

### Node Sizing Rationale

| Instance Type | vCPU | Memory | Use Case | Cost |
|--------------|------|--------|----------|------|
| m6i.2xlarge | 8 | 32 GiB | General workloads | $0.384/hr |
| m5.2xlarge | 8 | 32 GiB | Spot fallback | $0.384/hr |
| g4dn.xlarge | 4 | 16 GiB + GPU | ML inference | $0.526/hr |

**Why m6i.2xlarge?**
- Good balance of CPU/memory for microservices
- Large enough to run multiple pods efficiently
- Small enough to minimize blast radius on failure

### Namespace Strategy

```
Cluster Namespaces
│
├── System Namespaces (Platform Team)
│   ├── kube-system          # Kubernetes components
│   ├── kube-node-lease      # Node heartbeats
│   ├── argocd               # GitOps controller
│   ├── istio-system         # Service mesh control plane
│   ├── monitoring           # Prometheus, Grafana, AlertManager
│   ├── logging              # Loki, Promtail
│   ├── security             # Vault, OPA Gatekeeper
│   ├── cert-manager         # TLS certificate management
│   └── external-dns         # DNS automation
│
├── Team Namespaces (Dev/Staging/Prod per team)
│   ├── team-payments-dev
│   ├── team-payments-staging
│   ├── team-payments-prod
│   ├── team-orders-dev
│   ├── team-orders-staging
│   ├── team-orders-prod
│   └── ...
│
└── Shared Services Namespaces
    ├── redis                # Shared Redis cluster
    ├── kafka                # Event streaming
    └── elasticsearch        # Search service
```

### Resource Quotas per Namespace

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: team-resource-quota
  namespace: team-payments-prod
spec:
  hard:
    requests.cpu: "20"
    requests.memory: 40Gi
    limits.cpu: "40"
    limits.memory: 80Gi
    pods: "100"
    services: "20"
    secrets: "50"
    configmaps: "50"
    persistentvolumeclaims: "10"
```

---

## Platform Services

### Service Mesh (Istio)

**Purpose:** 
- mTLS between all services (zero-trust)
- Traffic management (canary, blue/green)
- Observability (distributed tracing)

```yaml
# Istio configuration
apiVersion: install.istio.io/v1alpha1
kind: IstioOperator
metadata:
  name: istio-controlplane
spec:
  profile: production
  meshConfig:
    accessLogFile: /dev/stdout
    enableTracing: true
    defaultConfig:
      tracing:
        sampling: 10  # 10% of requests traced
      holdApplicationUntilProxyStarts: true
  components:
    pilot:
      k8s:
        resources:
          requests:
            cpu: 500m
            memory: 2Gi
          limits:
            cpu: 1000m
            memory: 4Gi
        hpaSpec:
          minReplicas: 2
          maxReplicas: 5
    ingressGateways:
      - name: istio-ingressgateway
        enabled: true
        k8s:
          hpaSpec:
            minReplicas: 3
            maxReplicas: 10
          service:
            type: LoadBalancer
            ports:
              - port: 80
                targetPort: 8080
                name: http2
              - port: 443
                targetPort: 8443
                name: https
```

### GitOps (ArgoCD)

**Purpose:**
- Declarative continuous deployment
- Automated sync from Git to cluster
- Drift detection and correction

```yaml
# ArgoCD Application example
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: team-payments-prod
  namespace: argocd
spec:
  project: team-payments
  source:
    repoURL: https://github.com/company/team-payments-manifests
    targetRevision: main
    path: overlays/production
  destination:
    server: https://kubernetes.default.svc
    namespace: team-payments-prod
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - PruneLast=true
    retry:
      limit: 3
      backoff:
        duration: 5s
        factor: 2
        maxDuration: 3m
```

### Secrets Management (Vault)

**Purpose:**
- Centralized secrets storage
- Dynamic secrets (database credentials)
- Automatic rotation
- Audit logging

```yaml
# Vault injector configuration
apiVersion: v1
kind: ServiceAccount
metadata:
  name: app-service-account
  annotations:
    vault.hashicorp.com/agent-inject: "true"
    vault.hashicorp.com/role: "app-role"
    vault.hashicorp.com/agent-inject-secret-db-creds: "database/creds/app-role"
    vault.hashicorp.com/agent-inject-template-db-creds: |
      {{- with secret "database/creds/app-role" -}}
      export DB_USER="{{ .Data.username }}"
      export DB_PASS="{{ .Data.password }}"
      {{- end -}}
```

---

## Networking Architecture

### Ingress Flow

```
Client Request
      │
      ▼
[CloudFront CDN] ──► Cache hit? Return cached response
      │
      ▼ (Cache miss)
[AWS WAF] ──► Block? Return 403
      │
      ▼ (Allowed)
[Application Load Balancer]
      │
      ▼
[Istio Ingress Gateway]
      │
      ▼
[Virtual Service] ──► Route based on path/header
      │
      ▼
[Destination Rule] ──► Apply traffic policy
      │
      ▼
[Service] ──► Load balance to pods
      │
      ▼
[Pod (with Istio sidecar)] ──► mTLS to other services
```

### Network Policies

```yaml
# Default deny all ingress
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
    - Ingress

---
# Allow ingress from same namespace
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector: {}

---
# Allow ingress from Istio gateway
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-istio-ingress
  namespace: team-payments-prod
spec:
  podSelector:
    matchLabels:
      app: payment-api
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              name: istio-system
          podSelector:
            matchLabels:
              app: istio-ingressgateway
      ports:
        - protocol: TCP
          port: 8080
```

### DNS Architecture

```
External DNS (Route 53)
│
├── *.prod.company.com → ALB (production)
├── *.staging.company.com → ALB (staging)
└── *.dev.company.com → ALB (development)

Internal DNS (CoreDNS)
│
├── service.namespace.svc.cluster.local
├── pod-ip.namespace.pod.cluster.local
└── Custom DNS entries via ConfigMap
```

---

## Storage Architecture

### Storage Classes

```yaml
# High-performance SSD storage
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fast-ssd
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  iops: "3000"
  throughput: "125"
  encrypted: "true"
  kmsKeyId: "alias/ebs-key"
reclaimPolicy: Retain
allowVolumeExpansion: true
volumeBindingMode: WaitForFirstConsumer

---
# Standard storage
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: standard
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  encrypted: "true"
  kmsKeyId: "alias/ebs-key"
reclaimPolicy: Delete
allowVolumeExpansion: true
volumeBindingMode: WaitForFirstConsumer

---
# Shared filesystem (EFS)
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: shared-efs
provisioner: efs.csi.aws.com
parameters:
  provisioningMode: efs-ap
  fileSystemId: fs-12345678
  directoryPerms: "700"
  gidRangeStart: "1000"
  gidRangeEnd: "2000"
```

### Backup Strategy

| Data Type | Backup Method | Frequency | Retention | RTO | RPO |
|-----------|---------------|-----------|-----------|-----|-----|
| EBS Volumes | AWS Backup | Daily | 30 days | 1 hour | 24 hours |
| RDS Databases | Automated snapshots | Daily + Transaction logs | 35 days | 15 min | 5 min |
| etcd | Velero | Every 6 hours | 7 days | 30 min | 6 hours |
| ConfigMaps/Secrets | GitOps (ArgoCD) | Real-time | Unlimited | 5 min | 0 |

---

## Scaling Strategy

### Horizontal Pod Autoscaler (HPA)

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: payment-api-hpa
  namespace: team-payments-prod
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: payment-api
  minReplicas: 3
  maxReplicas: 50
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
    - type: Resource
      resource:
        name: memory
        target:
          type: Utilization
          averageUtilization: 80
    - type: Pods
      pods:
        metric:
          name: http_requests_per_second
        target:
          type: AverageValue
          averageValue: "1000"
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300  # Wait 5 min before scaling down
      policies:
        - type: Percent
          value: 10
          periodSeconds: 60
    scaleUp:
      stabilizationWindowSeconds: 0  # Scale up immediately
      policies:
        - type: Percent
          value: 100
          periodSeconds: 15
        - type: Pods
          value: 4
          periodSeconds: 15
      selectPolicy: Max
```

### Cluster Autoscaler

```yaml
# Cluster Autoscaler configuration
apiVersion: v1
kind: ConfigMap
metadata:
  name: cluster-autoscaler-config
  namespace: kube-system
data:
  config: |
    {
      "cluster-name": "production-cluster",
      "aws-region": "eu-west-1",
      "scale-down-enabled": true,
      "scale-down-delay-after-add": "10m",
      "scale-down-unneeded-time": "10m",
      "scale-down-utilization-threshold": "0.5",
      "skip-nodes-with-local-storage": false,
      "skip-nodes-with-system-pods": true,
      "balance-similar-node-groups": true,
      "expander": "least-waste"
    }
```

### Scaling Limits

| Resource | Minimum | Maximum | Current |
|----------|---------|---------|---------|
| Nodes | 6 | 25 | 11 |
| Pods (total) | 100 | 2,000 | 450 |
| Pods per node | 29 | 58 | ~40 |
| Services | 50 | 500 | 120 |

---

## Failure Modes

### Failure Scenarios and Mitigations

| Failure | Impact | Detection | Mitigation | Recovery Time |
|---------|--------|-----------|------------|---------------|
| Single node failure | Pods rescheduled | Node heartbeat | Cluster autoscaler | 2-5 min |
| AZ failure | 33% capacity loss | AWS health checks | Multi-AZ deployment | 5-10 min |
| Control plane failure | No new deployments | EKS monitoring | AWS managed HA | 10-15 min |
| Database failure | Data unavailable | RDS monitoring | Multi-AZ failover | 1-2 min |
| Service mesh failure | No mTLS, routing issues | Istio metrics | Graceful degradation | 5 min |

### Pod Disruption Budgets

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: payment-api-pdb
  namespace: team-payments-prod
spec:
  minAvailable: 2  # Always keep at least 2 pods running
  selector:
    matchLabels:
      app: payment-api

---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: critical-service-pdb
  namespace: team-payments-prod
spec:
  maxUnavailable: 1  # Only allow 1 pod down at a time
  selector:
    matchLabels:
      app: critical-service
```

---

## Performance Benchmarks

### API Gateway Performance

| Metric | Target | Achieved |
|--------|--------|----------|
| P50 Latency | < 50ms | 23ms |
| P95 Latency | < 200ms | 89ms |
| P99 Latency | < 500ms | 156ms |
| Throughput | 10K req/s | 15K req/s |
| Error Rate | < 0.1% | 0.02% |

### Resource Efficiency

| Metric | Before Optimization | After Optimization |
|--------|--------------------|--------------------|
| CPU Utilization | 35% | 65% |
| Memory Utilization | 40% | 70% |
| Pod Density | 20 pods/node | 40 pods/node |
| Cost per Transaction | $0.0012 | $0.0007 |

---

## Next Steps

1. **Service Mesh Enhancement:** Implement traffic mirroring for testing
2. **Multi-Region:** Expand to eu-central-1 for geo-redundancy
3. **Cost Optimization:** Implement Karpenter for better spot management
4. **Security:** Add runtime security with Falco

---

*Last Updated: December 2024*

