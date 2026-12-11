#!/usr/bin/env bash
# stop-lab.sh - stop the GuhaTek login app and the OpenTelemetry Demo.
set -euo pipefail

# Work from the repo folder, wherever the script is called from.
cd "$(dirname "$(readlink -f "$0")")"

status=0

# The login app joins the demo's network, so it has to stop first.
echo "=== 1. Stopping GuhaTek Java login app ==="
docker compose -f docker-compose.lab.yml down --remove-orphans || { echo "WARNING: could not stop the login app."; status=1; }

echo "=== 2. Stopping OpenTelemetry Demo ==="
(cd opentelemetry-demo && docker compose --env-file .env --env-file .env.override \
  -f compose.yaml -f compose.observability.yaml -f ../docker-compose.grafana.yml down --remove-orphans) || { echo "WARNING: could not stop the OTel Demo."; status=1; }

# Prometheus keeps no data volume, so its metrics are gone now. A saved student
# baseline (from ./student-lab.sh baseline) would compare against data that no longer exists.
baseline="${XDG_CACHE_HOME:-$HOME/.cache}/student-lab/baseline"
if [ -f "$baseline" ]; then
  rm -f "$baseline"
  echo "Cleared the saved student baseline (record a new one next time with ./student-lab.sh baseline)."
fi

if [ "$status" -eq 0 ]; then
  echo "Lab stopped cleanly."
else
  echo "Lab stopped with warnings. Check: docker ps"
fi
exit "$status"
