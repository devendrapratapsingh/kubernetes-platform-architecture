# Disaster Recovery & High Availability

> Comprehensive guide to ensuring 99.99% uptime through redundancy, failover strategies, and disaster recovery procedures.

---

## Table of Contents
1. [Availability Targets](#availability-targets)
2. [High Availability Architecture](#high-availability-architecture)
3. [Failure Scenarios](#failure-scenarios)
4. [Backup Strategy](#backup-strategy)
5. [Disaster Recovery Procedures](#disaster-recovery-procedures)
6. [Testing & Drills](#testing--drills)
7. [Runbooks](#runbooks)

---

## Availability Targets

### Service Level Objectives (SLOs)

| Service Tier | Availability Target | Max Downtime/Year | Max Downtime/Month |
|--------------|---------------------|-------------------|-------------------|
| **Tier 1 (Critical)** | 99.99% | 52 min | 4.3 min |
| **Tier 2 (Important)** | 99.9% | 8.7 hours | 43 min |
| **Tier 3 (Standard)** | 99.5% | 1.8 days | 3.6 hours |

### Tier Classification

```
Tier 1 (Critical) - Business-stopping if unavailable
├── Payment processing
├── User authentication
├── Core API gateway
└── Primary database

Tier 2 (Important) - Degraded experience if unavailable
├── Search service
├── Notification service
├── Reporting dashboard
└── Analytics pipeline

Tier 3 (Standard) - Can tolerate extended outage
├── Batch processing jobs
├── Internal tools
├── Development environments
└── Non-critical integrations
```

### Recovery Objectives

| Metric | Tier 1 | Tier 2 | Tier 3 |
|--------|--------|--------|--------|
| **RTO** (Recovery Time Objective) | 15 min | 1 hour | 4 hours |
| **RPO** (Recovery Point Objective) | 5 min | 1 hour | 24 hours |
| **MTTR** (Mean Time to Recovery) | 18 min | 45 min | 2 hours |

---

## High Availability Architecture

### Multi-AZ Deployment

```
                    Region: eu-west-1
    ┌─────────────────────────────────────────────────────────┐
    │                                                         │
    │   AZ-a (eu-west-1a)    AZ-b (eu-west-1b)    AZ-c (eu-west-1c)
    │   ┌─────────────┐      ┌─────────────┐      ┌─────────────┐
    │   │             │      │             │      │             │
    │   │  EKS Nodes  │      │  EKS Nodes  │      │  EKS Nodes  │
    │   │  (3 nodes)  │      │  (4 nodes)  │      │  (4 nodes)  │
    │   │             │      │             │      │             │
    │   │ ┌─────────┐ │      │ ┌─────────┐ │      │ ┌─────────┐ │
    │   │ │  Pods   │ │      │ │  Pods   │ │      │ │  Pods   │ │
    │   │ │(~150)   │ │      │ │(~150)   │ │      │ │(~150)   │ │
    │   │ └─────────┘ │      │ └─────────┘ │      │ └─────────┘ │
    │   │             │      │             │      │             │
    │   │   NAT GW    │      │   NAT GW    │      │   NAT GW    │
    │   └─────────────┘      └─────────────┘      └─────────────┘
    │          │                    │                    │
    │   ┌──────┴────────────────────┴────────────────────┴─────┐
    │   │                    RDS (Multi-AZ)                    │
    │   │   Primary (AZ-a) ──────► Standby (AZ-b)             │
    │   │                         (Sync Replication)           │
    │   └─────────────────────────────────────────────────────┘
    │                                                         │
    └─────────────────────────────────────────────────────────┘
```

### Pod Distribution Strategy

```yaml
# Topology spread constraints for even distribution
apiVersion: apps/v1
kind: Deployment
metadata:
  name: critical-service
spec:
  replicas: 6
  template:
    spec:
      topologySpreadConstraints:
        # Spread across AZs
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: critical-service
        # Spread across nodes within AZ
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels:
              app: critical-service
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            - labelSelector:
                matchLabels:
                  app: critical-service
              topologyKey: kubernetes.io/hostname
```

### Pod Disruption Budgets

```yaml
# Ensure minimum availability during disruptions
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: critical-service-pdb
spec:
  minAvailable: 2  # Always keep at least 2 pods
  selector:
    matchLabels:
      app: critical-service

---
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: api-gateway-pdb
spec:
  maxUnavailable: 1  # Only 1 pod can be down at a time
  selector:
    matchLabels:
      app: api-gateway
```

### Health Checks Configuration

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: payment-service
spec:
  template:
    spec:
      containers:
        - name: app
          livenessProbe:
            httpGet:
              path: /health/live
              port: 8080
            initialDelaySeconds: 30
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 3
          readinessProbe:
            httpGet:
              path: /health/ready
              port: 8080
            initialDelaySeconds: 5
            periodSeconds: 5
            timeoutSeconds: 3
            failureThreshold: 3
          startupProbe:
            httpGet:
              path: /health/startup
              port: 8080
            initialDelaySeconds: 10
            periodSeconds: 5
            failureThreshold: 30  # 2.5 min max startup time
```

---

## Failure Scenarios

### Scenario Matrix

| Failure Type | Impact | Detection Time | Recovery Time | Automation |
|--------------|--------|----------------|---------------|------------|
| Pod crash | Single service instance | 10 sec | 30 sec | Full |
| Node failure | Multiple pods | 40 sec | 2-5 min | Full |
| AZ failure | 33% capacity | 1 min | 5-10 min | Full |
| Region failure | 100% | 2 min | 30-60 min | Manual |
| Database failure | Data unavailable | 30 sec | 1-2 min | Full |
| Network partition | Partial outage | 1 min | 5 min | Partial |

### Scenario 1: Pod Crash

```
Timeline:
T+0s    Pod crashes
T+10s   Kubelet detects failed health check
T+10s   Pod marked as not ready, removed from service
T+10s   Traffic routed to healthy pods
T+15s   ReplicaSet creates new pod
T+30s   New pod passes readiness check
T+30s   Traffic includes new pod

Impact: Minimal (other replicas handle traffic)
Data Loss: None (stateless)
```

### Scenario 2: Node Failure

```
Timeline:
T+0s    Node becomes unreachable
T+40s   Kubelet stops sending heartbeats
T+40s   Node marked as NotReady
T+5m    Pods evicted (pod-eviction-timeout)
T+5m    Pods rescheduled to healthy nodes
T+7m    Cluster Autoscaler provisions new node
T+10m   New node ready, cluster rebalanced

Impact: Temporary capacity reduction
Data Loss: None (pods rescheduled)

Mitigation: Configure lower pod-eviction-timeout for faster failover
```

### Scenario 3: Availability Zone Failure

```
Timeline:
T+0s    AZ becomes unavailable
T+1m    Health checks fail for AZ
T+1m    ALB stops routing to affected AZ
T+2m    Pods evicted from affected nodes
T+5m    Pods rescheduled to remaining AZs
T+7m    Cluster Autoscaler scales up other AZs
T+10m   Capacity restored

Impact: 33% capacity loss for 10 minutes
Data Loss: None (Multi-AZ RDS, S3)
```

### Scenario 4: Database Failure

```
Primary Database Failure:
T+0s    Primary RDS instance fails
T+30s   RDS detects failure
T+60s   Automatic failover initiated
T+90s   Standby promoted to primary
T+120s  DNS updated, connections restored

Impact: 1-2 minutes database unavailable
Data Loss: <5 minutes (sync replication)
```

---

## Backup Strategy

### Backup Schedule

| Data Type | Method | Frequency | Retention | Location |
|-----------|--------|-----------|-----------|----------|
| RDS (PostgreSQL) | Automated snapshots | Continuous + Daily | 35 days | Same region + S3 |
| EBS Volumes | AWS Backup | Daily | 30 days | Same region |
| etcd | Velero | Every 6 hours | 7 days | S3 (cross-region) |
| S3 Data | Cross-region replication | Real-time | Indefinite | Secondary region |
| ConfigMaps/Secrets | GitOps (ArgoCD) | Real-time | Git history | GitHub |

### RDS Backup Configuration

```hcl
resource "aws_db_instance" "primary" {
  identifier     = "payments-db-primary"
  engine         = "postgres"
  engine_version = "15.4"
  
  # Backup configuration
  backup_retention_period = 35
  backup_window           = "03:00-04:00"  # UTC
  
  # Multi-AZ for HA
  multi_az = true
  
  # Point-in-time recovery
  deletion_protection = true
  
  # Enhanced monitoring
  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn
  
  # Performance insights
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
}

# Cross-region backup
resource "aws_db_instance_automated_backups_replication" "dr" {
  source_db_instance_arn = aws_db_instance.primary.arn
  retention_period       = 14
  kms_key_id            = aws_kms_key.dr_region.arn
  
  # DR region
  provider = aws.dr_region
}
```

### Velero Backup for Kubernetes

```yaml
# Velero backup schedule for etcd/cluster state
apiVersion: velero.io/v1
kind: Schedule
metadata:
  name: cluster-backup
  namespace: velero
spec:
  schedule: "0 */6 * * *"  # Every 6 hours
  template:
    includedNamespaces:
      - "*"
    excludedNamespaces:
      - velero
    includedResources:
      - "*"
    excludedResources:
      - events
      - events.events.k8s.io
    includeClusterResources: true
    snapshotVolumes: true
    storageLocation: default
    volumeSnapshotLocations:
      - default
    ttl: 168h  # 7 days
    
---
# Backup storage location
apiVersion: velero.io/v1
kind: BackupStorageLocation
metadata:
  name: default
  namespace: velero
spec:
  provider: aws
  objectStorage:
    bucket: company-velero-backups
    prefix: production
  config:
    region: eu-west-1
    s3ForcePathStyle: "false"
```

---

## Disaster Recovery Procedures

### DR Runbook: Complete Region Failure

```
┌────────────────────────────────────────────────────────────────┐
│              REGION FAILURE RECOVERY PROCEDURE                  │
│                    Estimated Time: 45-60 min                    │
└────────────────────────────────────────────────────────────────┘

DETECTION (T+0 to T+5min)
├── 1. PagerDuty alert triggers
├── 2. Verify region is actually down (AWS status, manual check)
├── 3. Declare incident (Slack: #incident-major)
└── 4. Assemble incident response team

ASSESSMENT (T+5 to T+10min)
├── 1. Determine affected services
├── 2. Estimate data loss (RPO check)
├── 3. Communicate to stakeholders
└── 4. Decision: Wait for recovery OR failover to DR

FAILOVER DECISION CRITERIA:
├── If AWS estimates >30min recovery → Failover
├── If data loss risk >RPO → Failover
└── If business impact critical → Failover

FAILOVER EXECUTION (T+10 to T+45min)
│
├── Step 1: Database Failover (10 min)
│   ├── a) Promote RDS read replica in DR region
│   ├── b) Update connection strings in Vault
│   └── c) Verify database connectivity
│
├── Step 2: Kubernetes Cluster (15 min)
│   ├── a) Restore Velero backup to DR cluster
│   ├── b) Scale up node groups
│   └── c) Verify pod health
│
├── Step 3: DNS Failover (5 min)
│   ├── a) Update Route53 to point to DR ALB
│   ├── b) Wait for DNS propagation (TTL: 60s)
│   └── c) Verify traffic flowing to DR
│
├── Step 4: Validation (10 min)
│   ├── a) Run smoke tests
│   ├── b) Check key metrics (latency, errors)
│   └── c) Verify data integrity
│
└── Step 5: Communication (5 min)
    ├── a) Update status page
    ├── b) Notify stakeholders
    └── c) Begin incident documentation

