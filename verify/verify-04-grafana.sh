#!/usr/bin/env bash
# verify-04-grafana.sh - checks Module 04 (Grafana). Needs the admin password (GF_ADMIN_PW, or it asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 04 checks (Grafana)"

check_var GRAFANA_PORT "step 1"; GRAFANA_PORT="${GRAFANA_PORT:-3000}"
if dpkg -s grafana >/dev/null 2>&1; then pass "grafana $(dpkg-query -W -f='${Version}' grafana) installed"; else bad "grafana is not installed" "step 2"; fi
check_hold grafana
check_file /etc/grafana/admin-password "640 root:grafana" "step 3"
if systemctl cat grafana-server 2>/dev/null | grep -q "GF_SERVER_HTTP_PORT=${GRAFANA_PORT}"; then pass "drop-in sets port ${GRAFANA_PORT}"; else bad "drop-in missing or wrong port" "step 4"; fi
check_file /etc/grafana/provisioning/datasources/prometheus.yaml "640 root:grafana" "step 5"
check_service grafana-server "step 6"
check_local_port "$GRAFANA_PORT"
check_http "health" "http://localhost:${GRAFANA_PORT}/api/health" 200
check_http "API without login" "http://localhost:${GRAFANA_PORT}/api/datasources" 401
code="$(grafana_curl /api/user -o /dev/null -w '%{http_code}')"
if [ "$code" = 200 ]; then
  pass "admin can sign in"
  h="$(grafana_curl /api/datasources/uid/lab-prometheus/health | jq -r .status)"
  if [ "$h" = OK ]; then pass "data source Prometheus (SRE lab): OK"; else bad "data source Prometheus (SRE lab): ${h}" "is Prometheus running? (step 5)"; fi
else
  bad "admin sign-in -> HTTP ${code}" "wrong password? The file is used only at the first start (step 3)"
fi
result
