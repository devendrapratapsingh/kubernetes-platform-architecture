# Challenges & Lessons Learned

> Real-world problems encountered during platform implementation and how we solved them.

---

## Table of Contents
1. [Production Incidents](#production-incidents)
2. [Performance Challenges](#performance-challenges)
3. [Scaling Issues](#scaling-issues)
4. [Security Incidents](#security-incidents)
5. [Cost Overruns](#cost-overruns)
6. [Migration Failures](#migration-failures)
7. [Key Takeaways](#key-takeaways)

---

## Production Incidents

### Incident 1: etcd Database Size Exceeded Limit

**Date:** March 2024  
**Severity:** SEV1 (Production outage)  
**Duration:** 45 minutes

**What Happened:**
```
Error: etcdserver: mvcc: database space exceeded
```
The etcd database reached its default 2GB limit, causing the Kubernetes API server to become read-only. No new pods could be scheduled, deployments failed.

**Root Cause:**
- Excessive number of Kubernetes events (not being cleaned up)
- Large ConfigMaps with full configuration files
- Too many completed Jobs not being garbage collected

**Impact:**
- 45 minutes of inability to deploy
- Existing workloads continued running (no customer impact)
- CI/CD pipelines failed

**Resolution:**
```bash
# Emergency fix: Compact and defrag etcd
etcdctl --endpoints=https://127.0.0.1:2379 compact $(etcdctl endpoint status --write-out=json | jq -r '.[0].Status.header.revision')
etcdctl --endpoints=https://127.0.0.1:2379 defrag

# Increase quota (requires etcd restart)
--quota-backend-bytes=8589934592  # 8GB
```

**Prevention Measures Implemented:**
1. Set TTL on Kubernetes events (1 hour retention)
2. Configure Job history limits (`successfulJobsHistoryLimit: 3`)
3. Added monitoring alert for etcd database size >70%
4. Regular automated compaction schedule

**Monitoring Added:**
```yaml
- alert: EtcdDatabaseSizeWarning
  expr: etcd_mvcc_db_total_size_in_bytes > 6442450944  # 6GB
  for: 5m
  labels:
    severity: warning
  annotations:
    summary: "etcd database size approaching limit"
```

---

### Incident 2: DNS Resolution Failures Causing Cascading Outage

**Date:** June 2024  
**Severity:** SEV1  
**Duration:** 23 minutes

**What Happened:**
Services started failing with DNS resolution errors:
```
Error: dial tcp: lookup payment-service.team-payments.svc.cluster.local: no such host
```

**Root Cause:**
- CoreDNS pods were running on nodes that became resource-constrained
- A memory leak in a team's application caused node memory pressure
- Kubernetes evicted CoreDNS pods, but they couldn't reschedule fast enough

**Impact:**
- All inter-service communication failed
- Payment processing down for 23 minutes
- Estimated revenue impact: $150,000

**Resolution:**
1. Immediately scaled CoreDNS to more replicas
2. Cordoned affected nodes
3. Restarted CoreDNS pods on healthy nodes

**Prevention Measures Implemented:**
```yaml
# PriorityClass for critical system components
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: system-cluster-critical
value: 2000001000
globalDefault: false
description: "Critical cluster components"

---
# CoreDNS with high priority and guaranteed resources
apiVersion: apps/v1
kind: Deployment
metadata:
  name: coredns
spec:
  template:
    spec:
      priorityClassName: system-cluster-critical
      containers:
      - name: coredns
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 500m
            memory: 256Mi
```

**Additional Changes:**
- Implemented node-local DNS cache (reduces CoreDNS load by 80%)
- Added PodDisruptionBudget for CoreDNS (minAvailable: 2)
- Topology spread constraints across all AZs

---

### Incident 3: Certificate Expiration Causing Service Mesh Outage

**Date:** August 2024  
**Severity:** SEV1  
**Duration:** 35 minutes

**What Happened:**
```
TLS handshake error: certificate has expired
```
Istio's intermediate CA certificate expired, breaking all mTLS communication.

**Root Cause:**
- Istio CA certificate was set to expire in 1 year during initial setup
- No monitoring on certificate expiration
- Renewal process wasn't documented or automated

**Impact:**
- All service-to-service communication failed
- Complete platform outage for 35 minutes

**Resolution:**
```bash
# Emergency: Regenerate Istio CA certificates
istioctl x precheck
kubectl delete secret istio-ca-secret -n istio-system
istioctl install --set profile=production
kubectl rollout restart deployment -n istio-system
```

**Prevention Measures Implemented:**
```yaml
# Certificate monitoring
- alert: CertificateExpirationWarning
  expr: |
    (x509_cert_expiry - time()) / 86400 < 30
  for: 1h
  labels:
    severity: warning
  annotations:
    summary: "Certificate {{ $labels.cn }} expires in {{ $value }} days"

- alert: CertificateExpirationCritical
  expr: |
    (x509_cert_expiry - time()) / 86400 < 7
  for: 1h
  labels:
    severity: critical
```

**Automation Added:**
- cert-manager for automatic certificate renewal
- Monthly certificate audit in runbook
- 30/14/7 day expiration alerts

---

## Performance Challenges

### Challenge 1: API Gateway P99 Latency Spike

**Problem:**
API Gateway P99 latency increased from 100ms to 2.5 seconds during peak hours.

**Investigation:**
```bash
# Check Envoy sidecar resource usage
kubectl top pods -n istio-system
kubectl logs -n istio-system -l app=istio-ingressgateway --tail=1000

# Found: Envoy running out of worker threads
```

**Root Cause:**
- Default Envoy configuration had only 2 worker threads
- Each worker was handling 5000+ concurrent connections
- Thread exhaustion caused request queuing

**Solution:**
```yaml
# Tune Envoy proxy configuration
apiVersion: install.istio.io/v1alpha1
kind: IstioOperator
spec:
  meshConfig:
    defaultConfig:
      concurrency: 4  # Match CPU cores
      proxyStatsMatcher:
        inclusionPrefixes:
          - "cluster.outbound"
          - "http"
  components:
    ingressGateways:
    - name: istio-ingressgateway
      k8s:
        resources:
          requests:
            cpu: 2000m
            memory: 2Gi
          limits:
            cpu: 4000m
            memory: 4Gi
        hpaSpec:
          minReplicas: 5
          maxReplicas: 20
```

**Results:**
- P99 latency reduced from 2.5s to 89ms
- Throughput increased by 300%

---

### Challenge 2: Database Connection Pool Exhaustion

**Problem:**
```
FATAL: too many connections for role "app_user"
FATAL: remaining connection slots are reserved for superuser
```

**Investigation:**
- RDS max_connections: 1000
- Application pods: 50, each with connection pool of 25
- Total potential connections: 1250 > 1000

**Root Cause:**
- Each Kubernetes pod opened its own connection pool
- Scaling up added more pods = more connections
- No centralized connection pooling

**Solution:**
Implemented PgBouncer as connection pooler:

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pgbouncer
spec:
  replicas: 3
  template:
    spec:
      containers:
      - name: pgbouncer
        image: bitnami/pgbouncer:1.21.0
        env:
        - name: PGBOUNCER_POOL_MODE
          value: transaction  # Key: transaction pooling
        - name: PGBOUNCER_MAX_CLIENT_CONN
          value: "5000"
        - name: PGBOUNCER_DEFAULT_POOL_SIZE
          value: "50"
        - name: PGBOUNCER_MAX_DB_CONNECTIONS
          value: "200"
```

**Results:**
- Database connections reduced from 1250 to 200
- Application can scale to 200+ pods
- Query latency improved by 15%

---

### Challenge 3: Memory Leak in Java Application

**Problem:**
Java services restarting due to OOMKilled every 4-6 hours.

**Investigation:**
```bash
# Heap dump analysis
kubectl exec -it payment-service-xxx -- jmap -dump:live,format=b,file=/tmp/heapdump.hprof 1
kubectl cp payment-service-xxx:/tmp/heapdump.hprof ./heapdump.hprof

# Found: Unbounded cache growth
```

**Root Cause:**
- Application using in-memory cache without eviction policy
- Session objects not being garbage collected
- JVM heap set too close to container limit

**Solution:**
```yaml
# Proper JVM configuration for containers
containers:
- name: app
  resources:
    requests:
      memory: 2Gi
    limits:
      memory: 2Gi
  env:
  - name: JAVA_OPTS
    value: >-
      -XX:+UseContainerSupport
      -XX:MaxRAMPercentage=75.0
      -XX:InitialRAMPercentage=50.0
      -XX:+HeapDumpOnOutOfMemoryError
      -XX:HeapDumpPath=/tmp/heapdump.hprof
      -XX:+ExitOnOutOfMemoryError
```

**Additional Changes:**
- Implemented cache eviction (Caffeine with 10-minute TTL)
- Added JMX monitoring for heap usage
- Alert when heap > 80% for 10 minutes

---

## Scaling Issues

### Issue 1: Cluster Autoscaler Too Slow

**Problem:**
During traffic spikes, new nodes took 5-7 minutes to provision, causing pod pending states and degraded service.

**Root Cause:**
- Standard AMI required downloading container images on boot
- Security scanning added 2 minutes to boot time
- Default autoscaler settings too conservative

**Solution:**

1. **Pre-baked AMIs with Packer:**
```hcl
# packer/eks-node.pkr.hcl
source "amazon-ebs" "eks-node" {
  instance_type = "m5.large"
  source_ami_filter {
    filters = {
      name = "amazon-eks-node-1.28-*"
    }
    owners = ["amazon"]
  }
}

build {
  sources = ["source.amazon-ebs.eks-node"]
  
  # Pre-pull critical images
  provisioner "shell" {
    inline = [
      "docker pull istio/proxyv2:1.20.0",
      "docker pull grafana/promtail:2.9.0",
      "docker pull public.ecr.aws/datadog/agent:latest",
    ]
  }
}
```

2. **Aggressive Autoscaler Settings:**
```yaml
extraArgs:
  scale-down-delay-after-add: 5m  # Was 10m
  scale-down-unneeded-time: 5m    # Was 10m
  max-node-provision-time: 10m    # Fail fast
  scan-interval: 10s              # Was 30s
```

3. **Over-provisioning with Pause Pods:**
```yaml
# Keep 2 nodes worth of "buffer" capacity
apiVersion: apps/v1
kind: Deployment
metadata:
  name: overprovisioning
spec:
  replicas: 4
  template:
    spec:
      priorityClassName: overprovisioning  # -1 priority
      containers:
      - name: pause
        image: k8s.gcr.io/pause
        resources:
          requests:
            cpu: 2000m
            memory: 8Gi
```

**Results:**
- Node provisioning time reduced from 7 minutes to 2 minutes
- Pod pending time reduced from 5 minutes to 30 seconds

---

### Issue 2: HPA Thrashing

**Problem:**
HPA continuously scaling up and down, causing service instability.

```
Events:
  Normal   SuccessfulRescale  1m    horizontal-pod-autoscaler  New size: 10
  Normal   SuccessfulRescale  2m    horizontal-pod-autoscaler  New size: 5
  Normal   SuccessfulRescale  3m    horizontal-pod-autoscaler  New size: 12
  Normal   SuccessfulRescale  4m    horizontal-pod-autoscaler  New size: 6
```

**Root Cause:**
- Target CPU utilization set too low (50%)
- No stabilization window configured
- Metrics fluctuating due to batch job patterns

**Solution:**
```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
spec:
  minReplicas: 3
  maxReplicas: 50
  metrics:
  - type: Resource
    resource:
      name: cpu
      target:
        type: Utilization
        averageUtilization: 70  # Increased from 50
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 300  # 5 minute cooldown
      policies:
      - type: Percent
        value: 10  # Max 10% reduction per minute
        periodSeconds: 60
    scaleUp:
      stabilizationWindowSeconds: 60
      policies:
      - type: Percent
        value: 100
        periodSeconds: 15
      - type: Pods
        value: 4
        periodSeconds: 15
      selectPolicy: Max
```

**Results:**
- Scaling events reduced from 50/hour to 5/hour
- Service stability improved significantly

---

## Security Incidents

### Incident 1: Compromised Service Account Token

**Date:** July 2024  
**Severity:** SEV2  
**Detection Method:** Anomaly detection

**What Happened:**
Unusual API server requests detected from a pod that shouldn't have cluster-wide permissions.

**Investigation:**
```bash
# Audit log analysis
kubectl logs -n kube-system -l component=kube-apiserver | grep "user\":\"system:serviceaccount:team-alpha"

# Found: Pod listing secrets from other namespaces
```

**Root Cause:**
- Developer accidentally used default service account
- Default service account had overly permissive ClusterRole binding (legacy)

**Immediate Response:**
1. Revoked service account token
2. Deleted overly permissive ClusterRoleBinding
3. Rotated all secrets in affected namespaces

**Prevention Measures:**
```yaml
# OPA Gatekeeper policy: Require explicit service account
apiVersion: constraints.gatekeeper.sh/v1beta1
kind: K8sRequireServiceAccount
metadata:
  name: require-explicit-service-account
spec:
  match:
    kinds:
      - apiGroups: [""]
        kinds: ["Pod"]
    excludedNamespaces: ["kube-system"]
  parameters:
    forbiddenServiceAccounts:
      - default

---
# Disable auto-mounting of service account tokens
apiVersion: v1
kind: ServiceAccount
metadata:
  name: default
automountServiceAccountToken: false
```

---

### Incident 2: Secrets Exposed in Logs

**Date:** September 2024  
**Severity:** SEV2

**What Happened:**
Database credentials were found in application logs shipped to centralized logging.

**Root Cause:**
- Application logging full request/response bodies
- Debug logging accidentally enabled in production
- No log scrubbing configured

**Solution:**
```yaml
# Promtail pipeline to scrub sensitive data
pipeline_stages:
  - match:
      selector: '{app=~".+"}'
      stages:
        - regex:
            expression: '(?i)(password|secret|token|api_key|apikey|auth)(["\s:=]+)([^\s"]+)'
        - template:
            source: password
            template: '[REDACTED]'
        - replace:
            expression: '(?i)(password|secret|token|api_key)=\S+'
            replace: '$1=[REDACTED]'
        - replace:
            expression: '[0-9]{16}'  # Credit card numbers
            replace: '[CARD_REDACTED]'
```

**Additional Measures:**
- Added pre-commit hooks to detect secrets
- Implemented secret scanning in CI/CD
- Audit of all logging configurations

---

## Cost Overruns

### Issue 1: Unexpected NAT Gateway Charges

**Problem:**
Monthly NAT Gateway bill increased from $2,000 to $8,000 unexpectedly.

**Investigation:**
```bash
# VPC Flow Logs analysis
aws logs filter-log-events \
  --log-group-name vpc-flow-logs \
  --filter-pattern "OK" \
  --query 'events[*].message'

# Found: Massive data transfer to S3 through NAT
```

**Root Cause:**
- Application pulling large datasets from S3
- S3 traffic routing through NAT Gateway ($0.045/GB)
- No VPC endpoint for S3

**Solution:**
```hcl
# S3 Gateway Endpoint (FREE!)
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
}

# ECR endpoints to avoid NAT for image pulls
resource "aws_vpc_endpoint" "ecr_api" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.ecr.api"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = aws_subnet.private[*].id
}
```

**Results:**
- NAT Gateway costs reduced from $8,000 to $1,800/month
- Added monitoring for NAT Gateway data transfer

---

### Issue 2: Spot Instance Interruptions Causing Outages

**Problem:**
Aggressive spot instance usage (90%) led to cascading failures when spot market reclaimed instances.

**Root Cause:**
- All pods scheduled on spot instances
- No capacity reservations for critical services
- Spot interruption handling not implemented

**Solution:**
```yaml
# Tiered node strategy
node_groups:
  # Critical workloads - always On-Demand
  critical:
    capacity_type: ON_DEMAND
    min_size: 3
    labels:
      workload-type: critical
  
  # General workloads - mixed
  general:
    capacity_type: SPOT
    instance_types:
      - m5.2xlarge
      - m5a.2xlarge
      - m5n.2xlarge
      - m4.2xlarge  # Multiple instance types for availability
    min_size: 3
    
# Pod topology for critical services
apiVersion: apps/v1
kind: Deployment
metadata:
  name: payment-service
spec:
  template:
    spec:
      nodeSelector:
        workload-type: critical
      tolerations: []  # No spot toleration
```

**Results:**
- Zero spot-related outages since implementation
- Maintained 70% cost savings from spot (on eligible workloads)

---

## Migration Failures

### Failure 1: Database Migration Data Loss

**Date:** During Wave 3 migration  
**Impact:** 4 hours of data loss for non-critical service

**What Happened:**
DMS replication task failed silently, and cutover proceeded without verification.

**Root Cause:**
- Large BLOB columns exceeded DMS memory limit
- Error logged but not alerted
- Cutover checklist skipped verification step

**Lessons Learned:**
1. **Always verify row counts before cutover**
```sql
-- Pre-cutover verification
SELECT 
  (SELECT COUNT(*) FROM source_db.orders) as source_count,
  (SELECT COUNT(*) FROM target_db.orders) as target_count,
  (SELECT MAX(updated_at) FROM source_db.orders) as source_latest,
  (SELECT MAX(updated_at) FROM target_db.orders) as target_latest;
```

2. **Monitor DMS task health**
```yaml
- alert: DMSReplicationLag
  expr: aws_dms_replication_task_cdc_latency_source > 60
  for: 5m
  labels:
    severity: critical
```

3. **Test with production-like data volumes**

---

## Key Takeaways

### Top 10 Lessons Learned

1. **Monitor everything that can fail**
   - Certificate expiration
   - Database connections
   - DNS resolution time
   - etcd size

2. **Design for failure from day 1**
   - PodDisruptionBudgets
   - Multi-AZ deployment
   - Circuit breakers

3. **Connection pooling is critical**
   - Don't let each pod manage its own database connections
   - Use PgBouncer or similar

4. **Container resource management**
   - Set appropriate limits
   - Use VPA to find optimal values
   - Monitor OOMKilled events

5. **Certificate management must be automated**
   - Use cert-manager
   - Monitor expiration
   - Document renewal process

6. **Cost monitoring should be real-time**
   - Daily cost anomaly alerts
   - VPC endpoints for AWS services
   - Tag everything for attribution

7. **Autoscaling needs tuning**
   - Stabilization windows prevent thrashing
   - Buffer capacity for immediate response
   - Pre-baked AMIs for fast node provisioning

8. **Security is an ongoing process**
   - Least privilege service accounts
   - Regular secret rotation
   - Log scrubbing for sensitive data

9. **Test migrations with production data**
   - Data volumes matter
   - Edge cases appear at scale
   - Always verify before cutover

10. **Document incidents and learn**
    - Blameless postmortems
    - Update runbooks
    - Share learnings widely

---

### Metrics Improvements from Lessons

| Metric | Before Lessons | After Lessons |
|--------|---------------|---------------|
| MTTR | 45 min | 18 min |
| Incidents/month | 12 | 3 |
| Change failure rate | 20% | 3% |
| Alert noise | 500/day | 50/day |
| Cost overruns | Monthly | None in 6 months |

---

*These challenges and lessons are documented to help others avoid similar issues. Each incident made our platform more resilient.*

