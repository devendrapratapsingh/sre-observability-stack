# Prometheus Dashboards

JSON dashboard exports for Prometheus metrics visualization.

## Available Dashboards

| Dashboard | Description | File |
|-----------|-------------|------|
| Kubernetes Cluster | Overall cluster health | `kubernetes-cluster.json` |
| Node Exporter | Host-level metrics | `node-exporter.json` |
| Pod Resources | Container resource usage | `pod-resources.json` |
| API Server | Kubernetes API metrics | `api-server.json` |

## Usage

Import via Grafana UI or use the provisioning system.

### Manual Import
1. Go to Grafana → Dashboards → Import
2. Upload JSON file
3. Select Prometheus data source
4. Click Import

### Automated Provisioning
Place JSON files in `/var/lib/grafana/dashboards/` and they will be auto-loaded.

## Dashboard Guidelines
- Use variables for namespace/pod selection
- Include refresh interval selector
- Add documentation links
- Use consistent color schemes

