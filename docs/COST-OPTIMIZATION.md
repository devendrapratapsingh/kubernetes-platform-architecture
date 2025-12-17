# Cost Optimization Guide

> FinOps strategies that achieved 35% infrastructure cost reduction ($23K/month savings) while maintaining performance and reliability.

---

## Table of Contents
1. [Cost Overview](#cost-overview)
2. [Optimization Strategies](#optimization-strategies)
3. [Compute Optimization](#compute-optimization)
4. [Storage Optimization](#storage-optimization)
5. [Network Optimization](#network-optimization)
6. [Database Optimization](#database-optimization)
7. [Monitoring & Governance](#monitoring--governance)
8. [Cost Allocation](#cost-allocation)

---

## Cost Overview

### Before vs After Optimization

| Category | Before | After | Savings |
|----------|--------|-------|---------|
| **Compute (EKS)** | $38,500 | $24,200 | $14,300 (37%) |
| **Storage (EBS/S3)** | $8,200 | $5,100 | $3,100 (38%) |
| **Database (RDS)** | $12,400 | $8,900 | $3,500 (28%) |
| **Network (NAT/Data)** | $4,900 | $3,200 | $1,700 (35%) |
| **Other** | $1,000 | $600 | $400 (40%) |
| **TOTAL** | **$65,000** | **$42,000** | **$23,000 (35%)** |

### Monthly Cost Breakdown (Current)

```
                    Monthly AWS Cost Breakdown
    ┌────────────────────────────────────────────────────────┐
    │                                                        │
    │  Compute (EKS)          ████████████████████  $24,200  │
    │  Database (RDS)         ██████████           $8,900   │
    │  Storage (EBS/S3)       ██████               $5,100   │
    │  Network (NAT/Transfer) █████                $3,200   │
    │  Other                  █                    $600     │
    │                                                        │
    │  Total: $42,000/month                                  │
    │  Annual: $504,000                                      │
    └────────────────────────────────────────────────────────┘
```

### Annual Savings Impact

| Metric | Value |
|--------|-------|
| Monthly savings | $23,000 |
| Annual savings | $276,000 |
| 3-year savings | $828,000 |
| ROI on optimization effort | 15x |

---

## Optimization Strategies

### Strategy Overview

```
Cost Optimization Pyramid
            
                    ╱╲
                   ╱  ╲
                  ╱ 5  ╲        5. Architecture changes
                 ╱──────╲          (long-term, high impact)
                ╱   4    ╲      4. Reserved capacity
               ╱──────────╲        (commitment, medium impact)
              ╱     3      ╲    3. Spot instances
             ╱──────────────╲      (immediate, high impact)
            ╱       2        ╲  2. Right-sizing
           ╱──────────────────╲    (immediate, medium impact)
          ╱         1          ╲ 1. Waste elimination
         ╱──────────────────────╲   (immediate, low effort)
```

### Implementation Priority

| Strategy | Effort | Savings | Timeline | Risk |
|----------|--------|---------|----------|------|
| Eliminate waste | Low | 5-10% | 1 week | None |
| Right-sizing | Medium | 10-20% | 2 weeks | Low |
| Spot instances | Medium | 20-30% | 2 weeks | Medium |
| Reserved capacity | Low | 30-40% | 1 week | Financial |
| Architecture changes | High | 10-30% | Months | Medium |

---

## Compute Optimization

### 1. Eliminate Idle Resources

**Identified Waste:**
```
Waste Category                   Monthly Cost    Action Taken
─────────────────────────────────────────────────────────────
Oversized dev environments       $3,200          Scaled down
Unused load balancers            $1,100          Deleted
Orphaned EBS volumes             $800            Deleted
Idle EC2 instances               $600            Terminated
Unattached Elastic IPs           $150            Released
─────────────────────────────────────────────────────────────
Total Waste Eliminated           $5,850/month
```

**Automation Script:**
```python
#!/usr/bin/env python3
"""
waste_detector.py - Identify and report idle AWS resources
"""

import boto3
from datetime import datetime, timedelta

def find_idle_ec2_instances():
    """Find EC2 instances with <5% CPU for 7 days"""
    cloudwatch = boto3.client('cloudwatch')
    ec2 = boto3.client('ec2')
    
    idle_instances = []
    instances = ec2.describe_instances()
    
    for reservation in instances['Reservations']:
        for instance in reservation['Instances']:
            if instance['State']['Name'] != 'running':
                continue
                
            # Get CPU utilization for last 7 days
            response = cloudwatch.get_metric_statistics(
                Namespace='AWS/EC2',
                MetricName='CPUUtilization',
                Dimensions=[{'Name': 'InstanceId', 'Value': instance['InstanceId']}],
                StartTime=datetime.now() - timedelta(days=7),
                EndTime=datetime.now(),
                Period=86400,
                Statistics=['Average']
            )
            
            if response['Datapoints']:
                avg_cpu = sum(d['Average'] for d in response['Datapoints']) / len(response['Datapoints'])
                if avg_cpu < 5:
                    idle_instances.append({
                        'InstanceId': instance['InstanceId'],
                        'InstanceType': instance['InstanceType'],
                        'AvgCPU': avg_cpu,
                        'Name': next((t['Value'] for t in instance.get('Tags', []) if t['Key'] == 'Name'), 'N/A')
                    })
    
    return idle_instances

def find_unattached_ebs_volumes():
    """Find EBS volumes not attached to any instance"""
    ec2 = boto3.client('ec2')
    
    volumes = ec2.describe_volumes(
        Filters=[{'Name': 'status', 'Values': ['available']}]
    )
    
    unattached = []
    for vol in volumes['Volumes']:
        cost = vol['Size'] * 0.10  # gp3 pricing ~$0.10/GB/month
        unattached.append({
            'VolumeId': vol['VolumeId'],
            'Size': vol['Size'],
            'MonthlyCost': cost,
            'Created': vol['CreateTime'].strftime('%Y-%m-%d')
        })
    
    return unattached
```

### 2. Right-Sizing

**Analysis Results:**
```
Instance Right-Sizing Recommendations
────────────────────────────────────────────────────────────────
Instance           Current         Recommended     Savings/Month
────────────────────────────────────────────────────────────────
api-gateway-*      m5.4xlarge      m6i.2xlarge    $420
payment-service-*  m5.2xlarge      m6i.xlarge     $280
batch-processor-*  r5.2xlarge      r6i.xlarge     $310
cache-nodes-*      r5.xlarge       r6g.large      $180
────────────────────────────────────────────────────────────────
Total Right-Sizing Savings                        $1,190/month
```

**VPA Recommendations:**
```yaml
# VPA to identify optimal resource allocation
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: payment-service-vpa
spec:
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: payment-service
  updatePolicy:
    updateMode: "Off"  # Recommendation only, don't auto-apply
  resourcePolicy:
    containerPolicies:
      - containerName: "*"
        minAllowed:
          cpu: 100m
          memory: 128Mi
        maxAllowed:
          cpu: 4
          memory: 8Gi
```

### 3. Spot Instance Strategy

**Spot Instance Implementation:**
```hcl
# Terraform configuration for spot instances
resource "aws_eks_node_group" "spot" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "spot-general"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = aws_subnet.private[*].id
  
  capacity_type = "SPOT"
  
  instance_types = [
    "m6i.2xlarge",   # Primary choice
    "m5.2xlarge",    # Fallback 1
    "m5a.2xlarge",   # Fallback 2
    "m5n.2xlarge",   # Fallback 3
    "m4.2xlarge"     # Last resort
  ]
  
  scaling_config {
    desired_size = 6
    max_size     = 20
    min_size     = 3
  }
  
  labels = {
    "workload-type"                    = "spot-friendly"
    "node.kubernetes.io/lifecycle"     = "spot"
  }
  
  taint {
    key    = "spot"
    value  = "true"
    effect = "NO_SCHEDULE"
  }
  
  tags = {
    "k8s.io/cluster-autoscaler/enabled" = "true"
  }
}
```

**Spot Workload Configuration:**
```yaml
# Deployment tolerating spot instances
apiVersion: apps/v1
kind: Deployment
metadata:
  name: notification-service
spec:
  replicas: 6
  template:
    spec:
      tolerations:
        - key: "spot"
          operator: "Equal"
          value: "true"
          effect: "NoSchedule"
      nodeSelector:
        workload-type: spot-friendly
      # Handle spot interruptions gracefully
      terminationGracePeriodSeconds: 120
      containers:
        - name: app
          lifecycle:
            preStop:
              exec:
                command: ["/bin/sh", "-c", "sleep 90"]
```

**Spot Savings:**
```
Spot Instance Savings Analysis
────────────────────────────────────────────────────────────
Instance Type    On-Demand    Spot Avg     Savings    Count
────────────────────────────────────────────────────────────
m6i.2xlarge      $0.384/hr    $0.115/hr    70%        6
m5.2xlarge       $0.384/hr    $0.120/hr    69%        -
────────────────────────────────────────────────────────────
Monthly Spot Savings: $8,800
Interruption Rate: <5% (handled gracefully)
```

### 4. Reserved Instances / Savings Plans

**Commitment Strategy:**
```
Reserved Capacity Plan
────────────────────────────────────────────────────────────
Resource              Commitment    Term      Discount    Monthly Savings
────────────────────────────────────────────────────────────
EC2 (baseline)        3 nodes       1-year    40%         $1,800
RDS (primary)         Multi-AZ      1-year    35%         $2,100
ElastiCache           2 nodes       1-year    30%         $400
Compute Savings Plan  $5,000/mo     1-year    25%         $1,250
────────────────────────────────────────────────────────────
Total RI/SP Savings                                       $5,550/month
```

---

## Storage Optimization

### EBS Optimization

**Volume Type Migration:**
```
EBS Volume Optimization
────────────────────────────────────────────────────────────
Volume Use Case      Before           After            Savings
────────────────────────────────────────────────────────────
Root volumes         gp2 (100GB)      gp3 (50GB)       60%
Data volumes         io1 (3000 IOPS)  gp3 (3000 IOPS)  50%
Backup volumes       gp2              sc1              80%
────────────────────────────────────────────────────────────
```

**Snapshot Lifecycle Policy:**
```json
{
  "PolicyType": "EBS_SNAPSHOT_MANAGEMENT",
  "ResourceTypes": ["VOLUME"],
  "TargetTags": [{"Key": "Backup", "Value": "true"}],
  "Schedules": [
    {
      "Name": "DailySnapshots",
      "CreateRule": {
        "Interval": 24,
        "IntervalUnit": "HOURS",
        "Times": ["03:00"]
      },
      "RetainRule": {
        "Count": 14
      },
      "CopyTags": true
    }
  ]
}
```

### S3 Optimization

**Intelligent Tiering:**
```hcl
resource "aws_s3_bucket_lifecycle_configuration" "main" {
  bucket = aws_s3_bucket.main.id

  rule {
    id     = "intelligent-tiering"
    status = "Enabled"

    transition {
      days          = 0
      storage_class = "INTELLIGENT_TIERING"
    }
  }

  rule {
    id     = "old-versions"
    status = "Enabled"

    noncurrent_version_transition {
      noncurrent_days = 30
      storage_class   = "GLACIER"
    }

    noncurrent_version_expiration {
      noncurrent_days = 365
    }
  }

  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
```

**S3 Savings:**
```
S3 Storage Optimization
────────────────────────────────────────────────────────────
Data Category         Before (Standard)   After (IT/Glacier)   Savings
────────────────────────────────────────────────────────────
Application logs      $2,300              $920                 60%
Backups               $1,100              $220                 80%
Static assets         $800                $640                 20%
────────────────────────────────────────────────────────────
Monthly S3 Savings: $2,420
```

---

## Network Optimization

### NAT Gateway Optimization

**Problem:** NAT Gateway data processing is expensive ($0.045/GB)

**Solutions Implemented:**

1. **VPC Endpoints for AWS Services:**
```hcl
# S3 Gateway Endpoint (Free!)
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.eu-west-1.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id
}

# ECR Interface Endpoints
resource "aws_vpc_endpoint" "ecr_api" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.eu-west-1.ecr.api"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
}

resource "aws_vpc_endpoint" "ecr_dkr" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.eu-west-1.ecr.dkr"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
}
```

2. **Cross-AZ Traffic Reduction:**
```yaml
# Service topology to prefer local endpoints
apiVersion: v1
kind: Service
metadata:
  name: payment-service
  annotations:
    service.kubernetes.io/topology-aware-hints: "auto"
spec:
  selector:
    app: payment-service
  ports:
    - port: 80
      targetPort: 8080
  topologyKeys:
    - "topology.kubernetes.io/zone"
    - "*"
```

**Network Savings:**
```
Network Cost Reduction
────────────────────────────────────────────────────────────
Optimization                    Before      After       Savings
────────────────────────────────────────────────────────────
NAT Gateway data processing     $3,200      $1,800      $1,400
Cross-AZ data transfer          $1,200      $900        $300
VPC endpoints (vs NAT)          $500        $200        $300
────────────────────────────────────────────────────────────
Monthly Network Savings: $2,000
```

---

## Database Optimization

### RDS Right-Sizing

**Analysis:**
```
RDS Instance Optimization
────────────────────────────────────────────────────────────
Database         Current          Peak CPU    Recommended    Savings
────────────────────────────────────────────────────────────
payments-prod    db.r6g.2xlarge   45%         db.r6g.xlarge  $800
orders-prod      db.r6g.xlarge    30%         db.r6g.large   $400
users-prod       db.r6g.xlarge    35%         db.r6g.large   $400
analytics        db.r6g.4xlarge   60%         Keep current   -
────────────────────────────────────────────────────────────
Monthly RDS Savings: $1,600
```

### Read Replica Strategy

```hcl
# Read replica for read-heavy workloads
resource "aws_db_instance" "read_replica" {
  identifier             = "payments-db-replica"
  replicate_source_db    = aws_db_instance.primary.identifier
  instance_class         = "db.r6g.large"  # Smaller than primary
  
  # Don't need Multi-AZ for read replica
  multi_az = false
  
  # Optimize storage
  storage_type = "gp3"
  iops         = 3000
}
```

### ElastiCache Optimization

```
ElastiCache Optimization
────────────────────────────────────────────────────────────
Cluster           Before              After               Savings
────────────────────────────────────────────────────────────
session-cache     3x cache.r6g.large  3x cache.r6g.medium $450
app-cache         2x cache.r6g.xlarge 2x cache.r6g.large  $600
────────────────────────────────────────────────────────────
Monthly Cache Savings: $1,050
```

---

## Monitoring & Governance

### Cost Dashboard

```yaml
# Grafana dashboard for cost monitoring
apiVersion: v1
kind: ConfigMap
metadata:
  name: cost-dashboard
data:
  dashboard.json: |
    {
      "title": "FinOps Dashboard",
      "panels": [
        {
          "title": "Daily AWS Cost",
          "type": "timeseries",
          "datasource": "CloudWatch",
          "targets": [
            {
              "namespace": "AWS/Billing",
              "metricName": "EstimatedCharges",
              "dimensions": {"Currency": "USD"},
              "period": "86400"
            }
          ]
        },
        {
          "title": "Cost by Service",
          "type": "piechart",
          "datasource": "AWS Cost Explorer"
        },
        {
          "title": "Cost Anomaly Detection",
          "type": "stat",
          "datasource": "CloudWatch"
        }
      ]
    }
```

### Budget Alerts

```hcl
resource "aws_budgets_budget" "monthly" {
  name              = "production-monthly-budget"
  budget_type       = "COST"
  limit_amount      = "50000"
  limit_unit        = "USD"
  time_unit         = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_email_addresses = ["platform-team@company.com"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "FORECASTED"
    subscriber_email_addresses = ["platform-team@company.com", "finance@company.com"]
  }
}
```

### Cost Anomaly Detection

```hcl
resource "aws_ce_anomaly_monitor" "service" {
  name              = "service-cost-anomaly"
  monitor_type      = "DIMENSIONAL"
  monitor_dimension = "SERVICE"
}

resource "aws_ce_anomaly_subscription" "alerts" {
  name      = "cost-anomaly-alerts"
  frequency = "IMMEDIATE"

  monitor_arn_list = [aws_ce_anomaly_monitor.service.arn]

  subscriber {
    type    = "EMAIL"
    address = "platform-team@company.com"
  }

  threshold_expression {
    dimension {
      key           = "ANOMALY_TOTAL_IMPACT_ABSOLUTE"
      match_options = ["GREATER_THAN_OR_EQUAL"]
      values        = ["100"]  # Alert if anomaly > $100
    }
  }
}
```

---

## Cost Allocation

### Tagging Strategy

```hcl
# Required tags for all resources
locals {
  required_tags = {
    Environment = var.environment
    Team        = var.team
    CostCenter  = var.cost_center
    Project     = var.project
    ManagedBy   = "terraform"
  }
}

# Tag enforcement policy
resource "aws_organizations_policy" "tagging" {
  name    = "require-cost-allocation-tags"
  type    = "TAG_POLICY"
  content = jsonencode({
    tags = {
      Environment = {
        tag_key = {
          @@assign = "Environment"
        }
        tag_value = {
          @@assign = ["production", "staging", "development"]
        }
        enforced_for = {
          @@assign = ["ec2:instance", "rds:db", "s3:bucket"]
        }
      }
      Team = {
        tag_key = {
          @@assign = "Team"
        }
        enforced_for = {
          @@assign = ["ec2:*", "rds:*", "elasticache:*"]
        }
      }
    }
  })
}
```

### Team Cost Attribution

```
Monthly Cost by Team (December 2024)
────────────────────────────────────────────────────────────
Team              Compute    Database   Storage   Network   Total
────────────────────────────────────────────────────────────
Platform          $8,200     $2,100     $1,800    $1,200    $13,300
Payments          $5,400     $3,200     $900      $600      $10,100
Orders            $4,100     $1,800     $700      $500      $7,100
Users             $3,200     $1,200     $500      $400      $5,300
Analytics         $2,800     $500       $1,100    $400      $4,800
Shared Services   $500       $100       $100      $100      $800
────────────────────────────────────────────────────────────
Total                                                       $42,000
```

### Showback Report

```python
#!/usr/bin/env python3
"""
generate_showback_report.py - Generate monthly cost attribution report
"""

import boto3
from datetime import datetime, timedelta

def generate_team_costs():
    ce = boto3.client('ce')
    
    # Get costs grouped by team tag
    response = ce.get_cost_and_usage(
        TimePeriod={
            'Start': (datetime.now() - timedelta(days=30)).strftime('%Y-%m-%d'),
            'End': datetime.now().strftime('%Y-%m-%d')
        },
        Granularity='MONTHLY',
        Metrics=['BlendedCost'],
        GroupBy=[
            {'Type': 'TAG', 'Key': 'Team'},
            {'Type': 'DIMENSION', 'Key': 'SERVICE'}
        ]
    )
    
    # Process and format results
    team_costs = {}
    for result in response['ResultsByTime']:
        for group in result['Groups']:
            team = group['Keys'][0].replace('Team$', '') or 'Untagged'
            service = group['Keys'][1]
            cost = float(group['Metrics']['BlendedCost']['Amount'])
            
            if team not in team_costs:
                team_costs[team] = {}
            team_costs[team][service] = team_costs[team].get(service, 0) + cost
    
    return team_costs

def send_report(team_costs):
    # Format and send to Slack/Email
    pass

if __name__ == '__main__':
    costs = generate_team_costs()
    send_report(costs)
```

---

## Key Takeaways

### Quick Wins (Immediate Impact)
1. Delete unused resources ($5K+ savings)
2. Enable S3 Intelligent Tiering
3. Add VPC endpoints for AWS services

### Medium-Term (2-4 Weeks)
1. Implement Spot instances for non-critical workloads
2. Right-size all instances based on metrics
3. Set up cost anomaly detection

### Long-Term (Quarterly Review)
1. Evaluate Reserved Instance / Savings Plan commitments
2. Review architecture for cost optimization opportunities
3. Automate cost optimization recommendations

### FinOps Best Practices
1. **Tag everything** - Can't optimize what you can't measure
2. **Review weekly** - Catch anomalies early
3. **Automate** - Use tools like AWS Compute Optimizer
4. **Educate teams** - Everyone should understand cost impact
5. **Set budgets** - Prevent surprises

---

*Last Updated: December 2024*
*Next Cost Review: January 2025*

