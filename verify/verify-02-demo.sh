#!/usr/bin/env bash
# verify-02-demo.sh - checks Module 02 (Docker Engine and the OpenTelemetry Demo shop).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 02 checks (OpenTelemetry Demo)"

check_var SHOP_PORT "step 3"; check_var SHOP_ADMIN_PORT "step 3"; check_var DEMO_MODE "step 3"
check_service docker "step 1"
os="$(sudo docker info --format '{{.OperatingSystem}}' 2>/dev/null)"
if grep -qi 'docker desktop' <<<"$os"; then bad "Docker runs in Docker Desktop" "install Docker Engine inside Ubuntu (step 1)"; else pass "Docker Engine on ${os}"; fi
if ip -4 -o addr show docker0 >/dev/null 2>&1; then pass "docker0 bridge: $(ip -4 -o addr show docker0 | awk '{print $4}')"; else bad "no docker0 bridge" "is Docker running? (step 1)"; fi
v="$(git -C "$DEMO_DIR" describe --tags 2>/dev/null)"
if [ "$v" = "$OTEL_DEMO_VERSION" ]; then pass "demo ${v} in ${DEMO_DIR}"; else bad "demo version '${v}', expected ${OTEL_DEMO_VERSION}" "step 2"; fi
if grep -qx "ENVOY_PORT=${SHOP_PORT:-x}" "$DEMO_DIR/.env.override" 2>/dev/null; then pass ".env.override: ENVOY_PORT=${SHOP_PORT}"; else bad ".env.override has no ENVOY_PORT=${SHOP_PORT:-?}" "step 3"; fi
if grep -qx "DEMO_VERSION=${OTEL_DEMO_VERSION}" "$DEMO_DIR/.env.override" 2>/dev/null; then pass "images pinned: DEMO_VERSION=${OTEL_DEMO_VERSION}"; else bad "images not pinned to ${OTEL_DEMO_VERSION}" "DEMO_VERSION in .env.override (step 3)"; fi
if [ -f "$DEMO_DIR/compose.sre-lab.yaml" ]; then pass "compose.sre-lab.yaml is in the demo"; else bad "compose.sre-lab.yaml missing" "step 4"; fi
running="$(demo_compose ps --status running --services 2>/dev/null | wc -l)"
total="$(demo_compose config --services 2>/dev/null | wc -l)"
if [ "$running" -gt 0 ] && [ "$running" -eq "$total" ]; then pass "all ${total} demo services are running"; else bad "${running} of ${total} demo services are running" "demo_compose ps; demo_compose logs <service> (step 5)"; fi
check_local_port "${SHOP_PORT:-8080}"
check_http "shop" "http://localhost:${SHOP_PORT:-8080}/" 200
check_http "product API" "http://localhost:${SHOP_PORT:-8080}/api/products" 200
check_http "load generator" "http://localhost:${SHOP_PORT:-8080}/loadgen/" 200
echo "  Shop: http://localhost:${SHOP_PORT:-8080}/"
result
