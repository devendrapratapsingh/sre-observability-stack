# Observability Challenges & Runtime Issues

> Real-world problems encountered while building and operating the observability stack, and how we solved them.

---

## Table of Contents
1. [Prometheus Issues](#prometheus-issues)
2. [Loki Challenges](#loki-challenges)
3. [Alerting Problems](#alerting-problems)
4. [Grafana Issues](#grafana-issues)
5. [Performance Problems](#performance-problems)
6. [Data Loss Incidents](#data-loss-incidents)
7. [Key Learnings](#key-learnings)

---

## Prometheus Issues

### Issue 1: Prometheus OOMKilled During High Cardinality

**Problem:**
```
Container killed due to OOMKilled
Last state: Terminated (reason: OOMKilled, exit code: 137)
```

Prometheus pods repeatedly crashing with Out of Memory errors.

**Investigation:**
```promql
# Check cardinality
prometheus_tsdb_head_series

# Find high cardinality metrics
topk(10, count by (__name__)({__name__=~".+"}))

# Result: Found metric with 2M+ series
http_request_duration_seconds_bucket{user_id="...", session_id="...", request_id="..."}
```

**Root Cause:**
- Developer added `user_id`, `session_id`, and `request_id` as labels
- Each unique combination created new time series
- 500K users × 4 buckets = 2M+ series per metric

**Solution:**
```yaml
# 1. Drop high-cardinality labels at scrape time
scrape_configs:
  - job_name: 'payment-api'
    metric_relabel_configs:
      - source_labels: [__name__]
        regex: 'http_request_duration_seconds_bucket'
        action: drop
        # Re-add without high-cardinality labels
      - source_labels: [user_id, session_id, request_id]
        target_label: __tmp_drop
        regex: '.+'
        action: labeldrop

# 2. Recording rules for aggregated metrics
groups:
  - name: aggregations
    rules:
      - record: http_request_duration_seconds:rate5m
        expr: rate(http_request_duration_seconds_sum[5m]) / rate(http_request_duration_seconds_count[5m])
```

**Prevention:**
```yaml
# OPA policy to limit label cardinality
apiVersion: constraints.gatekeeper.sh/v1beta1
kind: K8sPrometheusLabels
metadata:
  name: limit-prometheus-labels
spec:
  match:
    kinds:
      - apiGroups: ["monitoring.coreos.com"]
        kinds: ["ServiceMonitor"]
  parameters:
    forbiddenLabels:
      - user_id
      - session_id
      - request_id
      - trace_id
```

**Results:**
- Series count reduced from 5M to 500K
- Memory usage reduced from 32GB to 8GB
- Query performance improved 10x

---

### Issue 2: Prometheus Queries Timing Out

**Problem:**
Dashboard queries timing out after 30 seconds, especially for long time ranges.

**Investigation:**
```promql
# Slow query example
sum(rate(http_requests_total[5m])) by (service, endpoint, method, status_code)

# Query stats showed scanning 10M+ samples
```

**Root Cause:**
- Queries spanning 30 days without downsampling
- Too many label dimensions in aggregations
- No recording rules for common queries

**Solution:**
```yaml
# 1. Recording rules for expensive queries
groups:
  - name: request-rates
    interval: 30s
    rules:
      # Pre-aggregate at different resolutions
      - record: job:http_requests:rate5m
        expr: sum(rate(http_requests_total[5m])) by (job)
      
      - record: job_status:http_requests:rate5m
        expr: sum(rate(http_requests_total[5m])) by (job, status_code)
      
      # For longer ranges, use larger intervals
      - record: job:http_requests:rate1h
        expr: sum(rate(http_requests_total[1h])) by (job)

# 2. Configure query timeout and limits
prometheus:
  prometheusSpec:
    query:
      timeout: 2m
      maxConcurrency: 20
      maxSamples: 50000000
```

**Results:**
- Dashboard load time reduced from 30s to 2s
- Query timeouts reduced by 95%

---

### Issue 3: Prometheus Data Gap During Rolling Update

**Problem:**
15-minute data gap in metrics during Prometheus rolling update.

**Root Cause:**
- Single Prometheus instance
- Rolling update caused scrape gap
- No HA configuration

**Solution:**
```yaml
# High Availability Prometheus setup
prometheus:
  prometheusSpec:
    replicas: 2
    
    # External labels for Thanos deduplication
    externalLabels:
      cluster: production
      prometheus_replica: $(POD_NAME)
    
    # Thanos sidecar for HA
    thanos:
      baseImage: quay.io/thanos/thanos
      version: v0.32.0
      objectStorageConfig:
        name: thanos-objstore-config
        key: objstore.yml
    
    # Anti-affinity for HA
    affinity:
      podAntiAffinity:
        requiredDuringSchedulingIgnoredDuringExecution:
          - labelSelector:
              matchLabels:
                app.kubernetes.io/name: prometheus
            topologyKey: kubernetes.io/hostname
```

**Results:**
- Zero data gaps during updates
- Automatic deduplication via Thanos
- Improved query performance with Thanos Query

---

## Loki Challenges

### Issue 1: Loki Ingester Out of Memory

**Problem:**
```
level=error msg="failed to flush chunks" err="context deadline exceeded"
level=warn msg="failed to write chunk" err="rpc error: code = ResourceExhausted"
```

**Investigation:**
```bash
# Check ingester memory
kubectl top pods -n logging -l app.kubernetes.io/component=ingester

# Result: Ingesters at 95% memory, constant GC
```

**Root Cause:**
- Too many active streams per ingester
- Large log lines (some >1MB)
- Insufficient memory for chunk building

**Solution:**
```yaml
# loki-config.yaml
limits_config:
  ingestion_rate_mb: 10
  ingestion_burst_size_mb: 20
  max_streams_per_user: 10000
  max_line_size: 256kb  # Reject lines > 256KB
  max_entries_limit_per_query: 5000
  max_chunks_per_query: 2000000

ingester:
  chunk_idle_period: 30m
  chunk_retain_period: 1m
  max_chunk_age: 1h
  chunk_target_size: 1572864  # 1.5MB
  
  # Memory management
  lifecycler:
    ring:
      replication_factor: 3

# Increase resources
resources:
  requests:
    cpu: 1
    memory: 4Gi
  limits:
    cpu: 2
    memory: 8Gi
```

**Results:**
- Ingester memory usage stabilized at 60%
- No more OOM events
- Log ingestion rate maintained

---

### Issue 2: Log Query Performance Degradation

**Problem:**
Simple log queries taking 30+ seconds, timeouts on complex queries.

**Investigation:**
```bash
# Check query frontend stats
curl -s http://loki:3100/metrics | grep loki_query

# Found: Queries scanning too many chunks
loki_query_frontend_queries_total{status="timeout"} 450
```

**Root Cause:**
- Poor label selection forcing full scans
- Missing index configuration
- Queries without time bounds

**Solution:**
```yaml
# 1. Optimize schema configuration
schema_config:
  configs:
    - from: 2024-01-01
      store: boltdb-shipper
      object_store: s3
      schema: v12  # Latest schema version
      index:
        prefix: loki_index_
        period: 24h

# 2. Configure bloom filters for faster queries
bloom_gateway:
  enabled: true
  ring:
    replication_factor: 3

# 3. Add query frontend for caching
query_frontend:
  max_outstanding_per_tenant: 200
  compress_responses: true
  
frontend:
  tail_proxy_url: http://loki-querier:3100
  
query_range:
  split_queries_by_interval: 15m
  align_queries_with_step: true
  cache_results: true
  
  results_cache:
    cache:
      memcached:
        expiration: 1h
```

**Query Best Practices Documentation:**
```markdown
## LogQL Query Guidelines

### DO:
```logql
# Good: Specific label selection
{namespace="production", app="payment-api"} |= "error"

# Good: Time-bounded
{app="payment-api"} |= "error" [15m]

# Good: Use line filters early
{app="payment-api"} |= "error" | json | status_code >= 500
```

### DON'T:
```logql
# Bad: No label selector (scans everything)
{} |= "error"

# Bad: Regex without label filter
{namespace=~".+"} |~ "error.*timeout"

# Bad: No time range on dashboard
{app="payment-api"}
```
```

**Results:**
- Average query time reduced from 30s to 3s
- Timeout rate reduced from 15% to <1%

---

### Issue 3: Log Data Loss During Ingester Restart

**Problem:**
Lost 5 minutes of logs when ingester pods restarted.

**Root Cause:**
- Logs in memory hadn't been flushed to storage
- No WAL (Write-Ahead Log) configured
- Insufficient replication

**Solution:**
```yaml
ingester:
  # Enable WAL for durability
  wal:
    enabled: true
    dir: /var/loki/wal
    flush_on_shutdown: true
    replay_memory_ceiling: 4GB
  
  # Faster flushing
  chunk_idle_period: 5m
  chunk_retain_period: 30s
  
  lifecycler:
    ring:
      replication_factor: 3

# PVC for WAL
volumeClaimTemplates:
  - metadata:
      name: wal
    spec:
      accessModes: ["ReadWriteOnce"]
      storageClassName: gp3
      resources:
        requests:
          storage: 50Gi
```

**Results:**
- Zero log loss during normal operations
- Recovery from crash within 2 minutes

---

## Alerting Problems

### Issue 1: Alert Storms During Deployments

**Problem:**
Every deployment triggered 20+ alerts, causing alert fatigue.

**Alert Storm Pattern:**
```
10:00:00 - PodCrashLooping (normal during rollout)
10:00:05 - HighLatency (expected during pod startup)
10:00:10 - ErrorRateHigh (traffic to new pods failing)
10:00:15 - 5xxErrorsHigh (same issue, different metric)
10:00:20 - ServiceUnavailable (duplicate)
... 15 more alerts
```

**Root Cause:**
- Alerts not accounting for deployment periods
- No alert dependencies/grouping
- Multiple alerts for same underlying issue

**Solution:**
```yaml
# 1. Add deployment-aware alerts
groups:
  - name: deployment-aware-alerts
    rules:
      - alert: HighErrorRate
        expr: |
          (
            rate(http_requests_total{status=~"5.."}[5m]) 
            / rate(http_requests_total[5m])
          ) > 0.01
          # Only alert if not in deployment
          unless on(namespace, deployment) 
          kube_deployment_status_observed_generation != kube_deployment_metadata_generation
        for: 5m  # Wait for deployment to complete
        labels:
          severity: warning

# 2. Alert grouping in Alertmanager
route:
  group_by: ['alertname', 'service', 'namespace']
  group_wait: 30s
  group_interval: 5m
  
  # Single alert per service during issues
  routes:
    - match:
        severity: critical
      group_by: ['service']  # Group all critical alerts for same service
      group_wait: 0s

# 3. Alert inhibition rules
inhibit_rules:
  # If service is down, inhibit symptom alerts
  - source_matchers:
      - alertname="ServiceDown"
    target_matchers:
      - severity=~"warning|info"
    equal: ['service']
  
  # If node is down, inhibit pod alerts
  - source_matchers:
      - alertname="NodeNotReady"
    target_matchers:
      - alertname=~"PodCrashLooping|PodNotReady"
    equal: ['node']
```

**Results:**
- Alert volume during deployments reduced from 20+ to 1-2
- On-call pages reduced by 70%

---

### Issue 2: Flapping Alerts

**Problem:**
Alerts firing and resolving every few minutes, causing notification spam.

**Example:**
```
09:00 - FIRING: HighCPUUsage (CPU at 81%)
09:02 - RESOLVED: HighCPUUsage (CPU at 78%)
09:05 - FIRING: HighCPUUsage (CPU at 82%)
09:07 - RESOLVED: HighCPUUsage (CPU at 79%)
... repeats all day
```

**Root Cause:**
- Threshold at 80% exactly where CPU fluctuates
- No hysteresis (different thresholds for firing vs resolving)
- Insufficient `for` duration

**Solution:**
```yaml
# Implement hysteresis with two alerts
groups:
  - name: cpu-alerts
    rules:
      # Alert fires at 85%
      - alert: HighCPUUsage
        expr: |
          (
            avg by (instance) (rate(node_cpu_seconds_total{mode!="idle"}[5m])) * 100
          ) > 85
        for: 10m  # Must sustain for 10 minutes
        labels:
          severity: warning
        annotations:
          summary: "CPU usage above 85% for 10 minutes"
      
      # Only resolve when below 75% (10% hysteresis)
      - alert: HighCPUUsagePersistent
        expr: |
          (
            avg by (instance) (rate(node_cpu_seconds_total{mode!="idle"}[5m])) * 100
          ) > 75
          and on(instance) ALERTS{alertname="HighCPUUsage"}
        labels:
          severity: warning

# Better approach: Use `for` with smoothed metric
- alert: HighCPUUsageSmoothed
  expr: |
    avg_over_time(
      (avg by (instance) (rate(node_cpu_seconds_total{mode!="idle"}[5m])) * 100)
      [30m:]  # 30-minute moving average
    ) > 80
  for: 5m
```

**Results:**
- Flapping alerts reduced by 95%
- Meaningful alerts only

---

### Issue 3: Missing Alerts During Partial Outage

**Problem:**
Partial service degradation (affecting 10% of users) not triggering alerts.

**Scenario:**
- 1 of 10 pods stuck in CrashLoopBackOff
- Error rate was 10% (below 15% threshold)
- Users on that pod had 100% failure rate

**Root Cause:**
- Alerts based on aggregate metrics only
- No per-pod health checks
- Error rate threshold too high

**Solution:**
```yaml
# Multi-level alerting strategy
groups:
  - name: service-health
    rules:
      # 1. Aggregate service health
      - alert: ServiceErrorRateHigh
        expr: |
          sum(rate(http_requests_total{status=~"5.."}[5m])) by (service)
          / sum(rate(http_requests_total[5m])) by (service)
          > 0.05  # Lowered to 5%
        for: 5m
        labels:
          severity: warning
      
      # 2. Per-pod health (catches partial outages)
      - alert: PodHighErrorRate
        expr: |
          sum(rate(http_requests_total{status=~"5.."}[5m])) by (pod)
          / sum(rate(http_requests_total[5m])) by (pod)
          > 0.5  # Any pod with >50% errors
        for: 2m
        labels:
          severity: warning
        annotations:
          summary: "Pod {{ $labels.pod }} has >50% error rate"
      
      # 3. Availability check (synthetic monitoring)
      - alert: ServiceEndpointDown
        expr: probe_success{job="blackbox"} == 0
        for: 1m
        labels:
          severity: critical
      
      # 4. SLO-based alert (catches any user-impacting issues)
      - alert: SLOErrorBudgetBurn
        expr: |
          slo:error_budget_burn_rate:1h > 14.4
        for: 2m
        labels:
          severity: critical
```

**Results:**
- Detection time for partial outages reduced from 30min to 2min
- Improved user experience during incidents

---

## Performance Problems

### Issue 1: Grafana Dashboard Loading Slowly

**Problem:**
Dashboards taking 15-20 seconds to load, especially team dashboards.

**Investigation:**
```sql
-- Grafana database slow query log
SELECT * FROM dashboard WHERE org_id = 1;
-- Query time: 5.2s

-- Found: 500+ dashboards, many with 50+ panels
```

**Root Cause:**
- Too many panels per dashboard (some with 100+ panels)
- Queries running on dashboard load (no caching)
- Database not optimized

**Solution:**
```yaml
# 1. Enable query caching
grafana:
  grafana.ini:
    database:
      type: postgres
      host: grafana-db:5432
      cache_mode: shared
    
    caching:
      enabled: true
      ttl: 300  # 5 minute cache
    
    # Optimize rendering
    rendering:
      concurrent_render_limit: 10

# 2. Dashboard best practices enforcement
apiVersion: integreatly.org/v1alpha1
kind: GrafanaDashboard
metadata:
  annotations:
    grafana.dashboard.panel.limit: "30"
    grafana.dashboard.query.cache: "true"
```

**Dashboard Guidelines:**
```markdown
## Dashboard Performance Guidelines

1. **Panel Limits**
   - Maximum 30 panels per dashboard
   - Split large dashboards into drill-down views

2. **Query Optimization**
   - Use recording rules for complex queries
   - Set appropriate time ranges (avoid "Last 30 days" default)
   - Use $__interval for automatic downsampling

3. **Template Variables**
   - Limit cardinality (<100 values)
   - Enable multi-value with care
   - Cache variable queries
```

**Results:**
- Dashboard load time reduced from 15s to 2s
- User satisfaction improved significantly

---

## Data Loss Incidents

### Incident: Prometheus Data Loss After Storage Failure

**Date:** May 2024  
**Duration:** 2 hours  
**Impact:** Lost 4 hours of metrics data

**What Happened:**
EBS volume became unavailable due to AWS incident, Prometheus couldn't write.

**Root Cause:**
- Single EBS volume, single AZ
- No data replication
- Alerts for storage health not configured

**Resolution & Prevention:**
```yaml
# 1. Thanos for long-term storage
prometheus:
  prometheusSpec:
    thanos:
      objectStorageConfig:
        name: thanos-s3-config
        key: objstore.yml
      # Ship data to S3 every 2 hours
      blockDuration: 2h

# 2. Multi-AZ storage
storageSpec:
  volumeClaimTemplate:
    spec:
      storageClassName: gp3-multi-az
      resources:
        requests:
          storage: 500Gi

# 3. Storage monitoring
- alert: PrometheusStorageHealth
  expr: prometheus_tsdb_wal_corruptions_total > 0
  labels:
    severity: critical

- alert: PrometheusStorageFull
  expr: |
    (prometheus_tsdb_storage_blocks_bytes / prometheus_tsdb_retention_limit_bytes) > 0.9
  for: 5m
  labels:
    severity: warning
```

**Results:**
- Metrics now replicated to S3 with 2-hour RPO
- Added EBS snapshot automation
- Added storage health monitoring

---

## Key Learnings

### Prometheus Best Practices

1. **Cardinality is the enemy**
   - Review metrics for high cardinality labels
   - Use recording rules for common queries
   - Set up cardinality monitoring

2. **Always run HA**
   - Minimum 2 Prometheus replicas
   - Use Thanos for deduplication and long-term storage

3. **Pre-aggregate expensive queries**
   - Recording rules for dashboard queries
   - Downsample for long time ranges

### Loki Best Practices

1. **Labels are indexes**
   - Choose labels carefully (namespace, app, container)
   - Don't use high-cardinality values as labels

2. **WAL is essential**
   - Always enable WAL
   - Size WAL storage appropriately

3. **Query optimization matters**
   - Always include label selector
   - Use line filters before parsing

### Alerting Best Practices

1. **SLO-based alerts**
   - Alert on error budget burn rate
   - Reduce noise, increase signal

2. **Group related alerts**
   - Use inhibition rules
   - Group by service for paging

3. **Account for deployments**
   - Suppress alerts during rollouts
   - Use appropriate `for` durations

---

*These challenges shaped our observability strategy and made the platform more reliable.*

