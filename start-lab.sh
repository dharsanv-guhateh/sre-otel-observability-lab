#!/usr/bin/env bash
# start-lab.sh - start the OpenTelemetry Demo (+ observability stack) and the GuhaTek login app,
# then wait until every UI actually answers.
set -euo pipefail

# Work from the repo folder, wherever the script is called from.
cd "$(dirname "$(readlink -f "$0")")"

READY_TIMEOUT="${READY_TIMEOUT:-300}"   # max seconds to wait for the services to answer

demo_compose() {
  (cd opentelemetry-demo && docker compose --env-file .env --env-file .env.override \
    -f compose.yaml -f compose.observability.yaml -f ../docker-compose.grafana.yml "$@")
}

echo "=== 0. Checking prerequisites ==="
command -v docker >/dev/null 2>&1 || { echo "Docker is not installed." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Cannot reach the Docker daemon. Is Docker running, and can your user use it?" >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "Docker Compose v2 ('docker compose') is required." >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "curl is required." >&2; exit 1; }
mem_gb="$(docker info --format '{{.MemTotal}}' | awk '{printf "%d", $1/1024/1024/1024}')"
if [ "${mem_gb:-0}" -lt 6 ]; then
  echo "WARNING: Docker has only ${mem_gb} GB of memory. The OTel Demo needs about 6 GB; services may crash."
fi

echo "=== 1. OTel Demo submodule ==="
if [ -f opentelemetry-demo/compose.yaml ]; then
  echo "Already present (not touching it, so local changes are kept)."
else
  git submodule update --init --recursive
fi

echo "=== 2. Starting OpenTelemetry Demo (core + observability stack) ==="
demo_compose up --detach --remove-orphans

echo "=== 3. Building & starting GuhaTek Java login app ==="
docker compose -f docker-compose.lab.yml up --build --detach

echo "=== 4. Waiting for services to answer (up to ${READY_TIMEOUT}s) ==="
endpoints=(
  "Java Login App|http://localhost:8085/login"
  "OTel Web Store|http://localhost:8080/"
  "Grafana|http://localhost:8080/grafana/"
  "Jaeger Traces|http://localhost:8080/jaeger/ui/"
  "Prometheus|http://localhost:9090/-/ready"
)
deadline=$(( $(date +%s) + READY_TIMEOUT ))
failed=0
for entry in "${endpoints[@]}"; do
  name="${entry%%|*}"; url="${entry#*|}"
  printf '  %-16s ' "$name"
  until [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || true)" = "200" ]; do
    if [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    printf '.'
    sleep 3
  done
  if [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || true)" = "200" ]; then
    echo " ready"
  else
    echo " NOT READY"
    failed=1
  fi
done

echo ""
if [ "$failed" -eq 0 ]; then
  echo "Lab is ready:"
else
  echo "Lab started, but some services are not answering yet. Check: docker ps -a, docker logs <container>"
fi
echo "  - Java Login App : http://localhost:8085/login"
echo "  - OTel Web Store : http://localhost:8080/"
echo "  - Grafana        : http://localhost:8080/grafana/"
echo "  - Jaeger Traces  : http://localhost:8080/jaeger/ui/"
echo "  - Prometheus     : http://localhost:9090/"
echo ""
echo "Next step: ./student-lab.sh check"
exit "$failed"