POST-FAILOVER:
├── Monitor DR environment closely
├── Prepare for failback when primary recovers
└── Schedule post-incident review
```

### DR Runbook: Database Corruption

```
┌────────────────────────────────────────────────────────────────┐
│           DATABASE CORRUPTION RECOVERY PROCEDURE                │
│                    Estimated Time: 30-60 min                    │
└────────────────────────────────────────────────────────────────┘

DETECTION
├── Alert: "Database integrity check failed"
├── Symptom: Query errors, data inconsistency
└── Verification: Run DBCC CHECKDB or pg_catalog checks

IMMEDIATE ACTIONS
├── 1. Stop all writes (read-only mode)
├── 2. Notify affected teams
├── 3. Assess corruption scope
└── 4. Choose recovery strategy

RECOVERY OPTIONS:

Option A: Point-in-Time Recovery (Preferred)
├── 1. Identify last known good state
├── 2. Create new RDS instance from PITR
├── 3. Validate data integrity
├── 4. Switch applications to new instance
└── Estimated time: 30-45 min

Option B: Restore from Snapshot
├── 1. Identify appropriate snapshot
├── 2. Restore snapshot to new instance
├── 3. Replay transaction logs if available
├── 4. Validate and switch traffic
└── Estimated time: 45-60 min

