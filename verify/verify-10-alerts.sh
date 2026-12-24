#!/usr/bin/env bash
# verify-10-alerts.sh - checks Module 10 (alerts). Needs GF_ADMIN_PW (or asks).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 10 checks (alerts)"

check_file /etc/grafana/provisioning/alerting/sre-lab.yaml "640 root:grafana" "step 3"
rules="$(grafana_curl /api/prometheus/grafana/api/v1/rules)"
st="$(jq -r '.data.groups[].rules[] | select(.name == "Payment error rate above 5%") | .state' <<<"$rules")"
if [ -n "$st" ]; then pass "provisioned rule 'Payment error rate above 5%' is loaded (state: ${st})"; else bad "provisioned rule not loaded" "step 3"; fi
hl="$(jq -r '.data.groups[].rules[] | select(.name == "Payment error rate above 5%") | .health' <<<"$rules")"
if [ "$hl" = ok ]; then pass "rule health: ok (the query works)"; else bad "rule health: ${hl}" "check the query in Explore"; fi
n="$(jq -r '[.data.groups[].rules[]] | length' <<<"$rules")"
if [ "${n:-0}" -ge 2 ]; then pass "${n} alert rules (yours too)"; else warn "only ${n} alert rule" "create your own in the browser (step 2)"; fi
flag="$(jq -r '.flags.paymentFailure.defaultVariant' "$DEMO_DIR/src/flagd/demo.flagd.json")"
if [ "$flag" = off ]; then pass "feature flag paymentFailure is off again"; else warn "paymentFailure is still ${flag}" "turn it off (step 7)"; fi
result
