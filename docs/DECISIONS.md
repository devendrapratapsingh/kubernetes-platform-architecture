# Architecture Decision Records (ADRs)

> This document captures the key architectural decisions made for the Kubernetes platform, including context, options considered, and rationale.

---

## ADR Template

Each decision follows this structure:
- **Status:** Proposed | Accepted | Deprecated | Superseded
- **Context:** What is the issue?
- **Options:** What options were considered?
- **Decision:** What was decided?
- **Consequences:** What are the trade-offs?

---

## ADR-001: Container Orchestration Platform

**Date:** 2023-01-15  
**Status:** Accepted

### Context
We need a container orchestration platform to run 50+ microservices across multiple environments with high availability and scalability requirements.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **AWS EKS** | Managed control plane, AWS integration, mature | AWS lock-in, cost |
| **Self-managed K8s** | Full control, no vendor lock-in | Operational overhead, expertise needed |
| **AWS ECS** | Simpler, AWS native | Less portable, fewer features |
| **Nomad** | Lightweight, multi-workload | Smaller ecosystem, less tooling |

### Decision
**AWS EKS** - Managed Kubernetes on AWS

### Rationale
1. **Reduced operational burden:** AWS manages control plane upgrades, HA, patching
2. **Ecosystem maturity:** Vast Kubernetes ecosystem (Helm, operators, tools)
3. **Team expertise:** Team already familiar with Kubernetes
4. **Portability:** Kubernetes skills and manifests portable to other clouds
5. **Enterprise features:** AWS provides SLAs, compliance certifications

### Consequences
- ✅ No control plane management overhead
- ✅ Automatic upgrades with minimal disruption
- ✅ Integration with AWS services (ALB, IAM, CloudWatch)
- ❌ ~$73/month for control plane
- ❌ Tied to AWS (mitigation: use Terraform, standard K8s APIs)

---

## ADR-002: GitOps Tool Selection

**Date:** 2023-02-01  
**Status:** Accepted

### Context
We need a GitOps tool to manage continuous deployment from Git repositories to Kubernetes clusters.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **ArgoCD** | Rich UI, RBAC, multi-cluster, sync status | Resource heavy |
| **Flux v2** | Lightweight, native K8s, Helm controller | Weaker UI, less approval workflow |
| **Jenkins X** | CI/CD integrated | Complex, opinionated |
| **Spinnaker** | Multi-cloud, advanced deployment | Very complex, resource heavy |

### Decision
**ArgoCD** for GitOps continuous deployment

### Rationale
1. **User Interface:** ArgoCD provides excellent UI for visibility
2. **RBAC:** Fine-grained access control per project/application
3. **Sync Windows:** Can restrict deployments to maintenance windows
4. **Application Sets:** Generates applications from templates (multi-env)
5. **Audit Trail:** Complete history of syncs and changes

### Consequences
- ✅ Visual deployment status for all teams
- ✅ Easy rollback (sync to previous commit)
- ✅ Drift detection and auto-healing
- ❌ Learning curve for teams new to GitOps
- ❌ 500MB+ memory per controller

### Implementation Notes
```yaml
# ArgoCD Application Set for multi-environment
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: team-payments
spec:
  generators:
    - list:
        elements:
          - env: dev
            cluster: dev-cluster
          - env: staging
            cluster: staging-cluster
          - env: production
            cluster: production-cluster
  template:
    metadata:
      name: 'payments-{{env}}'
    spec:
      source:
        repoURL: https://github.com/company/payments
        targetRevision: main
        path: 'overlays/{{env}}'
      destination:
        server: '{{cluster}}'
        namespace: 'team-payments-{{env}}'
```

---

## ADR-003: Service Mesh Selection

**Date:** 2023-02-15  
**Status:** Accepted

### Context
We need service-to-service communication security (mTLS), traffic management, and observability at the service mesh level.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **Istio** | Feature-rich, mature, large community | Resource heavy, complex |
| **Linkerd** | Lightweight, simple, Rust-based | Fewer features |
| **Cilium** | eBPF-based, high performance | Newer, less mature |
| **No mesh** | Simple, no overhead | Manual mTLS, no traffic control |