Option C: Manual Data Repair
├── 1. Only for localized corruption
├── 2. Restore specific tables/rows
├── 3. Requires DBA expertise
└── Estimated time: Variable

VALIDATION STEPS:
├── Run integrity checks on restored DB
├── Compare row counts with last backup
├── Verify application functionality
└── Run data quality checks
```

---

## Testing & Drills

### Disaster Recovery Testing Schedule

| Test Type | Frequency | Duration | Participants |
|-----------|-----------|----------|--------------|
| Backup restoration | Monthly | 2 hours | Platform team |
| Pod failure simulation | Weekly | 30 min | Automated |
| Node failure simulation | Monthly | 1 hour | Platform team |
| AZ failure simulation | Quarterly | 4 hours | Full team |
| Full DR failover | Annually | 8 hours | All teams |

### Chaos Engineering with Litmus

```yaml
# Pod delete experiment
apiVersion: litmuschaos.io/v1alpha1
kind: ChaosEngine
metadata:
  name: pod-delete-chaos
  namespace: team-payments-prod
spec:
  engineState: active
  appinfo:
    appns: team-payments-prod
    applabel: app=payment-service
    appkind: deployment
  chaosServiceAccount: litmus-admin
  experiments:
    - name: pod-delete
      spec:
        components:
          env:
            - name: TOTAL_CHAOS_DURATION
              value: "30"
            - name: CHAOS_INTERVAL
              value: "10"
            - name: FORCE
              value: "false"

