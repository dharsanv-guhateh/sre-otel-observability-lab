#!/usr/bin/env bash
# verify-03-prometheus.sh - checks Module 03 (Prometheus).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 03 checks (Prometheus)"

check_var PROM_PORT "step 1"; PROM_PORT="${PROM_PORT:-9090}"
v="$(/usr/local/bin/prometheus --version 2>/dev/null | sed -n 's/^prometheus, version \([0-9.]*\).*/\1/p')"
if [ "$v" = "$PROM_VERSION" ]; then pass "prometheus ${v} in /usr/local/bin"; else bad "prometheus version '${v}', expected ${PROM_VERSION}" "steps 2-3"; fi
check_file /usr/local/bin/prometheus "755 root:root" "step 3"
check_file /var/lib/prometheus "750 prometheus:prometheus" "step 3"
if promtool check config /etc/prometheus/prometheus.yml >/dev/null 2>&1; then pass "promtool: /etc/prometheus/prometheus.yml is valid"; else bad "promtool check config fails" "promtool check config /etc/prometheus/prometheus.yml"; fi
check_service prometheus "step 5"
if [ "$(systemctl show prometheus -p User --value)" = prometheus ]; then pass "runs as user prometheus"; else bad "does not run as prometheus" "step 5"; fi
check_local_port "$PROM_PORT"
check_http "ready" "http://localhost:${PROM_PORT}/-/ready" 200
up="$(prom_query 'up{job="prometheus"}')"
if [ "$up" = 1 ]; then pass "target prometheus is up"; else bad "up{job=\"prometheus\"} = '${up}'" "Status > Target health in the UI"; fi
if curl -s "http://localhost:${PROM_PORT}/api/v1/status/config" | jq -r .data.yaml | grep -q 'lab: sre'; then pass "external label lab=sre is loaded (reload worked)"; else bad "external label lab=sre not in the running config" "step 7"; fi
result