### Decision
**Istio** for service mesh

### Rationale
1. **mTLS by default:** Zero-trust security without app changes
2. **Traffic management:** Canary deployments, traffic splitting
3. **Observability:** Built-in metrics, tracing integration
4. **Policy enforcement:** Rate limiting, circuit breaking
5. **Maturity:** Production-proven at scale

### Consequences
- ✅ Automatic mTLS between all services
- ✅ Powerful traffic routing capabilities
- ✅ Rich observability (metrics, traces)
- ❌ ~100-150MB memory per sidecar
- ❌ Added latency (~1-2ms per hop)
- ❌ Complexity in debugging

### Migration Strategy
1. Install Istio in permissive mode
2. Enable sidecar injection per namespace gradually
3. Monitor for issues, tune resources
4. Enable strict mTLS after stabilization

---

## ADR-004: Observability Stack

**Date:** 2023-03-01  
**Status:** Accepted

### Context
We need comprehensive observability (metrics, logs, traces) for the platform and applications.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **Prometheus + Loki + Grafana** | Open source, cost-effective, flexible | Operational overhead |
| **Datadog** | Full-featured, easy setup | Expensive at scale ($30K+/month) |
| **New Relic** | Good APM, AI insights | Costly, vendor lock-in |
| **AWS CloudWatch** | AWS native | Limited querying, costly at scale |
| **Elastic Stack** | Powerful search | Resource intensive, complex |

### Decision
**Prometheus + Loki + Grafana** (PLG Stack)

### Rationale
1. **Cost:** 70% cheaper than SaaS alternatives at our scale
2. **Flexibility:** Custom metrics, dashboards, alerting rules
3. **Kubernetes native:** Designed for cloud-native workloads
4. **PromQL/LogQL:** Powerful query languages
5. **No vendor lock-in:** Portable to any cloud

### Consequences
- ✅ Full control over data retention and storage
- ✅ Unified visualization in Grafana
- ✅ SLO-based alerting with Prometheus
- ❌ Requires operational expertise
- ❌ Need to manage storage, scaling

### Cost Comparison

| Solution | Monthly Cost (our scale) |
|----------|-------------------------|
| Datadog | $32,000 |
| New Relic | $28,000 |
| PLG Stack (self-hosted) | $8,500 |
| **Savings** | **~$20K/month** |

---

## ADR-005: Secrets Management

**Date:** 2023-03-15  
**Status:** Accepted

### Context
We need secure secrets management with rotation, access control, and audit logging.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **HashiCorp Vault** | Feature-rich, dynamic secrets, audit | Operational complexity |
| **AWS Secrets Manager** | Managed, AWS integration | AWS lock-in, limited features |
| **Kubernetes Secrets** | Native, simple | No encryption at rest by default, no rotation |
| **Sealed Secrets** | GitOps-friendly | No dynamic secrets |

### Decision
**HashiCorp Vault** with Kubernetes auth and CSI driver

### Rationale
1. **Dynamic secrets:** Database credentials generated on-demand, auto-expire
2. **Audit logging:** Complete trail of secret access
3. **Encryption as a service:** Apps can encrypt without managing keys
4. **Multi-cloud:** Works across AWS, GCP, Azure
5. **PKI:** Can issue TLS certificates

### Consequences
- ✅ Dynamic database credentials (no static passwords)
- ✅ Automatic secret rotation
- ✅ Complete audit trail
- ❌ Additional infrastructure to manage
- ❌ Learning curve for development teams

### Integration Pattern
```yaml
# Pod with Vault sidecar injection
apiVersion: v1
kind: Pod
metadata:
  annotations:
    vault.hashicorp.com/agent-inject: "true"
    vault.hashicorp.com/role: "payment-service"
    vault.hashicorp.com/agent-inject-secret-database: "database/creds/payment-db"
spec:
  serviceAccountName: payment-service
  containers:
    - name: app
      image: payment-service:v1.0.0
      # Secrets available at /vault/secrets/database
```