---
# Node drain experiment
apiVersion: litmuschaos.io/v1alpha1
kind: ChaosEngine
metadata:
  name: node-drain-chaos
spec:
  engineState: active
  auxiliaryAppInfo: ""
  chaosServiceAccount: litmus-admin
  experiments:
    - name: node-drain
      spec:
        components:
          env:
            - name: TOTAL_CHAOS_DURATION
              value: "60"
            - name: APP_NAMESPACE
              value: "team-payments-prod"
            - name: APP_LABEL
              value: "app=payment-service"
```

### DR Drill Checklist

```markdown
## Pre-Drill Preparation
- [ ] Schedule maintenance window
- [ ] Notify all stakeholders
- [ ] Prepare rollback plan
- [ ] Verify backup integrity
- [ ] Document current state

## During Drill
- [ ] Start incident timer
- [ ] Execute failover procedure
- [ ] Document each step and timing
- [ ] Record any deviations from runbook
- [ ] Validate service functionality

## Post-Drill
- [ ] Measure actual RTO vs target
- [ ] Measure actual RPO vs target
- [ ] Document lessons learned
- [ ] Update runbooks based on findings
- [ ] Schedule follow-up improvements

## Success Criteria
- [ ] RTO met (<15 min for Tier 1)
- [ ] RPO met (<5 min for Tier 1)
- [ ] All critical services restored
- [ ] No data loss
- [ ] Runbook followed without major issues
```

---

## Runbooks

### Runbook: Node Not Ready

```
ALERT: KubernetesNodeNotReady
SEVERITY: Warning
DESCRIPTION: Node has been not ready for >5 minutes

DIAGNOSIS:
1. Check node status
   $ kubectl get node <node-name> -o yaml
   $ kubectl describe node <node-name>

2. Check node conditions
   - Ready: Should be True
   - MemoryPressure: Should be False
   - DiskPressure: Should be False
   - PIDPressure: Should be False

