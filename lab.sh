#!/usr/bin/env bash
# lab.sh - runs the SRE OpenTelemetry hands-on lab with Docker Compose.
#
# It wraps `docker compose` with the checks a classroom needs: prerequisites, free ports
# (proposes another one if a port is busy), config validation before every (re)start,
# readiness checks, and a NEXT STEP after every command.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${REPO_ROOT}/.env"
ENV_EXAMPLE="${REPO_ROOT}/.env.example"

TOOLS=(petclinic otel-collector prometheus grafana jaeger opensearch)   # started by 'up'
ALL_TOOLS=("${TOOLS[@]}" opensearch-dashboards)                         # + optional

declare -A PORT_KEY=(
  [petclinic]=APP_PORT [otel-collector]=COLLECTOR_METRICS_PORT [prometheus]=PROM_PORT
  [grafana]=GRAFANA_PORT [jaeger]=JAEGER_UI_PORT [opensearch]=OPENSEARCH_PORT
  [opensearch-dashboards]=DASHBOARDS_PORT
)
declare -A LABEL=(
  [petclinic]="PetClinic" [otel-collector]="Collector" [prometheus]="Prometheus"
  [grafana]="Grafana" [jaeger]="Jaeger" [opensearch]="OpenSearch"
  [opensearch-dashboards]="OS Dashboards"
)
declare -A VOLUME=( [prometheus]=prometheus-data [grafana]=grafana-data [opensearch]=opensearch-data )
declare -A DEPENDS=( [petclinic]=otel-collector [grafana]=prometheus [opensearch-dashboards]=opensearch )

# ------------------------------------------------------------------ helpers --
# The optional profile is always enabled here: services are always named explicitly on 'up'.
# stdin is /dev/null: 'docker compose run' would otherwise eat the answers to our yes/no prompts.
compose() { docker compose --project-directory "${REPO_ROOT}" --profile dashboards "$@" < /dev/null; }

next_step() {
  echo ""
  echo "======================================================================"
  echo "NEXT STEP : $1"
  echo "RUN / DO  : $2"
  echo "VERIFY    : $3"
  echo "======================================================================"
}

die() { echo "ERROR: $*" >&2; exit 1; }

ensure_env() {
  if [ ! -f "${ENV_FILE}" ]; then
    cp "${ENV_EXAMPLE}" "${ENV_FILE}"
    echo "Created .env from .env.example (ports and versions)."
  fi
}

load_env() {
  set -a
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
  set +a
}

set_env() {
  local key="$1" val="$2"
  if grep -q "^${key}=" "${ENV_FILE}"; then
    sed -i "s|^${key}=.*|${key}=${val}|" "${ENV_FILE}"
  else
    echo "${key}=${val}" >> "${ENV_FILE}"
  fi
  printf -v "${key}" '%s' "${val}"
  export "${key?}"
}

# Tool name (or alias) -> compose service name.
normalize_tool() {
  case "$1" in
    app|petclinic) echo petclinic ;;
    collector|otelcol|otel-collector) echo otel-collector ;;
    prometheus|grafana|jaeger|opensearch) echo "$1" ;;
    dashboards|opensearch-dashboards) echo opensearch-dashboards ;;
    *) return 1 ;;
  esac
}

parse_tools() {
  local arg t out=()
  for arg in "$@"; do
    t="$(normalize_tool "${arg}")" || die "Unknown tool: ${arg}. Tools: ${ALL_TOOLS[*]}"
    out+=("$t")
  done
  echo "${out[@]}"
}

# Adds the services a tool needs to run (Grafana needs Prometheus, ...).
with_deps() {
  local out=() t d seen=" "
  for t in "$@"; do
    for d in "${DEPENDS[$t]:-}" "$t"; do
      if [ -n "$d" ] && [[ "${seen}" != *" $d "* ]]; then out+=("$d"); seen+="$d "; fi
    done
  done
  echo "${out[@]}"
}

has() { local x="$1"; shift; [[ " $* " == *" ${x} "* ]]; }

project_name() { compose config 2>/dev/null | sed -n 's/^name: //p' | head -n 1; }
container_id() { compose ps -a -q "$1" 2>/dev/null | head -n 1; }
is_running()   { [ -n "$(compose ps -q --status running "$1" 2>/dev/null)" ]; }
state_of() {
  local id; id="$(container_id "$1")"
  if [ -z "${id}" ]; then echo "not created"; return 0; fi
  docker inspect -f '{{.State.Status}}' "${id}" 2>/dev/null || echo "unknown"
}
restarts_of() {
  local id; id="$(container_id "$1")"
  if [ -z "${id}" ]; then echo 0; return 0; fi
  docker inspect -f '{{.RestartCount}}' "${id}" 2>/dev/null || echo 0
}

