#!/usr/bin/env bash
# verify-07-collector.sh - checks Module 07 (OpenTelemetry Collector). Needs OS_ADMIN_PW (or asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 07 checks (OpenTelemetry Collector)"

for v in OTEL_GRPC_PORT OTEL_HTTP_PORT OTEL_PROM_PORT OTEL_METRICS_PORT OTEL_HEALTH_PORT; do check_var "$v" "step 1"; done
v="$(dpkg-query -W -f='${Version}' otelcol-contrib 2>/dev/null)"
if [ "$v" = "$OTELCOL_VERSION" ]; then pass "otelcol-contrib ${v} installed"; else bad "otelcol-contrib version '${v}', expected ${OTELCOL_VERSION}" "step 2"; fi
check_hold otelcol-contrib
check_file /etc/otelcol-contrib/config.yaml "640 root:otelcol-contrib" "step 4"
check_file /etc/otelcol-contrib/otelcol-contrib.conf "640 root:otelcol-contrib" "step 3"
if sudo grep -q 'OPENSEARCH_PASSWORD' /etc/otelcol-contrib/config.yaml && ! sudo grep -qE 'password: [^$]' /etc/otelcol-contrib/config.yaml; then
  pass "config.yaml has no clear-text password"; else bad "config.yaml contains a password" "use \${env:OPENSEARCH_PASSWORD} (step 4)"; fi
if sudo -u otelcol-contrib otelcol-contrib validate --config=/etc/otelcol-contrib/config.yaml >/dev/null 2>&1; then pass "config is valid"; else bad "config does not validate" "step 4"; fi
check_service otelcol-contrib "step 5"
for p in "$OTEL_GRPC_PORT" "$OTEL_PROM_PORT" "$OTEL_METRICS_PORT" "$OTEL_HEALTH_PORT"; do check_local_port "$p"; done
check_var DOCKER_BRIDGE_IP "step 1"
check_local_port "$OTEL_HTTP_PORT" "${DOCKER_BRIDGE_IP:-none}"
check_http "health" "http://localhost:${OTEL_HEALTH_PORT}/" 200
for job in otel-collector otel-collector-internal; do
  up="$(prom_query "up{job=\"${job}\"}")"
  if [ "$up" = 1 ]; then pass "Prometheus target ${job} is up"; else bad "Prometheus target ${job}: up='${up}'" "step 6"; fi
done
if [ -n "$(prom_query 'system_cpu_load_average_1m')" ]; then pass "host metrics in Prometheus"; else bad "no system_cpu_load_average_1m in Prometheus" "hostmetrics (steps 4-6)"; fi
if [ "$(os_curl /_plugins/_security/api/rolesmapping/sre_logs_writer | jq -r '.sre_logs_writer.users | index("otelcol")')" != null ]; then pass "OpenSearch user otelcol has role sre_logs_writer"; else bad "otelcol is not mapped to sre_logs_writer" "step 3"; fi
n="$(os_curl '/ss4o_logs-*/_count' | jq -r '.count // 0')"
if [ "${n:-0}" -ge 1 ]; then pass "OpenSearch has ${n} log records from the Collector"; else bad "no log records in ss4o_logs-*" "step 7; sudo journalctl -u otelcol-contrib -n 50"; fi
failed="$(prom_query 'sum(otelcol_exporter_send_failed_log_records_total)')"
if [ "${failed:-0}" = 0 ]; then pass "no failed log exports"; else warn "${failed} log records failed to export" "was OpenSearch down (Question 7.2)? sudo journalctl -u otelcol-contrib"; fi
result
