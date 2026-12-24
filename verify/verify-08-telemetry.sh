#!/usr/bin/env bash
# verify-08-telemetry.sh - checks Module 08 (PetClinic sends traces, metrics and logs).
# Needs OS_ADMIN_PW and GF_ADMIN_PW (or asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 08 checks (PetClinic telemetry)"

check_file /opt/petclinic/opentelemetry-javaagent.jar "644 root:root" "step 1"
pid="$(systemctl show -p MainPID --value petclinic 2>/dev/null)"
if [ -n "$pid" ] && [ "$pid" != 0 ] && tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q -- '-javaagent:/opt/petclinic/opentelemetry-javaagent.jar'; then
  pass "PetClinic runs with the Java agent"; else bad "PetClinic runs without -javaagent" "steps 2-3"; fi
if grep -q "^OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:${OTEL_HTTP_PORT}\$" /etc/petclinic/petclinic.env; then pass "agent sends to the local Collector (port ${OTEL_HTTP_PORT})"; else bad "OTEL_EXPORTER_OTLP_ENDPOINT is wrong" "step 2"; fi
check_http "PetClinic" "http://localhost:${APP_PORT}/" 200

n="$(prom_query 'sum(http_server_request_duration_seconds_count{job="spring-petclinic"})')"
if [ -n "$n" ]; then pass "Prometheus: ${n%.*} HTTP requests of job spring-petclinic"; else bad "no http_server_request_duration_seconds_count{job=\"spring-petclinic\"}" "traffic (step 4), then wait 30 s"; fi
e="$(prom_query 'sum(http_server_request_duration_seconds_count{job="spring-petclinic",http_response_status_code="500"})')"
if [ -n "$e" ]; then pass "Prometheus: ${e%.*} errors (HTTP 500) counted"; else warn "no HTTP 500 counted yet" "open /oups a few times (step 4)"; fi
if curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq -e '.services | index("spring-petclinic")' >/dev/null; then pass "Jaeger: service spring-petclinic has traces"; else bad "Jaeger does not know spring-petclinic" "traces pipeline (Module 07)"; fi
l="$(os_curl '/ss4o_logs-*/_count?q=traceId:*' | jq -r '.count // 0')"
if [ "${l:-0}" -ge 1 ]; then pass "OpenSearch: ${l} log records with a trace ID"; else bad "no log records with a traceId in OpenSearch" "logs pipeline (Module 07)"; fi
if grafana_curl '/api/search?type=dash-db' | jq -e 'map(.title) | any(test("PetClinic"; "i"))' >/dev/null; then pass "Grafana: PetClinic dashboard provisioned"; else bad "no PetClinic dashboard in Grafana" "step 7"; fi
h="$(grafana_curl /api/datasources/uid/lab-opensearch/health | jq -r .status)"
if [ "$h" = OK ]; then pass "Grafana data source OpenSearch logs: OK"; else bad "Grafana data source OpenSearch logs: ${h}" "Module 05 step 11"; fi
echo ""
lab_urls
result