# ------------------------------------------------------------------- ports --
port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    [ -n "$(ss -ltnH "sport = :${port}" 2>/dev/null)" ]
  else
    (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null
  fi
}

port_owner() {
  command -v ss >/dev/null 2>&1 || return 0
  ss -ltnpH "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*",pid=[0-9]*' | head -n 1 \
    | sed -E 's/users:\(\("([^"]*)",pid=([0-9]*)/\1 (pid \2)/' || true
}

# True if the port is set in .env for another tool.
port_taken_in_env() {
  local port="$1" own="$2" t key
  for t in "${ALL_TOOLS[@]}"; do
    key="${PORT_KEY[$t]}"
    if [ "${key}" != "${own}" ] && [ "${!key:-}" = "${port}" ]; then return 0; fi
  done
  return 1
}

next_free_port() {
  local port=$(( $1 + 1 )) own="$2"
  while [ "${port}" -le 65535 ]; do
    if ! port_in_use "${port}" && ! port_taken_in_env "${port}" "${own}"; then echo "${port}"; return 0; fi
    port=$(( port + 1 ))
  done
  return 1
}

# For every tool that is not running yet: if its laptop port is busy, propose the next free
# one and ask yes/no ("no" proposes the next one). LAB_AUTO_YES=1 accepts without asking.
check_ports() {
  local t key port candidate answer owner
  for t in "$@"; do
    if is_running "$t"; then continue; fi
    key="${PORT_KEY[$t]}"
    port="${!key}"
    if ! port_in_use "${port}" && ! port_taken_in_env "${port}" "${key}"; then
      echo "[ports] ${LABEL[$t]}: port ${port} is free."
      continue
    fi
    owner="$(port_owner "${port}")"
    echo "[ports] ${LABEL[$t]}: port ${port} is already in use by ${owner:-another program (a system service or another container)}."
    candidate="${port}"
    while true; do
      candidate="$(next_free_port "${candidate}" "${key}")" || die "No free port found for ${LABEL[$t]}."
      echo "[ports] I'm going to use port ${candidate} for ${LABEL[$t]} instead."
      if [ "${LAB_AUTO_YES:-}" = "1" ]; then echo "[ports] LAB_AUTO_YES=1: using ${candidate}."; break; fi
      while true; do
        answer=""
        if ! read -r -p "Continue with port ${candidate}? (yes/no): " answer; then
          echo ""; die "No answer received. Run in a terminal, or set LAB_AUTO_YES=1."
        fi
        case "${answer,,}" in
          y|yes) break 2 ;;
          n|no)  break ;;
          *)     echo "Please type yes or no." ;;
        esac
      done
    done
    set_env "${key}" "${candidate}"
    echo "[ports] ${LABEL[$t]} will use port ${candidate} (saved in .env)."
  done
}

url_of() {
  local t="$1" key="${PORT_KEY[$1]}"
  if [ "$t" = "otel-collector" ]; then echo "http://localhost:${!key}/metrics"; else echo "http://localhost:${!key}"; fi
}

# Readiness URL per tool (the Collector has none until the student adds its exporter).
ready_url() {
  local t="$1" key="${PORT_KEY[$1]}"
  case "$t" in
    petclinic)              echo "http://localhost:${!key}/" ;;
    prometheus)             echo "http://localhost:${!key}/-/ready" ;;
    grafana)                echo "http://localhost:${!key}/api/health" ;;
    jaeger)                 echo "http://localhost:${!key}/" ;;
    opensearch)             echo "http://localhost:${!key}/_cluster/health" ;;
    opensearch-dashboards)  echo "http://localhost:${!key}/api/status" ;;
    *)                      echo "" ;;
  esac
}

wait_ready() {
  local t="$1" secs="${2:-120}" url i r0
  url="$(ready_url "$t")"
  if [ -z "${url}" ]; then
    # Collector: running and not restarting (a bad config makes it exit and restart).
    r0="$(restarts_of "$t")"
    sleep 5
    if [ "$(state_of "$t")" = "running" ] && [ "$(restarts_of "$t")" = "${r0}" ]; then
      echo "  [ OK ] ${LABEL[$t]} is running"
      return 0
    fi
    echo "  [FAIL] ${LABEL[$t]} is not running cleanly. Last log lines:"
    compose logs --no-log-prefix --tail 20 "$t" | sed 's/^/    /'
    return 1
  fi
  for (( i = 0; i < secs; i++ )); do
    if curl -sf -o /dev/null --max-time 3 "${url}"; then
      echo "  [ OK ] ${LABEL[$t]} is ready: $(url_of "$t")"
      return 0
    fi
    if [ "$(state_of "$t")" = "exited" ]; then break; fi
    sleep 1
  done
  echo "  [FAIL] ${LABEL[$t]} is not answering on $(url_of "$t"). Last log lines:"
  compose logs --no-log-prefix --tail 20 "$t" | sed 's/^/    /'
  return 1
}

