# SLO Framework Implementation Guide

> How to define, implement, and track Service Level Objectives (SLOs) for reliable services.

---

## Table of Contents
1. [What are SLOs?](#what-are-slos)
2. [SLO Components](#slo-components)
3. [Defining SLOs](#defining-slos)
4. [Implementation](#implementation)
5. [Error Budget](#error-budget)
6. [Alerting on SLOs](#alerting-on-slos)
7. [Best Practices](#best-practices)

---

## What are SLOs?

### The SRE Pyramid

```
                    ╱╲
                   ╱  ╲
                  ╱SLA ╲       SLA: External commitment to customers
                 ╱──────╲          (contractual, financial penalties)
                ╱  SLO   ╲     SLO: Internal target for reliability
               ╱──────────╲        (what we aim for)
              ╱    SLI     ╲   SLI: Actual measurement of service
             ╱──────────────╲      (data from monitoring)
```

### Why SLOs Matter

1. **Business Alignment:** Connect engineering metrics to user experience
2. **Prioritization:** Know when to focus on reliability vs. features
3. **Alert Reduction:** Only alert when users are actually impacted
4. **Communication:** Common language between teams

---

## SLO Components

### Service Level Indicator (SLI)

The metric that measures service quality from the user's perspective.

**Common SLI Types:**

| Type | Description | Formula |
|------|-------------|---------|
| **Availability** | Service responds successfully | `successful_requests / total_requests` |
| **Latency** | Response time is acceptable | `requests_under_threshold / total_requests` |
| **Throughput** | System processes expected volume | `processed_items / expected_items` |
| **Quality** | Output is correct | `correct_outputs / total_outputs` |

### Service Level Objective (SLO)

The target value for the SLI over a specific time window.

**Example:**
- SLI: Availability = `successful_requests / total_requests`
- SLO: Availability >= 99.9% over 30 days

### Error Budget

The acceptable amount of unreliability.

**Calculation:**
```
Error Budget = 100% - SLO Target
             = 100% - 99.9%
             = 0.1%

Over 30 days:
Error Budget (minutes) = 30 days × 24 hours × 60 min × 0.001
                       = 43.2 minutes of allowed downtime
```

---

## Defining SLOs

### Step 1: Identify Critical User Journeys

```
User Journey: Complete a Purchase
├── 1. View product catalog (search-api)
├── 2. Add items to cart (cart-service)
├── 3. Enter shipping info (users-api)
├── 4. Process payment (payment-api) ← Most critical
└── 5. Receive confirmation (notifications)
```

### Step 2: Choose SLI Type

| Service | User Expectation | SLI Type |
|---------|-----------------|----------|
| payment-api | Payments succeed | Availability |
| search-api | Results return quickly | Latency |
| batch-processor | All jobs complete | Throughput |
| ml-inference | Predictions are accurate | Quality |

### Step 3: Define Measurement

```yaml
# SLI Definition for Payment API
sli:
  name: payment-api-availability
  type: availability
  
  good_events:
    query: |
      sum(rate(http_requests_total{
        service="payment-api",
        code=~"2.."
      }[5m]))
  
  total_events:
    query: |
      sum(rate(http_requests_total{
        service="payment-api"
      }[5m]))
  
  # Exclude planned maintenance
  exclusions:
    - maintenance_window: true
```

### Step 4: Set Objective

| Service Criticality | Recommended SLO |
|--------------------|-----------------|
| Revenue-critical | 99.9% - 99.99% |
| Core features | 99.5% - 99.9% |
| Supporting features | 99% - 99.5% |
| Nice-to-have | 95% - 99% |

---

## Implementation

### Recording Rules

```yaml
# prometheus/rules/slo-rules.yaml
groups:
  - name: slo-payment-api
    rules:
      # Calculate SLI (availability ratio)
      - record: slo:sli_ratio:payment_api_availability
        expr: |
          sum(rate(http_requests_total{service="payment-api",code=~"2.."}[5m]))
          /
          sum(rate(http_requests_total{service="payment-api"}[5m]))
      
      # Error ratio (inverse of SLI)
      - record: slo:error_ratio:payment_api_availability
        expr: |
          1 - slo:sli_ratio:payment_api_availability
      
      # Error budget remaining (as percentage)
      - record: slo:error_budget_remaining:payment_api_availability
        expr: |
          1 - (
            (1 - avg_over_time(slo:sli_ratio:payment_api_availability[30d]))
            /
            (1 - 0.999)  # SLO target: 99.9%
          )
      
      # Burn rate (how fast we're consuming budget)
      - record: slo:error_budget_burn_rate:payment_api_availability:1h
        expr: |
          (
            1 - avg_over_time(slo:sli_ratio:payment_api_availability[1h])
          )
          /
          (1 - 0.999)
      
      - record: slo:error_budget_burn_rate:payment_api_availability:6h
        expr: |
          (
            1 - avg_over_time(slo:sli_ratio:payment_api_availability[6h])
          )
          /
          (1 - 0.999)
```

### Latency SLI Example

```yaml
groups:
  - name: slo-search-api-latency
    rules:
      # Latency SLI: requests under 200ms
      - record: slo:sli_ratio:search_api_latency
        expr: |
          sum(rate(http_request_duration_seconds_bucket{
            service="search-api",
            le="0.2"
          }[5m]))
          /
          sum(rate(http_request_duration_seconds_count{
            service="search-api"
          }[5m]))
      
      # Multiple latency thresholds
      - record: slo:latency_percentile:search_api:p50
        expr: |
          histogram_quantile(0.50,
            sum(rate(http_request_duration_seconds_bucket{
              service="search-api"
            }[5m])) by (le)
          )
      
      - record: slo:latency_percentile:search_api:p95
        expr: |
          histogram_quantile(0.95,
            sum(rate(http_request_duration_seconds_bucket{
              service="search-api"
            }[5m])) by (le)
          )
      
      - record: slo:latency_percentile:search_api:p99
        expr: |
          histogram_quantile(0.99,
            sum(rate(http_request_duration_seconds_bucket{
              service="search-api"
            }[5m])) by (le)
          )
```

---

## Error Budget

### Error Budget Policy

```yaml
# Error Budget Thresholds and Actions
error_budget_policy:
  service: payment-api
  slo: 99.9%
  window: 30d
  
  thresholds:
    # Budget >= 75%: Normal operations
    - range: [75, 100]
      status: healthy
      actions:
        - Continue feature development
        - Normal deployment cadence
    
    # Budget 50-75%: Caution
    - range: [50, 75]
      status: warning
      actions:
        - Review recent changes
        - Increase monitoring
        - Consider slowing deployments
    
    # Budget 25-50%: At risk
    - range: [25, 50]
      status: at_risk
      actions:
        - Halt non-critical deployments
        - Focus on reliability improvements
        - Daily error budget reviews
    
    # Budget < 25%: Critical
    - range: [0, 25]
      status: critical
      actions:
        - Freeze all deployments
        - All-hands on reliability
        - Executive escalation
    
    # Budget exhausted
    - range: [-100, 0]
      status: exhausted
      actions:
        - Complete feature freeze
        - Mandatory reliability sprint
        - Post-incident review required
```

### Error Budget Tracking Dashboard

```
┌─────────────────────────────────────────────────────────────────────────┐
│                    ERROR BUDGET TRACKER - payment-api                    │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                          │
│  SLO Target: 99.9%              Window: 30 days                         │
│  Current: 99.94%                Status: ✅ Healthy                       │
│                                                                          │
│  Error Budget:                                                           │
│  ├── Total Budget: 43.2 minutes                                         │
│  ├── Consumed: 12.8 minutes (29.6%)                                     │
│  └── Remaining: 30.4 minutes (70.4%)                                    │
│                                                                          │
│  Budget Consumption Over Time:                                           │
│  100% ┤                                                                  │
│   75% ┤────────────────────────────────────────                         │
│   50% ┤                                         ╲                        │
│   25% ┤                                          ╲───────────           │
│    0% ┼────────────────────────────────────────────────────────         │
│       Day 1         Day 15        Day 22        Today                   │
│                                                                          │
│  Recent Incidents Consuming Budget:                                      │
│  ├── Dec 14: Database failover (8.2 min)                                │
│  ├── Dec 10: Deployment rollback (3.1 min)                              │
│  └── Dec 03: Network blip (1.5 min)                                     │
│                                                                          │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Alerting on SLOs

### Multi-Window, Multi-Burn-Rate Alerts

Instead of alerting on raw metrics, alert when error budget burn rate is too high.

```yaml
# Alert Strategy Matrix
# 
# | Severity | Long Window | Short Window | Budget Consumed |
# |----------|-------------|--------------|-----------------|
# | Critical | 1 hour      | 5 min        | 2% in 1 hour    |
# | Warning  | 6 hours     | 30 min       | 5% in 6 hours   |
# | Ticket   | 3 days      | 6 hours      | 10% in 3 days   |

groups:
  - name: slo-alerts-payment-api
    rules:
      # CRITICAL: Fast burn - 2% budget in 1 hour
      # Burn rate of 14.4x means we'd exhaust 30-day budget in 50 hours
      - alert: PaymentAPIHighErrorBurnRate
        expr: |
          slo:error_budget_burn_rate:payment_api_availability:1h > 14.4
          and
          slo:error_budget_burn_rate:payment_api_availability:5m > 14.4
        for: 2m
        labels:
          severity: critical
          service: payment-api
          slo: availability
        annotations:
          summary: "Payment API burning error budget too fast"
          description: |
            Payment API is consuming error budget at {{ $value | printf "%.1f" }}x 
            the sustainable rate. At this rate, the 30-day error budget will be 
            exhausted in {{ printf "%.1f" (div 720 $value) }} hours.
          runbook_url: "https://runbooks.company.com/payment-api-availability"
          dashboard_url: "https://grafana.company.com/d/slo-payment-api"
      
      # WARNING: Medium burn - 5% budget in 6 hours
      - alert: PaymentAPIElevatedErrorBurnRate
        expr: |
          slo:error_budget_burn_rate:payment_api_availability:6h > 6
          and
          slo:error_budget_burn_rate:payment_api_availability:30m > 6
        for: 5m
        labels:
          severity: warning
          service: payment-api
          slo: availability
        annotations:
          summary: "Payment API elevated error burn rate"
          description: |
            Payment API error burn rate is {{ $value | printf "%.1f" }}x sustainable.
            Error budget remaining: {{ with query "slo:error_budget_remaining:payment_api_availability" }}
            {{ . | first | value | printf "%.1f" }}%{{ end }}
      
      # TICKET: Slow burn - detectable degradation
      - alert: PaymentAPISlowErrorBurnRate
        expr: |
          slo:error_budget_burn_rate:payment_api_availability:3d > 1
          and
          slo:error_budget_remaining:payment_api_availability < 0.5
        for: 1h
        labels:
          severity: ticket
          service: payment-api
          slo: availability
        annotations:
          summary: "Payment API slow error budget burn"
          description: |
            Payment API has consumed more than 50% of error budget with 
            ongoing reliability issues. Investigation needed.
```

### Alert Routing by Severity

```yaml
# alertmanager/config.yaml
route:
  receiver: 'default'
  group_by: ['alertname', 'service', 'slo']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  
  routes:
    # Critical SLO alerts - page immediately
    - match:
        severity: critical
        slo: availability
      receiver: 'pagerduty-critical'
      group_wait: 0s
      repeat_interval: 5m
    
    # Warning SLO alerts - Slack
    - match:
        severity: warning
        slo: availability
      receiver: 'slack-slo-warnings'
      repeat_interval: 1h
    
    # Ticket severity - JIRA
    - match:
        severity: ticket
      receiver: 'jira-tickets'
      repeat_interval: 24h

receivers:
  - name: 'pagerduty-critical'
    pagerduty_configs:
      - service_key: '<pagerduty-key>'
        severity: critical
        description: '{{ .CommonAnnotations.summary }}'
        details:
          service: '{{ .CommonLabels.service }}'
          slo: '{{ .CommonLabels.slo }}'
          runbook: '{{ .CommonAnnotations.runbook_url }}'
  
  - name: 'slack-slo-warnings'
    slack_configs:
      - api_url: '<slack-webhook>'
        channel: '#slo-alerts'
        title: '{{ .CommonAnnotations.summary }}'
        text: '{{ .CommonAnnotations.description }}'
        actions:
          - type: button
            text: 'Dashboard'
            url: '{{ .CommonAnnotations.dashboard_url }}'
          - type: button
            text: 'Runbook'
            url: '{{ .CommonAnnotations.runbook_url }}'
```

---

## Best Practices

### 1. Start Simple

```yaml
# Good: Start with 2-3 SLOs for your most critical services
initial_slos:
  - service: payment-api
    sli: availability
    target: 99.9%
  - service: api-gateway
    sli: latency_p99
    target: 500ms
```

### 2. Measure from User's Perspective

```yaml
# Bad: Internal metric
- record: slo:sli:cpu_utilization
  expr: avg(cpu_usage)  # ❌ Users don't care about CPU

# Good: User-facing metric
- record: slo:sli:checkout_success
  expr: |
    sum(rate(checkout_completed_total[5m]))
    /
    sum(rate(checkout_started_total[5m]))  # ✅ User experience
```

### 3. Exclude Planned Maintenance

```yaml
# Use recording rule to filter maintenance windows
- record: slo:sli:adjusted
  expr: |
    slo:sli:raw unless on() maintenance_mode == 1
```

### 4. Review SLOs Quarterly

```markdown
## SLO Review Checklist

- [ ] Are SLOs still aligned with user expectations?
- [ ] Is the target appropriate? (Too easy? Too hard?)
- [ ] Are we measuring the right thing?
- [ ] Do alerts fire at the right times?
- [ ] Is the error budget policy being followed?
```

### 5. Document Everything

```yaml
# Each SLO should have documentation
slo:
  name: payment-api-availability
  owner: payments-team
  
  documentation:
    description: "Measures successful payment processing"
    user_impact: "Users cannot complete purchases"
    
    dependencies:
      - database: payments-db
      - service: fraud-detection
      - external: stripe-api
    
    escalation:
      primary: payments-oncall
      secondary: platform-oncall
    
    runbook: https://runbooks.company.com/payment-api
    dashboard: https://grafana.company.com/d/payment-api-slo
```

---

## SLO Maturity Model

### Level 1: Basic
- [ ] SLIs defined for critical services
- [ ] Basic availability SLOs
- [ ] Manual error budget tracking

### Level 2: Intermediate
- [ ] Recording rules for all SLIs
- [ ] Burn rate alerting implemented
- [ ] Error budget dashboards
- [ ] Quarterly SLO reviews

### Level 3: Advanced
- [ ] Multi-window alerting
- [ ] Automated error budget policies
- [ ] SLO-based deployment gates
- [ ] Business stakeholder alignment

### Level 4: Expert
- [ ] Predictive error budget consumption
- [ ] Automated remediation triggers
- [ ] Cross-service SLO composition
- [ ] Customer-facing SLA backed by SLOs

---

*Last Updated: December 2024*