3. SSH to node (if accessible)
   $ ssh -i key.pem ec2-user@<node-ip>
   $ systemctl status kubelet
   $ journalctl -u kubelet -f

RESOLUTION:
├── If kubelet crashed:
│   $ sudo systemctl restart kubelet
│
├── If disk pressure:
│   $ sudo docker system prune -af
│   $ sudo journalctl --vacuum-size=500M
│
├── If memory pressure:
│   $ Check for memory leaks in pods
│   $ Consider cordoning and draining
│
└── If node unrecoverable:
    $ kubectl cordon <node-name>
    $ kubectl drain <node-name> --ignore-daemonsets
    $ Terminate EC2 instance (ASG will replace)

ESCALATION:
- If >2 nodes affected: Page on-call
- If >33% nodes affected: Declare incident
```

### Runbook: High API Server Latency

```
ALERT: KubeAPIServerHighLatency
SEVERITY: Critical
DESCRIPTION: API server p99 latency >1s for 5 minutes

DIAGNOSIS:
1. Check API server metrics
   $ kubectl get --raw /metrics | grep apiserver_request_duration

2. Identify slow endpoints
   $ kubectl get --raw /metrics | grep apiserver_request_duration | sort -t' ' -k2 -rn | head

3. Check etcd health
   $ kubectl -n kube-system exec etcd-master -- etcdctl endpoint health

4. Review recent changes
   - New deployments?
   - Config changes?
   - Traffic spike?

RESOLUTION:
├── If caused by high traffic:
│   ├── Enable API priority and fairness
│   └── Add rate limiting for non-critical clients
│
├── If caused by etcd:
│   ├── Check etcd disk latency
│   ├── Compact etcd database
│   └── Consider etcd defrag (maintenance window)
│
├── If caused by webhook:
│   ├── Identify slow webhooks
│   └── Increase webhook timeout or fix webhook
│
└── If caused by bad controller:
    ├── Identify misbehaving controller
    └── Scale down or restart controller

ESCALATION:
- If latency >5s: Declare incident
- If API server unreachable: Page everyone
```

---

## Metrics & Monitoring

### Availability Dashboard

```yaml
# Grafana dashboard panels
panels:
  - title: "Service Availability (30 days)"
    type: stat
    query: |
      1 - (
        sum(increase(probe_success_total{job="blackbox"}[30d])) 
        / 
        sum(increase(probe_total{job="blackbox"}[30d]))
      )
    thresholds:
      - value: 0.9999
        color: green
      - value: 0.999
        color: yellow
      - value: 0
        color: red

  - title: "MTTR (Last 30 days)"
    type: stat
    query: |
      avg(
        time() - alertmanager_alert_start_time{alertstate="firing"}
      )

  - title: "Failed Backup Count"
    type: stat
    query: |
      count(velero_backup_failure_total > 0)
```

### Alerting Rules

```yaml
groups:
  - name: high-availability
    rules:
      - alert: HighPodRestartRate
        expr: |
          increase(kube_pod_container_status_restarts_total[1h]) > 5
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Pod {{ $labels.pod }} restarting frequently"
          
      - alert: NodeCountBelowMinimum
        expr: |
          count(kube_node_status_condition{condition="Ready",status="true"}) < 6
        for: 5m
        labels:
          severity: critical
        annotations:
          summary: "Cluster has fewer than minimum required nodes"
          
      - alert: BackupFailed
        expr: |
          velero_backup_failure_total > 0
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "Velero backup failed"
```

---

## Summary

### Key Takeaways

1. **Design for failure:** Every component should be redundant
2. **Test regularly:** Untested backups are not backups
3. **Automate recovery:** Reduce human error in crisis
4. **Document everything:** Runbooks save time when it matters
5. **Learn from incidents:** Every failure is an improvement opportunity

### Quick Reference

| Scenario | Detection | Recovery | Contact |
|----------|-----------|----------|---------|
| Pod failure | 10s | 30s | Automated |
| Node failure | 40s | 5min | Automated |
| AZ failure | 1min | 10min | Platform team |
| Region failure | 2min | 45min | All hands |
| Database failure | 30s | 2min | DBA team |

---

*Last Updated: December 2024*
*Next DR Drill: Q1 2025*