prereqs() {
  command -v docker >/dev/null 2>&1 || die "Docker is not installed. See README, 'Prerequisites'."
  docker info >/dev/null 2>&1 || die "Cannot reach Docker. Is it running, and is your user in the 'docker' group? (sudo usermod -aG docker \$USER, then log out and in)"
  docker compose version >/dev/null 2>&1 || die "Docker Compose v2 ('docker compose') is required."
  command -v curl >/dev/null 2>&1 || die "curl is required: sudo apt install -y curl"
  command -v jq >/dev/null 2>&1 || die "jq is required: sudo apt install -y jq"
  local avail mmc
  avail="$(awk '/^MemAvailable:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)"
  if [ "${avail}" -gt 0 ] && [ "${avail}" -lt 2500 ]; then
    echo "WARNING: only ${avail} MB of memory available. The lab needs about 2 GB; close other programs."
  fi
  mmc="$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo 262144)"
  if [ "${mmc}" -lt 262144 ]; then
    echo "Note: vm.max_map_count is ${mmc}. If OpenSearch does not start, run: sudo sysctl -w vm.max_map_count=262144"
  fi
}

# Validate the hands-on configs with the real tools before (re)starting.
validate_prometheus() {
  echo "Validating configs/prometheus.yml.starter (promtool)..."
  compose run --rm --no-deps --quiet-pull -T --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter \
    || die "configs/prometheus.yml.starter is invalid (see above). Fix it and run the command again."
}
validate_collector() {
  echo "Validating configs/otel-collector-config.yaml.starter (otelcol-contrib validate)..."
  compose run --rm --no-deps --quiet-pull -T otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter \
    || die "configs/otel-collector-config.yaml.starter is invalid (see above). Fix it and run the command again."
  echo "  Collector config is valid."
}

# ---------------------------------------------------------------- commands --
cmd_up() {
  ensure_env; load_env; prereqs
  local tools svcs t failed=0
  if [ "$#" -gt 0 ]; then read -r -a tools <<< "$(parse_tools "$@")"; else tools=("${TOOLS[@]}"); fi
  read -r -a svcs <<< "$(with_deps "${tools[@]}")"

  if has prometheus "${svcs[@]}"; then validate_prometheus; fi
  if has otel-collector "${svcs[@]}"; then validate_collector; fi
  check_ports "${svcs[@]}"

  if has petclinic "${svcs[@]}" && [ -z "$(docker images -q sre-otel-lab/petclinic:local 2>/dev/null)" ]; then
    echo "Building the PetClinic image (5-10 minutes the first time, cached afterwards)..."
  fi
  echo "Starting: ${svcs[*]}"
  compose up -d --build "${svcs[@]}" \
    || die "docker compose up failed (see above). A download error? Run ./lab.sh up again: finished downloads are kept."

  echo ""
  echo "Waiting for the services to be ready..."
  for t in "${svcs[@]}"; do
    wait_ready "$t" 180 || failed=1
  done
  echo ""
  cmd_status quiet
  if [ "${failed}" = "1" ]; then
    die "Some services did not start. See the log lines above, or: ./lab.sh logs <tool>"
  fi
  if [ "$#" -gt 0 ]; then
    next_step "Use the tools you started" "Open the URLs above" "./lab.sh status shows them as running and UP"
    return 0
  fi
  next_step \
    "Hands-on: add the exporters and the Prometheus scrape job (README, 'Hands-on tasks')" \
    "Edit configs/otel-collector-config.yaml.starter and configs/prometheus.yml.starter, then ./lab.sh reload-otel-collector and ./lab.sh reload-prometheus" \
    "./student-lab.sh check reports metrics, traces and logs as OK"
}

cmd_stop() {
  ensure_env; load_env
  local tools=()
  if [ "$#" -gt 0 ]; then read -r -a tools <<< "$(parse_tools "$@")"; fi
  compose stop "${tools[@]}"
  next_step "Start again whenever you want: containers and data are kept" \
    "./lab.sh up${tools[*]:+ ${tools[*]}}" "./lab.sh status shows the services as running"
}