---

## ADR-006: Node Pool Strategy

**Date:** 2023-04-01  
**Status:** Accepted

### Context
We need to optimize compute costs while maintaining reliability for different workload types.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **All On-Demand** | Simple, reliable | Expensive |
| **All Spot** | Cheapest | Risky, interruptions |
| **Mixed pools** | Balanced cost/reliability | More complex |
| **Reserved Instances** | Predictable discount | Long commitment |

### Decision
**Mixed node pools** with workload-appropriate placement

### Configuration
```
Node Pools:
├── on-demand (30% of capacity)
│   ├── Critical services (payment, auth)
│   ├── Stateful workloads
│   └── Always minimum 3 nodes
├── spot (50% of capacity)
│   ├── Stateless services
│   ├── Batch jobs
│   └── Dev/staging environments
└── reserved (20% of capacity)
    ├── Baseline capacity
    └── 1-year commitment for 40% savings
```

### Workload Placement
```yaml
# Critical workload - On-Demand only
apiVersion: apps/v1
kind: Deployment
metadata:
  name: payment-service
spec:
  template:
    spec:
      nodeSelector:
        workload-type: critical
      tolerations: []  # No spot tolerance

---
# Spot-friendly workload
apiVersion: apps/v1
kind: Deployment
metadata:
  name: notification-service
spec:
  template:
    spec:
      nodeSelector:
        workload-type: spot-friendly
      tolerations:
        - key: spot
          operator: Equal
          value: "true"
          effect: NoSchedule
```

### Cost Impact
| Configuration | Monthly Cost | Savings |
|---------------|-------------|---------|
| All On-Demand | $65,000 | - |
| Mixed Pools | $42,000 | 35% |
| Annual Savings | - | **$276,000** |

---

## ADR-007: Multi-Tenancy Model

**Date:** 2023-04-15  
**Status:** Accepted

### Context
Multiple teams need to deploy applications to the same cluster with isolation and resource fairness.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **Namespace per team** | Simple, native K8s | Soft isolation only |
| **Cluster per team** | Strong isolation | Expensive, operational overhead |
| **Virtual clusters (vCluster)** | Strong isolation, efficient | Added complexity |
| **Namespace + policies** | Balanced isolation | Requires good policies |

### Decision
**Namespace per team per environment** with strong policies

### Implementation
```
Namespaces:
├── team-payments-dev
├── team-payments-staging
├── team-payments-prod
├── team-orders-dev
├── team-orders-staging
├── team-orders-prod
└── ... (15 teams × 3 environments = 45 namespaces)
```

### Isolation Mechanisms
1. **RBAC:** Teams can only access their namespaces
2. **Network Policies:** Default deny, explicit allow
3. **Resource Quotas:** CPU/memory limits per namespace
4. **Limit Ranges:** Pod-level resource constraints
5. **OPA Policies:** Custom governance rules

### Consequences
- ✅ Cost-effective (single cluster)
- ✅ Shared platform services
- ✅ Consistent policies
- ❌ Soft isolation (noisy neighbor possible)
- ❌ Requires good policy enforcement

---

## ADR-008: Ingress Architecture

**Date:** 2023-05-01  
**Status:** Accepted

### Context
We need to route external traffic to services with TLS termination, path-based routing, and security features.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **AWS ALB + Istio Gateway** | AWS integration, Istio features | Two layers |
| **NGINX Ingress** | Flexible, well-known | Resource on cluster |
| **Istio Gateway only** | Single layer | No AWS WAF integration |
| **Traefik** | Auto-discovery, simple | Less mature for enterprise |

### Decision
**AWS ALB → Istio Ingress Gateway** (layered approach)

### Architecture
```
Internet
    │
    ▼
AWS WAF (OWASP rules, rate limiting)
    │
    ▼
AWS ALB (TLS termination, health checks)
    │
    ▼
Istio Ingress Gateway (routing, mTLS initiation)
    │
    ▼
Services (via Istio VirtualServices)
```

