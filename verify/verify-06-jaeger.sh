#!/usr/bin/env bash
# verify-06-jaeger.sh - checks Module 06 (Jaeger).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 06 checks (Jaeger)"

for v in JAEGER_UI_PORT JAEGER_OTLP_PORT JAEGER_QUERY_GRPC_PORT; do check_var "$v" "step 1"; done
check_file /usr/local/bin/jaeger "755 root:root" "step 3"
check_file /etc/jaeger/config.yaml "644 root:root" "step 3"
check_service jaeger "step 4"
if [ "$(systemctl show jaeger -p User --value)" = jaeger ]; then pass "runs as user jaeger"; else bad "does not run as jaeger" "step 3"; fi
mm="$(systemctl show jaeger -p MemoryMax --value)"
if [ "$mm" = 536870912 ]; then pass "memory limit 512 MB"; else bad "MemoryMax=${mm}" "jaeger.service (step 3)"; fi
for p in "${JAEGER_UI_PORT:-16686}" "${JAEGER_OTLP_PORT:-14317}" "${JAEGER_QUERY_GRPC_PORT:-16685}"; do check_local_port "$p"; done
check_http "UI" "http://localhost:${JAEGER_UI_PORT:-16686}/" 200
check_http "API" "http://localhost:${JAEGER_UI_PORT:-16686}/api/v3/services" 200
result