cmd_restart() {
  ensure_env; load_env
  [ "$#" -gt 0 ] || die "Usage: ./lab.sh restart <tool...>"
  local tools t
  read -r -a tools <<< "$(parse_tools "$@")"
  compose restart "${tools[@]}"
  for t in "${tools[@]}"; do wait_ready "$t" 120 || true; done
}

cmd_reload_prometheus() {
  ensure_env; load_env
  validate_prometheus
  if is_running prometheus && curl -sf -X POST "http://localhost:${PROM_PORT}/-/reload" >/dev/null; then
    echo "Prometheus reloaded its config."
  else
    echo "Prometheus is not running: starting it..."
    check_ports prometheus
    compose up -d prometheus
  fi
  wait_ready prometheus 60
  next_step \
    "Check that Prometheus scrapes the Collector" \
    "Open http://localhost:${PROM_PORT}/targets" \
    "The otel-collector job is UP (it needs the Collector's prometheus exporter on :8889)"
}

cmd_reload_collector() {
  ensure_env; load_env
  validate_collector
  if is_running otel-collector; then
    compose restart otel-collector
  else
    check_ports otel-collector
    compose up -d otel-collector
  fi
  wait_ready otel-collector || die "The Collector did not start cleanly. See the log lines above."
  next_step \
    "Generate traffic and check every signal" \
    "./student-lab.sh check" \
    "Metrics in Prometheus, traces in Jaeger, logs in OpenSearch are all OK"
}

cmd_status() {
  ensure_env; load_env
  local t state url health
  echo "=== Lab status (project: $(project_name)) ==="
  printf '  %-14s %-12s %-6s %s\n' "TOOL" "CONTAINER" "HTTP" "URL"
  for t in "${ALL_TOOLS[@]}"; do
    state="$(state_of "$t")"
    if [ "$t" = "opensearch-dashboards" ] && [ "${state}" = "not created" ]; then continue; fi
    url="$(ready_url "$t")"
    health="-"
    if [ "${state}" = "running" ] && [ -n "${url}" ]; then
      if curl -sf -o /dev/null --max-time 3 "${url}"; then health="UP"; else health="DOWN"; fi
    fi
    printf '  %-14s %-12s %-6s %s\n' "${LABEL[$t]}" "${state}" "${health}" "$(url_of "$t")"
  done
  echo "  Grafana dashboard: http://localhost:${GRAFANA_PORT}/d/petclinic-red   (login admin / admin)"
  if [ "${1:-}" != "quiet" ]; then
    echo ""
    docker stats --no-stream --format '  {{.Name}}: {{.MemUsage}}' $(compose ps -q 2>/dev/null) 2>/dev/null || true
  fi
}

cmd_logs() {
  ensure_env
  [ "$#" -gt 0 ] || die "Usage: ./lab.sh logs <tool>   (tools: ${ALL_TOOLS[*]})"
  local t; t="$(normalize_tool "$1")" || die "Unknown tool: $1"
  compose logs -f --tail 100 "$t"
}

uninstall_usage() {
  cat << 'EOF'
Usage: ./lab.sh uninstall <tool> [<tool> ...] [--yes]
       ./lab.sh uninstall all [--yes]

Tools: petclinic, otel-collector, prometheus, grafana, jaeger, opensearch, opensearch-dashboards
       all = every container, volume (stored data) and image of the lab, plus .env

Each uninstall lists what it will remove and asks for 'yes' (--yes skips the question).
Your edited files in configs/ are never removed.
EOF
}

