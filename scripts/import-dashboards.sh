#!/bin/bash
# Import Grafana Dashboards Script
# Imports all JSON dashboards to Grafana via API

set -euo pipefail

GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"
GRAFANA_USER="${GRAFANA_USER:-admin}"
GRAFANA_PASSWORD="${GRAFANA_PASSWORD:-admin}"
DASHBOARD_DIR="${1:-./grafana/dashboards}"

GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Check Grafana connectivity
log_info "Checking Grafana connectivity..."
if ! curl -s -u "$GRAFANA_USER:$GRAFANA_PASSWORD" "$GRAFANA_URL/api/health" | grep -q "ok"; then
    log_error "Cannot connect to Grafana at $GRAFANA_URL"
    exit 1
fi
log_info "Grafana is reachable"

# Import dashboards
log_info "Importing dashboards from $DASHBOARD_DIR..."

for file in "$DASHBOARD_DIR"/*.json; do
    if [[ -f "$file" ]]; then
        DASHBOARD_NAME=$(basename "$file" .json)
        log_info "Importing: $DASHBOARD_NAME"

        # Wrap dashboard in import format
        PAYLOAD=$(jq '{dashboard: ., overwrite: true, folderId: 0}' "$file")

        RESPONSE=$(curl -s -X POST \
            -H "Content-Type: application/json" \
            -u "$GRAFANA_USER:$GRAFANA_PASSWORD" \
            -d "$PAYLOAD" \
            "$GRAFANA_URL/api/dashboards/db")

        if echo "$RESPONSE" | grep -q '"status":"success"'; then
            log_info "  ✓ Imported successfully"
        else
            log_error "  ✗ Failed to import: $RESPONSE"
        fi
    fi
done

log_info "Dashboard import complete"

