#!/usr/bin/env bash
# verify-08-demo-telemetry.sh - checks Module 08 (the demo's Collector sends to the gateway).
# Needs OS_ADMIN_PW (or asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 08 checks (the shop's telemetry)"

X="$DEMO_DIR/src/otel-collector/otelcol-config-extras.yml"
if grep -q 'otlp_http/laptop' "$X" 2>/dev/null && grep -q "host.docker.internal:${OTEL_HTTP_PORT}" "$X"; then pass "extras file exports to host.docker.internal:${OTEL_HTTP_PORT}"; else bad "extras file does not export to the gateway" "step 2"; fi
if [ "$(sudo docker inspect -f '{{.State.Running}}' otel-collector 2>/dev/null)" = true ]; then pass "demo Collector is running"; else bad "demo Collector is not running" "demo_compose logs otel-collector (step 3)"; fi
for sig in spans metric_points log_records; do
  n="$(prom_query "sum(otelcol_receiver_accepted_${sig}_total{receiver=\"otlp/demo\"})")"
  if [ -n "$n" ] && [ "${n%.*}" -gt 0 ]; then pass "gateway received ${n%.*} ${sig} from the demo"; else bad "gateway received no ${sig} from the demo" "steps 1-3"; fi
done
svcs="$(curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq -r '.services | length')"
if [ "${svcs:-0}" -ge 5 ]; then pass "Jaeger: ${svcs} services with traces"; else bad "Jaeger: ${svcs:-0} services" "traces pipeline"; fi
r="$(prom_query 'count(count by (service_name) (traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}))')"
if [ -n "$r" ]; then pass "Prometheus: span metrics for ${r} services"; else bad "no traces_span_metrics_calls_total in Prometheus" "they come once a minute: wait 2 minutes and run this again; still none? span_metrics in the traces pipeline (step 2)"; fi
l="$(os_curl '/ss4o_logs-*/_count?q=traceId:*' | jq -r '.count // 0')"
if [ "${l:-0}" -ge 10 ]; then pass "OpenSearch: ${l} log records with a trace ID"; else bad "OpenSearch: ${l:-0} log records with a trace ID" "logs pipeline"; fi
f="$(prom_query 'sum(otelcol_exporter_send_failed_spans_total) + sum(otelcol_exporter_send_failed_log_records_total)')"
if [ "${f%.*}" = 0 ] || [ -z "$f" ]; then pass "gateway: no failed exports"; else warn "gateway: ${f%.*} spans/log records failed to export" "was a tool down? sudo journalctl -u otelcol-contrib"; fi
result
