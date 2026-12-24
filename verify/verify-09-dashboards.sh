#!/usr/bin/env bash
# verify-09-dashboards.sh - checks Module 09 (dashboards). Needs GF_ADMIN_PW (or asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 09 checks (Grafana dashboards)"

list="$(grafana_curl '/api/search?type=dash-db')"
if jq -e 'map(.uid) | index("shop-red")' <<<"$list" >/dev/null; then pass "provisioned dashboard 'Shop - RED per service'"; else bad "provisioned dashboard missing" "step 3"; fi
own="$(jq -r '[.[] | select(.uid != "shop-red")] | length' <<<"$list")"
if [ "${own:-0}" -ge 1 ]; then pass "${own} dashboard(s) of your own: $(jq -r '[.[] | select(.uid != "shop-red") | .title] | join(", ")' <<<"$list")"; else warn "no dashboard of your own yet" "build it in the browser (step 2)"; fi
for q in 'sum(rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}[5m]))' \
         'histogram_quantile(0.95, sum by (le) (rate(traces_span_metrics_duration_milliseconds_bucket{span_kind="SPAN_KIND_SERVER"}[5m])))'; do
  v="$(prom_query "$q")"
  if [ -n "$v" ] && [ "$v" != NaN ]; then pass "query has data: ${q:0:60}... = ${v:0:8}"; else bad "no data for ${q:0:60}..." "is the shop connected? (Module 08)"; fi
done
h="$(grafana_curl /api/datasources/uid/lab-opensearch/health | jq -r .status)"
if [ "$h" = OK ]; then pass "data source OpenSearch logs: OK"; else bad "data source OpenSearch logs: ${h}" "Module 05 step 11"; fi
result