### Rationale
1. **AWS WAF:** Enterprise security features, managed rules
2. **AWS ALB:** Native integration, access logs to S3
3. **Istio Gateway:** Fine-grained traffic control, observability

### Consequences
- ✅ AWS WAF protection (DDoS, SQL injection, XSS)
- ✅ Istio traffic management features
- ✅ Separation of concerns
- ❌ Additional hop (~1ms latency)
- ❌ More configuration to manage

---

## ADR-009: Database Strategy

**Date:** 2023-05-15  
**Status:** Accepted

### Context
Teams need database infrastructure with appropriate isolation, backup, and performance.

### Options Considered

| Option | Pros | Cons |
|--------|------|------|
| **RDS per team** | Isolation, team ownership | Costly at scale |
| **Shared RDS with schemas** | Cost-effective | Noisy neighbor, complex RBAC |
| **Databases in K8s** | Portable, GitOps | Operational risk |
| **RDS + shared read replicas** | Balanced | Complexity |

### Decision
**RDS per service/team** with shared platform patterns

### Configuration
```
Database Instances:
├── Production
│   ├── payments-db (db.r6g.xlarge, Multi-AZ)
│   ├── orders-db (db.r6g.large, Multi-AZ)
│   ├── users-db (db.r6g.large, Multi-AZ)
│   └── analytics-db (db.r6g.2xlarge, read replica)
├── Staging
│   └── shared-staging-db (db.t3.medium, single-AZ)
└── Development
    └── shared-dev-db (db.t3.small, single-AZ)
```

### Consequences
- ✅ Team isolation and ownership
- ✅ Independent scaling
- ✅ Clear cost attribution
- ❌ More instances to manage
- ❌ Higher base cost

---

## ADR-010: CI/CD Pipeline Architecture

**Date:** 2023-06-01  
**Status:** Accepted

### Context
We need CI/CD pipelines that integrate with GitOps while maintaining security and speed.

### Decision
**GitHub Actions (CI) + ArgoCD (CD)**

### Pipeline Flow
```
Developer Push
      │
      ▼
GitHub Actions (CI)
├── Run tests
├── Security scan (Trivy, Snyk)
├── Build container image
├── Push to ECR
├── Update image tag in GitOps repo
      │
      ▼
ArgoCD (CD)
├── Detect change in GitOps repo
├── Sync to cluster
├── Health check
└── Notify (Slack, GitHub)
```

### Security Controls
1. **Image scanning:** Every image scanned before push
2. **Signed images:** cosign for image signatures
3. **SBOM:** Software Bill of Materials generated
4. **Secret scanning:** No secrets in code

### Consequences
- ✅ Clear separation of CI and CD
- ✅ Git as single source of truth
- ✅ Audit trail for all deployments
- ❌ Two systems to maintain
- ❌ Slight delay in deployment (Git sync)

---

## Decision Log Summary

| ADR | Decision | Date | Status |
|-----|----------|------|--------|
| 001 | AWS EKS for orchestration | 2023-01-15 | Accepted |
| 002 | ArgoCD for GitOps | 2023-02-01 | Accepted |
| 003 | Istio for service mesh | 2023-02-15 | Accepted |
| 004 | PLG stack for observability | 2023-03-01 | Accepted |
| 005 | HashiCorp Vault for secrets | 2023-03-15 | Accepted |
| 006 | Mixed node pools for cost | 2023-04-01 | Accepted |
| 007 | Namespace multi-tenancy | 2023-04-15 | Accepted |
| 008 | ALB + Istio Gateway ingress | 2023-05-01 | Accepted |
| 009 | RDS per team/service | 2023-05-15 | Accepted |
| 010 | GitHub Actions + ArgoCD | 2023-06-01 | Accepted |

---

*This document is maintained by the Platform Team. For questions or to propose changes, open a PR.*