cmd_uninstall() {
  ensure_env; load_env
  command -v jq >/dev/null 2>&1 || die "jq is required: sudo apt install -y jq"
  local confirm="" all="" tools=() arg t
  for arg in "$@"; do
    case "${arg}" in
      --yes) confirm=1 ;;
      all)   all=1 ;;
      *)     t="$(normalize_tool "${arg}")" || { echo "Unknown tool: ${arg}"; echo; uninstall_usage; exit 1; }
             tools+=("$t") ;;
    esac
  done
  if [ -z "${all}" ] && [ "${#tools[@]}" -eq 0 ]; then uninstall_usage; return 0; fi
  if [ -n "${all}" ]; then tools=("${ALL_TOOLS[@]}"); fi

  local project config containers=() volumes=() images=() v img what
  project="$(project_name)"
  config="$(compose config --format json 2>/dev/null || echo '{}')"
  for t in "${tools[@]}"; do
    if [ -n "$(container_id "$t")" ]; then containers+=("$t"); fi
    if [ -n "${VOLUME[$t]:-}" ]; then
      v="$(docker volume ls -q --filter "label=com.docker.compose.project=${project}" \
            --filter "label=com.docker.compose.volume=${VOLUME[$t]}" 2>/dev/null | head -n 1)"
      if [ -n "${v}" ]; then volumes+=("${v}"); fi
    fi
    img="$(jq -r --arg s "$t" '.services[$s].image // empty' <<< "${config}")"
    if [ -n "${img}" ] && [ -n "$(docker images -q "${img}" 2>/dev/null)" ]; then images+=("${img}"); fi
  done

  if [ -n "${all}" ]; then what="all"; else what="${tools[*]}"; fi
  echo "=== ./lab.sh uninstall ${what} will remove ==="
  if [ "${#containers[@]}" -gt 0 ]; then echo "  - containers: ${containers[*]}"; fi
  if [ "${#volumes[@]}" -gt 0 ]; then echo "  - volumes (stored data): ${volumes[*]}"; fi
  if [ "${#images[@]}" -gt 0 ]; then echo "  - images: ${images[*]}"; fi
  if [ -n "${all}" ]; then echo "  - .env (your port choices). Your configs/ files are kept."; fi
  if [ "${#containers[@]}" -eq 0 ] && [ "${#volumes[@]}" -eq 0 ] && [ "${#images[@]}" -eq 0 ] && [ -z "${all}" ]; then
    echo "  Nothing to remove."
    return 0
  fi
  echo ""
  if [ -z "${confirm}" ]; then
    local answer=""
    read -r -p "This cannot be undone. Type 'yes' to continue: " answer || true
    if [ "${answer}" != "yes" ]; then echo "Aborted. Nothing was removed."; return 0; fi
  fi

  if [ -n "${all}" ]; then
    compose down --volumes --rmi all --remove-orphans
    rm -f "${ENV_FILE}"
    echo "Uninstall complete. (Docker's build cache is kept: 'docker builder prune' frees it.)"
    next_step "Start again from scratch (optional)" "./lab.sh up" "./lab.sh status shows every tool as running"
    return 0
  fi
  if [ "${#containers[@]}" -gt 0 ]; then compose rm --stop --force "${containers[@]}"; fi
  for v in "${volumes[@]}"; do docker volume rm "${v}" >/dev/null && echo "Removed volume ${v}"; done
  for img in "${images[@]}"; do
    if docker image rm "${img}" >/dev/null 2>&1; then echo "Removed image ${img}"; else echo "Kept image ${img} (still in use)"; fi
  done
  echo "Uninstalled: ${tools[*]}"
  next_step "Reinstall a tool whenever you need it" "./lab.sh up ${tools[0]}" "./lab.sh status shows it as running"
}

cmd_help() {
  cat << 'EOF'
Usage: ./lab.sh <command> [tool...]

Commands:
  up [tool...]            Start the whole lab, or only some tools (alias: install-all).
                          Checks Docker, free ports and the configs first.
  stop [tool...]          Stop everything (or some tools). Containers and data are kept.
  restart <tool...>       Restart tools
  reload-prometheus       Validate configs/prometheus.yml.starter and reload Prometheus
  reload-otel-collector   Validate configs/otel-collector-config.yaml.starter and restart the Collector
  status                  Every tool: container state, HTTP check, URL, memory
  logs <tool>             Follow a tool's logs (Ctrl-C to quit)
  uninstall <tool...>     Remove tools: container, stored data and image (asks first)
  uninstall all           Remove the whole lab from Docker, plus .env (asks first)

Tools: petclinic, otel-collector, prometheus, grafana, jaeger, opensearch,
       opensearch-dashboards (optional: only started when named)

Ports: if a port in .env is busy, the lab proposes the next free one and asks yes/no.
       LAB_AUTO_YES=1 ./lab.sh up   accepts the proposals without asking.
EOF
}

case "${1:-help}" in
  up|start|install|install-all) shift || true; cmd_up "$@" ;;
  stop)                     shift; cmd_stop "$@" ;;
  restart)                  shift; cmd_restart "$@" ;;
  reload-prometheus)        cmd_reload_prometheus ;;
  reload-otel-collector)    cmd_reload_collector ;;
  status)                   cmd_status ;;
  logs)                     shift; cmd_logs "$@" ;;
  uninstall)                shift; cmd_uninstall "$@" ;;
  help|-h|--help)           cmd_help ;;
  *)                        echo "Unknown command: $1"; echo; cmd_help; exit 1 ;;
esac
