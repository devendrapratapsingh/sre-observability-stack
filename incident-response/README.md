# Incident Response Runbooks

This directory contains runbooks for common incident scenarios.

## Quick Reference

| Runbook | Scenario | Severity |
|---------|----------|----------|
| [High Error Rate](./high-error-rate.md) | Service returning 5xx errors | SEV2 |
| [High Latency](./high-latency.md) | Response times degraded | SEV2-3 |
| [Pod Crash Loop](./pod-crash-loop.md) | Pods restarting repeatedly | SEV2-3 |
| [Node Not Ready](./node-not-ready.md) | Kubernetes node issues | SEV2 |
| [Database Connection](./database-connection.md) | DB connectivity problems | SEV1-2 |
| [Certificate Expiry](./certificate-expiry.md) | TLS cert issues | SEV1-2 |
| [Disk Full](./disk-full.md) | Storage exhaustion | SEV2 |
| [Memory Exhaustion](./memory-exhaustion.md) | OOM issues | SEV2 |

## Runbook Template

Each runbook follows this structure:

1. **Overview** - What the issue is
2. **Symptoms** - How to identify
3. **Impact** - Who/what is affected
4. **Diagnosis** - Steps to investigate
5. **Resolution** - How to fix
6. **Prevention** - How to avoid in future

## Example: High Error Rate

### Overview
Service is returning HTTP 5xx errors above threshold.

### Symptoms
- Alert: `ServiceHighErrorRate`
- Error rate > 5% for 5 minutes
- Users reporting failures

### Diagnosis Steps

```bash
# 1. Check pod status
kubectl get pods -n <namespace> -l app=<service>

# 2. Check recent logs
kubectl logs -n <namespace> -l app=<service> --tail=100 --since=10m

# 3. Check recent deployments
kubectl rollout history deployment/<service> -n <namespace>

# 4. Check resource usage
kubectl top pods -n <namespace> -l app=<service>

# 5. Check dependencies
kubectl logs -n <namespace> -l app=<service> | grep -i "connection\|timeout\|error"
```

### Resolution

**If caused by bad deployment:**
```bash
kubectl rollout undo deployment/<service> -n <namespace>
```

**If caused by resource exhaustion:**
```bash
kubectl scale deployment/<service> --replicas=<N> -n <namespace>
```

**If caused by dependency failure:**
- Check dependency service status
- Check database connectivity
- Check external API status

### Escalation
- If not resolved in 15 minutes: Page secondary on-call
- If data loss suspected: Page database team
- If security related: Page security team

---

## Creating New Runbooks

1. Copy the template from `_template.md`
2. Fill in all sections
3. Test the commands
4. Get peer review
5. Add to this index

