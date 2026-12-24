#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${REPO_ROOT}/workspace"
BIN_DIR="${WORK_DIR}/bin"
APP_DIR="${WORK_DIR}/spring-petclinic"
CFG_DIR="${REPO_ROOT}/configs"
STATE_FILE="${WORK_DIR}/.lab_state"

mkdir -p "${WORK_DIR}" "${BIN_DIR}" "${CFG_DIR}"
touch "${STATE_FILE}"
# shellcheck disable=SC1090
source "${STATE_FILE}" || true

# ---------------------------------------------------------------------------
# Ports
#
# Every port the lab uses, as STATE_KEY:default. The files in configs/ are always
# written with the DEFAULT ports. If a default port is busy, the lab asks to use
# another one, saves the choice in workspace/.lab_state, and rewrites the port in
# the running copy of the config (workspace/prometheus.yml, workspace/otelcol-config.yaml).
# ---------------------------------------------------------------------------
LAB_PORTS=(
  "APP_PORT:8081"
  "PROM_PORT:9090"
  "GRAFANA_PORT:3000"
  "JAEGER_UI_PORT:16686"
  "JAEGER_QUERY_GRPC_PORT:16685"
  "JAEGER_OTLP_GRPC_PORT:14317"
  "JAEGER_OTLP_HTTP_PORT:14318"
  "OPENSEARCH_PORT:9200"
  "OPENSEARCH_TRANSPORT_PORT:9300"
  "OTLP_GRPC_PORT:4317"
  "OTLP_HTTP_PORT:4318"
  "OTEL_PROM_EXPORTER_PORT:8889"
)

save_state() {
  local key="$1" val="$2"
  grep -v "^${key}=" "${STATE_FILE}" > "${STATE_FILE}.tmp" || true
  echo "${key}=${val}" >> "${STATE_FILE}.tmp"
  mv "${STATE_FILE}.tmp" "${STATE_FILE}"
}

next_step() {
  if [ -n "${NEXT_STEP_QUIET:-}" ]; then return 0; fi
  echo ""
  echo "======================================================================"
  echo "NEXT STEP : $1"
  echo "RUN / DO  : $2"
  echo "VERIFY    : $3"
  echo "======================================================================"
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required command: $1"
    exit 1
  fi
}

arch_suffix() {
  case "$(uname -m)" in
    x86_64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) echo "Unsupported arch: $(uname -m)" >&2; return 1 ;;
  esac
}

# Saved port for a key, or its default.
port_of() {
  local key="$1" entry
  for entry in "${LAB_PORTS[@]}"; do
    if [ "${entry%%:*}" = "${key}" ]; then
      echo "${!key:-${entry##*:}}"
      return 0
    fi
  done
  return 1
}

# True if something is listening on the TCP port (any address).
port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    [ -n "$(ss -ltnH "sport = :${port}" 2>/dev/null)" ]
  else
    (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null
  fi
}

# Name and pid of the program on a port, when the current user is allowed to see it.
port_owner() {
  command -v ss >/dev/null 2>&1 || return 0
  ss -ltnpH "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*",pid=[0-9]*' | head -n 1 \
    | sed -E 's/users:\(\("([^"]*)",pid=([0-9]*)/\1 (pid \2)/' || true
}

# True if the port is the default or the saved port of ANOTHER lab component.
port_reserved_for_other() {
  local port="$1" own_key="$2" entry key
  for entry in "${LAB_PORTS[@]}"; do
    key="${entry%%:*}"
    if [ "${key}" = "${own_key}" ]; then continue; fi
    if [ "${entry##*:}" = "${port}" ] || [ "${!key:-}" = "${port}" ]; then
      return 0
    fi
  done
  return 1
}

next_free_port() {
  local port=$(( $1 + 1 )) own_key="$2"
  while [ "${port}" -le 65535 ]; do
    if ! port_in_use "${port}" && ! port_reserved_for_other "${port}" "${own_key}"; then
      echo "${port}"
      return 0
    fi
    port=$(( port + 1 ))
  done
  return 1
}

# choose_port <STATE_KEY> <label>
# Uses the saved/default port if it is free. Otherwise proposes the next free port and
# asks yes/no; "no" proposes the next one. Set LAB_AUTO_YES=1 to accept without asking.
choose_port() {
  local key="$1" label="$2" port candidate answer owner
  port="$(port_of "${key}")"

  if ! port_in_use "${port}" && ! port_reserved_for_other "${port}" "${key}"; then
    echo "[ports] ${label}: port ${port} is free."
  else
    owner="$(port_owner "${port}")"
    if port_in_use "${port}"; then
      echo "[ports] ${label}: port ${port} is already in use by ${owner:-another program (not visible to your user, e.g. a container or a system service)}."
    else
      echo "[ports] ${label}: port ${port} is reserved for another lab component."
    fi
    candidate="${port}"
    while true; do
      if ! candidate="$(next_free_port "${candidate}" "${key}")"; then
        echo "[ports] No free port found for ${label}."
        exit 1
      fi
      echo "[ports] I'm going to use port ${candidate} for ${label} instead."
      if [ "${LAB_AUTO_YES:-}" = "1" ]; then
        echo "[ports] LAB_AUTO_YES=1: using port ${candidate}."
        break
      fi
      answer=""
      while true; do
        if ! read -r -p "Continue with port ${candidate}? (yes/no): " answer; then
          echo ""
          echo "No answer received. Run the command in a terminal, or set LAB_AUTO_YES=1 to accept the proposed ports."
          exit 1
        fi
        case "${answer,,}" in
          y|yes) break 2 ;;
          n|no)  break ;;
          *)     echo "Please type yes or no." ;;
        esac
      done
    done
    port="${candidate}"
    echo "[ports] ${label} will use port ${port}."
  fi

  save_state "${key}" "${port}"
  printf -v "${key}" '%s' "${port}"
}

# Copy a config file, replacing every default lab port with the port actually in use.
# Placeholders first, so a change like 4317->4318 and 4318->4319 cannot chain.
render_config() {
  local src="$1" dst="$2" entry key def act
  local pass1=(-e '') pass2=(-e '')
  for entry in "${LAB_PORTS[@]}"; do
    key="${entry%%:*}"
    def="${entry##*:}"
    act="$(port_of "${key}")"
    if [ "${act}" != "${def}" ]; then
      pass1+=(-e "s/:${def}([^0-9]|\$)/:@@${key}@@\\1/g")
      pass2+=(-e "s/@@${key}@@/${act}/g")
      if grep -qE ":${def}([^0-9]|\$)" "${src}"; then
        echo "[ports] ${src##*/}: the running copy uses port ${act} instead of ${def}."
      fi
    fi
  done
  sed -E "${pass1[@]}" "${src}" | sed -E "${pass2[@]}" > "${dst}"
}

wait_http() {
  local url="$1" secs="$2" pid="${3:-}" i
  for (( i = 0; i < secs; i++ )); do
    if [ -n "${pid}" ] && ! kill -0 "${pid}" 2>/dev/null; then return 1; fi
    if curl -sf -o /dev/null "${url}"; then return 0; fi
    sleep 1
  done
  return 1
}

# True if the port is held by this pid (works for processes started by the current user).
port_owned_by() {
  local port="$1" pid="$2"
  command -v ss >/dev/null 2>&1 || { port_in_use "${port}"; return; }
  ss -ltnpH "sport = :${port}" 2>/dev/null | grep -q "pid=${pid},"
}

# wait_port <port> <seconds> [pid]: with a pid, the port must belong to that process,
# so another program already listening on the port cannot fake a successful start.
wait_port() {
  local port="$1" secs="$2" pid="${3:-}" i
  for (( i = 0; i < secs; i++ )); do
    if [ -n "${pid}" ]; then
      if ! kill -0 "${pid}" 2>/dev/null; then return 1; fi
      if port_owned_by "${port}" "${pid}"; then return 0; fi
    elif port_in_use "${port}"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# True if an apt/dpkg package is installed (or removed but its config files are left).
pkg_present() {
  command -v dpkg-query >/dev/null 2>&1 || return 1
  local status
  status="$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null || true)"
  [ -n "${status}" ] && [ "${status:1:1}" != "n" ]
}

# Stop a background process this script started, using workspace/<name>.pid.
# The process is only killed if its command line contains <owner_path>, so a stale
# PID file can never kill an unrelated process (e.g. another Prometheus on 9090).
stop_pid() {
  local name="$1" owner_path="$2" pid_file="${WORK_DIR}/$1.pid" pid
  [ -f "${pid_file}" ] || return 0
  pid="$(cat "${pid_file}")"
  if kill -0 "${pid}" 2>/dev/null && ps -p "${pid}" -o args= | grep -qF -- "${owner_path}"; then
    kill "${pid}" 2>/dev/null || true
    for _ in $(seq 1 15); do
      kill -0 "${pid}" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "${pid}" 2>/dev/null; then
      kill -9 "${pid}" 2>/dev/null || true
    fi
    echo "Stopped ${name} (pid ${pid})"
  else
    echo "${name}: not running (removed stale pid file)"
  fi
  rm -f "${pid_file}"
}

# Stop a systemd service if it exists and is running.
stop_service() {
  local svc="$1"
  command -v systemctl >/dev/null 2>&1 || return 0
  systemctl cat "${svc}.service" >/dev/null 2>&1 || return 0
  if systemctl is-active --quiet "${svc}"; then
    sudo systemctl stop "${svc}"
    echo "Stopped service ${svc}"
  else
    echo "${svc}: service not running"
  fi
}

# Prints "https" or "http" if OpenSearch answers on the port (401 = up, login required).
opensearch_scheme() {
  local code
  code="$(curl -sk -o /dev/null -w '%{http_code}' "https://localhost:$1" 2>/dev/null || true)"
  case "${code}" in 200|401) echo "https"; return 0 ;; esac
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:$1" 2>/dev/null || true)"
  case "${code}" in 200|401) echo "http"; return 0 ;; esac
  return 1
}

# ---------------------------------------------------------------------------
# Steps
# ---------------------------------------------------------------------------

step_clone_app() {
  echo "[1/7] Cloning and building spring-petclinic locally..."
  require_cmd git
  if [ ! -d "${APP_DIR}/.git" ]; then
    git clone https://github.com/spring-projects/spring-petclinic.git "${APP_DIR}"
  fi
  cd "${APP_DIR}"
  ./mvnw -DskipTests package

  echo "[2/7] Downloading OpenTelemetry Java Agent JAR..."
  curl -fsSL -L \
    "https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/latest/download/opentelemetry-javaagent.jar" \
    -o "${BIN_DIR}/opentelemetry-javaagent.jar"
  ls -lh "${BIN_DIR}/opentelemetry-javaagent.jar"

  next_step \
    "Install open-source Prometheus" \
    "./lab.sh install-prometheus" \
    "Prometheus prints 'ready' with its URL (default http://localhost:9090)"
}

# Render workspace/prometheus.yml from the starter and (re)start Prometheus on PROM_PORT.
start_prometheus() {
  stop_pid prometheus "${BIN_DIR}"
  choose_port PROM_PORT "Prometheus"
  render_config "${CFG_DIR}/prometheus.yml.starter" "${WORK_DIR}/prometheus.yml"
  "${BIN_DIR}/promtool" check config "${WORK_DIR}/prometheus.yml"

  nohup "${BIN_DIR}/prometheus" \
    --config.file="${WORK_DIR}/prometheus.yml" \
    --storage.tsdb.path="${WORK_DIR}/prom-data" \
    --web.listen-address="0.0.0.0:${PROM_PORT}" \
    > "${WORK_DIR}/prometheus.log" 2>&1 &
  local pid=$!
  echo "${pid}" > "${WORK_DIR}/prometheus.pid"

  # Checks our own process, so another Prometheus on another port can't fake a success.
  if ! wait_http "http://localhost:${PROM_PORT}/-/ready" 30 "${pid}"; then
    echo "Prometheus did not start. Last lines of ${WORK_DIR}/prometheus.log:"
    tail -n 20 "${WORK_DIR}/prometheus.log"
    exit 1
  fi
  echo "Prometheus is ready on http://localhost:${PROM_PORT} (pid ${pid})"
}

step_install_prometheus() {
  echo "Installing open-source Prometheus..."
  require_cmd curl
  require_cmd tar
  local arch
  arch="$(arch_suffix)"

  PROM_VERSION="2.55.1"
  TARBALL="prometheus-${PROM_VERSION}.linux-${arch}.tar.gz"
  curl -fsSL -L "https://github.com/prometheus/prometheus/releases/download/v${PROM_VERSION}/${TARBALL}" \
    -o "/tmp/${TARBALL}"
  tar -xzf "/tmp/${TARBALL}" -C "${BIN_DIR}"
  ln -sf "${BIN_DIR}/prometheus-${PROM_VERSION}.linux-${arch}/prometheus" "${BIN_DIR}/prometheus"
  ln -sf "${BIN_DIR}/prometheus-${PROM_VERSION}.linux-${arch}/promtool" "${BIN_DIR}/promtool"

  start_prometheus

  next_step \
    "Edit ${CFG_DIR}/prometheus.yml.starter to add a scrape target (use the DEFAULT ports), then reload" \
    "Edit the starter, run './lab.sh reload-prometheus', then './lab.sh install-grafana'" \
    "promtool check config passes and http://localhost:${PROM_PORT}/targets shows your scrape job"
}

step_reload_prometheus() {
  echo "Validating and restarting Prometheus with ${CFG_DIR}/prometheus.yml.starter..."
  start_prometheus
  next_step \
    "Install open-source Grafana" \
    "./lab.sh install-grafana" \
    "Grafana prints 'ready' with its URL (default http://localhost:3000)"
}

step_install_grafana() {
  echo "Installing open-source Grafana..."
  if ! command -v apt-get >/dev/null 2>&1; then
    echo "On non-APT systems, install Grafana OSS from https://grafana.com/grafana/download and start grafana-server."
    return 0
  fi

  if pkg_present grafana && [ "${LAB_INSTALLED_GRAFANA:-}" != "1" ]; then
    echo "Grafana is already installed on this machine (not by this lab)."
    echo "The lab uses it as it is and will not change, stop or uninstall it."
  else
    if [ "${LAB_INSTALLED_GRAFANA:-}" = "1" ]; then stop_service grafana-server; fi
    choose_port GRAFANA_PORT "Grafana"
    # Remember that the lab installed Grafana, so 'uninstall' removes it (and never a Grafana you had before).
    save_state "LAB_INSTALLED_GRAFANA" "1"

    sudo apt-get update -y
    sudo apt-get install -y apt-transport-https wget gnupg
    sudo mkdir -p /etc/apt/keyrings/
    wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor | sudo tee /etc/apt/keyrings/grafana.gpg >/dev/null
    echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" | sudo tee /etc/apt/sources.list.d/grafana.list >/dev/null
    sudo apt-get update -y
    sudo apt-get install -y grafana

    # Port via a systemd drop-in, so grafana.ini stays untouched.
    sudo mkdir -p /etc/systemd/system/grafana-server.service.d
    printf '[Service]\nEnvironment=GF_SERVER_HTTP_PORT=%s\n' "${GRAFANA_PORT}" \
      | sudo tee /etc/systemd/system/grafana-server.service.d/lab-port.conf >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable grafana-server
    sudo systemctl restart grafana-server
  fi

  local port
  port="$(port_of GRAFANA_PORT)"
  if wait_http "http://localhost:${port}/api/health" 60; then
    echo "Grafana is ready on http://localhost:${port} (first login: admin / admin)"
  else
    echo "Grafana is not answering on :${port} yet. Check: sudo journalctl -u grafana-server -n 30"
  fi
  setup_grafana
  next_step \
    "Install open-source Jaeger and OpenSearch" \
    "./lab.sh install-jaeger-opensearch" \
    "Jaeger and OpenSearch each print 'ready' with their URLs"
}

# write_grafana_files <dir>: Grafana provisioning for the lab, written to <dir>:
#   datasources/sre-lab.yaml  Prometheus data source (uid lab-prometheus) on the lab's port
#   dashboards/sre-lab.yaml   dashboard provider reading /var/lib/grafana/dashboards/sre-lab
#   sre-lab/*.json            dashboards from grafana/dashboards/, with the Jaeger URL filled in
write_grafana_files() {
  local dir="$1" prom jaeger f
  prom="$(port_of PROM_PORT)"
  jaeger="http://localhost:$(port_of JAEGER_UI_PORT)"
  mkdir -p "${dir}/datasources" "${dir}/dashboards" "${dir}/sre-lab"
  cat > "${dir}/datasources/sre-lab.yaml" << EOF
# Generated by lab.sh setup-grafana
apiVersion: 1
datasources:
  - name: Prometheus (SRE lab)
    uid: lab-prometheus
    type: prometheus
    access: proxy
    url: http://localhost:${prom}
    isDefault: false
    jsonData:
      timeInterval: 15s
EOF
  cat > "${dir}/dashboards/sre-lab.yaml" << 'EOF'
# Generated by lab.sh setup-grafana
apiVersion: 1
providers:
  - name: sre-lab
    folder: SRE Lab
    type: file
    allowUiUpdates: true
    options:
      path: /var/lib/grafana/dashboards/sre-lab
EOF
  for f in "${REPO_ROOT}"/../../grafana/dashboards/*.json; do
    [ -e "${f}" ] || continue
    sed "s|__JAEGER_URL__|${jaeger}|g" "${f}" > "${dir}/sre-lab/$(basename "${f}")"
  done
}

# Provision the Prometheus data source and the lab dashboards into the lab's Grafana.
setup_grafana() {
  local port tmp
  port="$(port_of GRAFANA_PORT)"
  if [ "${LAB_INSTALLED_GRAFANA:-}" != "1" ]; then
    echo "Grafana was not installed by this lab, so the lab does not change its configuration."
    echo "Add it by hand: Connections > Data sources > Prometheus, URL http://localhost:$(port_of PROM_PORT),"
    echo "then Dashboards > New > Import > upload ${REPO_ROOT}/../../grafana/dashboards/petclinic-red.json"
    return 0
  fi
  if [ -z "${PROM_PORT:-}" ]; then
    echo "Note: Prometheus has not been started by the lab yet; the data source uses port $(port_of PROM_PORT)."
    echo "      If Prometheus later gets another port, run './lab.sh setup-grafana' again."
  fi
  echo "Provisioning Grafana: Prometheus data source (http://localhost:$(port_of PROM_PORT)) and lab dashboards..."
  tmp="$(mktemp -d)"
  write_grafana_files "${tmp}"
  sudo install -d -m 0755 /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards /var/lib/grafana/dashboards/sre-lab
  sudo install -m 0644 "${tmp}/datasources/sre-lab.yaml" /etc/grafana/provisioning/datasources/sre-lab.yaml
  sudo install -m 0644 "${tmp}/dashboards/sre-lab.yaml" /etc/grafana/provisioning/dashboards/sre-lab.yaml
  sudo install -m 0644 "${tmp}"/sre-lab/*.json /var/lib/grafana/dashboards/sre-lab/
  rm -rf "${tmp}"
  sudo systemctl restart grafana-server
  if wait_http "http://localhost:${port}/api/health" 60; then
    echo "Grafana dashboard: http://localhost:${port}/d/petclinic-red  (folder 'SRE Lab')"
  else
    echo "Grafana is not answering on :${port}. Check: sudo journalctl -u grafana-server -n 30"
  fi
}

step_setup_grafana() {
  setup_grafana
  next_step \
    "Generate traffic, errors and a load spike, and watch them in Grafana" \
    "./student-lab.sh check, then ./student-lab.sh baseline / errors / cpu" \
    "The 'PetClinic - RED + JVM' dashboard shows the spikes within ~30s"
}

write_jaeger_config() {
  cat > "${WORK_DIR}/jaeger-config.yaml" << EOF
# Generated by lab.sh - Jaeger v2 all-in-one with in-memory storage.
# OTLP is moved off 4317/4318 so the OpenTelemetry Collector can use them.
# The Collector sends traces here: localhost:14317 (gRPC) / localhost:14318 (HTTP).
service:
  extensions: [jaeger_storage, jaeger_query]
  pipelines:
    traces:
      receivers: [otlp]
      processors: [batch]
      exporters: [jaeger_storage_exporter]
  telemetry:
    metrics:
      level: none
    logs:
      level: info

extensions:
  jaeger_storage:
    backends:
      memstore:
        memory:
          max_traces: 100000
  jaeger_query:
    storage:
      traces: memstore
    http:
      endpoint: 0.0.0.0:${JAEGER_UI_PORT}
    grpc:
      endpoint: 127.0.0.1:${JAEGER_QUERY_GRPC_PORT}

receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 127.0.0.1:${JAEGER_OTLP_GRPC_PORT}
      http:
        endpoint: 127.0.0.1:${JAEGER_OTLP_HTTP_PORT}

processors:
  batch:

exporters:
  jaeger_storage_exporter:
    trace_storage: memstore
EOF
}

install_jaeger() {
  echo "Installing open-source Jaeger..."
  require_cmd curl
  require_cmd tar
  local arch jaeger_dir jaeger_bin pid
  arch="$(arch_suffix)"
  JAEGER_VER="2.23.0"
  JAEGER_TAR="jaeger-${JAEGER_VER}-linux-${arch}.tar.gz"
  curl -fsSL -L "https://github.com/jaegertracing/jaeger/releases/download/v${JAEGER_VER}/${JAEGER_TAR}" \
    -o "/tmp/${JAEGER_TAR}"
  tar -xzf "/tmp/${JAEGER_TAR}" -C "${BIN_DIR}"
  jaeger_dir="${BIN_DIR}/jaeger-${JAEGER_VER}-linux-${arch}"
  jaeger_bin="${jaeger_dir}/jaeger"
  chmod +x "${jaeger_bin}"

  stop_pid jaeger "${BIN_DIR}"
  choose_port JAEGER_UI_PORT "Jaeger UI"
  choose_port JAEGER_QUERY_GRPC_PORT "Jaeger query gRPC"
  choose_port JAEGER_OTLP_GRPC_PORT "Jaeger OTLP gRPC (traces from the Collector)"
  choose_port JAEGER_OTLP_HTTP_PORT "Jaeger OTLP HTTP (traces from the Collector)"
  write_jaeger_config

  nohup "${jaeger_bin}" --config "${WORK_DIR}/jaeger-config.yaml" > "${WORK_DIR}/jaeger.log" 2>&1 &
  pid=$!
  echo "${pid}" > "${WORK_DIR}/jaeger.pid"
  if ! wait_http "http://localhost:${JAEGER_UI_PORT}" 30 "${pid}"; then
    echo "Jaeger did not start. Last lines of ${WORK_DIR}/jaeger.log:"
    tail -n 20 "${WORK_DIR}/jaeger.log"
    exit 1
  fi
  echo "Jaeger is ready: UI http://localhost:${JAEGER_UI_PORT}, OTLP gRPC localhost:${JAEGER_OTLP_GRPC_PORT}, OTLP HTTP localhost:${JAEGER_OTLP_HTTP_PORT} (pid ${pid})"
}

read_opensearch_password() {
  if [ -n "${OPENSEARCH_INITIAL_ADMIN_PASSWORD:-}" ]; then
    export OPENSEARCH_INITIAL_ADMIN_PASSWORD
    return 0
  fi
  echo "OpenSearch needs an admin password: at least 8 characters with an upper-case letter,"
  echo "a lower-case letter, a digit and a special character. The lab does not store it."
  local p1 p2
  while true; do
    if ! read -r -s -p "OpenSearch admin password: " p1; then echo; echo "No input received."; exit 1; fi
    echo
    if ! read -r -s -p "Repeat the password: " p2; then echo; echo "No input received."; exit 1; fi
    echo
    if [ "${p1}" != "${p2}" ]; then echo "The passwords do not match. Try again."; continue; fi
    if [ "${#p1}" -lt 8 ] || [[ ! "${p1}" =~ [A-Z] ]] || [[ ! "${p1}" =~ [a-z] ]] \
       || [[ ! "${p1}" =~ [0-9] ]] || [[ ! "${p1}" =~ [^A-Za-z0-9] ]]; then
      echo "Too weak. Use 8+ characters with upper-case, lower-case, a digit and a special character."
      continue
    fi
    break
  done
  export OPENSEARCH_INITIAL_ADMIN_PASSWORD="${p1}"
}

install_opensearch() {
  echo "Installing open-source OpenSearch..."
  if ! command -v apt-get >/dev/null 2>&1; then
    echo "Install OpenSearch 2.x from https://opensearch.org/downloads.html and start the service."
    return 0
  fi

  if pkg_present opensearch && [ "${LAB_INSTALLED_OPENSEARCH:-}" != "1" ]; then
    echo "OpenSearch is already installed on this machine (not by this lab)."
    echo "The lab uses it as it is and will not change, stop or uninstall it."
  else
    if [ "${LAB_INSTALLED_OPENSEARCH:-}" = "1" ]; then stop_service opensearch; fi
    choose_port OPENSEARCH_PORT "OpenSearch HTTP"
    choose_port OPENSEARCH_TRANSPORT_PORT "OpenSearch transport"
    if ! pkg_present opensearch; then read_opensearch_password; fi
    save_state "LAB_INSTALLED_OPENSEARCH" "1"

    sudo apt-get update -y
    sudo apt-get install -y lsb-release ca-certificates curl gnupg
    curl -fsSL https://artifacts.opensearch.org/publickeys/opensearch.pgp | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/opensearch-keyring.gpg
    echo "deb [signed-by=/usr/share/keyrings/opensearch-keyring.gpg] https://artifacts.opensearch.org/releases/bundle/opensearch/2.x/apt stable main" | sudo tee /etc/apt/sources.list.d/opensearch-2.x.list >/dev/null
    sudo apt-get update -y
    # --preserve-env passes the password without putting it on a command line (visible in 'ps').
    sudo --preserve-env=OPENSEARCH_INITIAL_ADMIN_PASSWORD apt-get install -y opensearch

    sudo sed -i -e '/^http\.port:/d' -e '/^transport\.port:/d' /etc/opensearch/opensearch.yml
    printf 'http.port: %s\ntransport.port: %s\n' "${OPENSEARCH_PORT}" "${OPENSEARCH_TRANSPORT_PORT}" \
      | sudo tee -a /etc/opensearch/opensearch.yml >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable opensearch
    sudo systemctl restart opensearch
  fi

  local port scheme="" i
  port="$(port_of OPENSEARCH_PORT)"
  echo "Waiting for OpenSearch on :${port} (can take a minute)..."
  for (( i = 0; i < 90; i++ )); do
    if scheme="$(opensearch_scheme "${port}")"; then break; fi
    sleep 1
  done
  if [ -n "${scheme}" ]; then
    echo "OpenSearch is ready on ${scheme}://localhost:${port}"
    if [ "${scheme}" = "https" ]; then
      echo "  It uses HTTPS with a self-signed certificate and a login: curl -sk -u admin:'<password>' https://localhost:${port}"
    fi
  else
    echo "OpenSearch is not answering on :${port} yet. Check: sudo journalctl -u opensearch -n 50"
  fi
}

step_install_jaeger() {
  install_jaeger
  next_step "Install OpenSearch" "./lab.sh install-opensearch" "OpenSearch prints 'ready' with its URL"
}

step_install_opensearch() {
  install_opensearch
  next_step \
    "Install OpenTelemetry Collector Contrib and configure pipelines" \
    "./lab.sh install-otel-collector" \
    "The Collector prints 'running' with its OTLP ports (default 4317 and 4318)"
}

step_install_jaeger_opensearch() {
  install_jaeger
  install_opensearch
  next_step \
    "Install OpenTelemetry Collector Contrib and configure pipelines" \
    "./lab.sh install-otel-collector" \
    "The Collector prints 'running' with its OTLP ports (default 4317 and 4318)"
}

# Render workspace/otelcol-config.yaml from the starter, validate it, and (re)start the Collector.
deploy_otel_config() {
  local mode="${OTELCOL_RUN_MODE:-}" bin out="${WORK_DIR}/otelcol-config.yaml" grpc http pid
  case "${mode}" in
    service) bin="$(command -v otelcol-contrib || echo /usr/bin/otelcol-contrib)" ;;
    binary)  bin="${BIN_DIR}/otelcol-contrib" ;;
    *) echo "The Collector is not installed yet. Run './lab.sh install-otel-collector' first."; exit 1 ;;
  esac
  grpc="$(port_of OTLP_GRPC_PORT)"
  http="$(port_of OTLP_HTTP_PORT)"

  render_config "${CFG_DIR}/otel-collector-config.yaml.starter" "${out}"
  echo "Validating the Collector config..."
  if ! "${bin}" validate --config="${out}"; then
    echo "The Collector config is invalid. Fix ${CFG_DIR}/otel-collector-config.yaml.starter and run './lab.sh reload-otel-collector'."
    exit 1
  fi

  if [ "${mode}" = "service" ]; then
    sudo install -m 0644 "${out}" /etc/otelcol-contrib/config.yaml
    sudo systemctl restart otelcol-contrib
    if ! wait_port "${http}" 20 || ! systemctl is-active --quiet otelcol-contrib; then
      echo "The Collector did not start. Last log lines:"
      sudo journalctl -u otelcol-contrib -n 30 --no-pager || true
      exit 1
    fi
  else
    stop_pid otelcol "${BIN_DIR}"
    # Ports may have been taken since the last start: check again, then re-render if one moved.
    choose_port OTLP_GRPC_PORT "Collector OTLP gRPC (receives from the app)"
    choose_port OTLP_HTTP_PORT "Collector OTLP HTTP (receives from the app)"
    if [ "${OTLP_GRPC_PORT}" != "${grpc}" ] || [ "${OTLP_HTTP_PORT}" != "${http}" ]; then
      grpc="${OTLP_GRPC_PORT}"; http="${OTLP_HTTP_PORT}"
      render_config "${CFG_DIR}/otel-collector-config.yaml.starter" "${out}"
    fi
    if port_in_use 8888; then
      echo "[ports] Warning: port 8888 (the Collector's own metrics) is in use; the Collector may fail to start."
    fi
    nohup "${bin}" --config="${out}" > "${WORK_DIR}/otelcol.log" 2>&1 &
    pid=$!
    echo "${pid}" > "${WORK_DIR}/otelcol.pid"
    if ! wait_port "${http}" 20 "${pid}"; then
      echo "The Collector did not start. Last lines of ${WORK_DIR}/otelcol.log:"
      tail -n 30 "${WORK_DIR}/otelcol.log"
      exit 1
    fi
  fi
  echo "The Collector is running (${mode}): OTLP gRPC :${grpc}, OTLP HTTP :${http}"
}

step_install_otel_collector() {
  echo "Installing OpenTelemetry Collector Contrib..."
  local arch mode="binary"
  arch="$(arch_suffix)"
  OTEL_VER="0.140.0"

  # 'service' = Debian package + systemd. 'binary' = plain process from workspace/bin
  # (no apt, LAB_OTELCOL_MODE=binary, or a Collector package that was not installed by the lab).
  if [ "${LAB_OTELCOL_MODE:-}" != "binary" ] && command -v apt-get >/dev/null 2>&1; then
    if pkg_present otelcol-contrib && [ "${LAB_INSTALLED_OTELCOL:-}" != "1" ]; then
      echo "otelcol-contrib is already installed on this machine (not by this lab)."
      echo "The lab leaves it alone and runs its own Collector from ${BIN_DIR} instead."
    else
      mode="service"
    fi
  fi

  stop_pid otelcol "${BIN_DIR}"
  if [ "${LAB_INSTALLED_OTELCOL:-}" = "1" ]; then stop_service otelcol-contrib; fi
  choose_port OTLP_GRPC_PORT "Collector OTLP gRPC (receives from the app)"
  choose_port OTLP_HTTP_PORT "Collector OTLP HTTP (receives from the app)"
  choose_port OTEL_PROM_EXPORTER_PORT "Collector Prometheus exporter (you add it in the hands-on task)"
  if port_in_use 8888; then
    echo "[ports] Warning: port 8888 (the Collector's own metrics) is in use; the Collector may fail to start."
  fi

  if [ "${mode}" = "service" ]; then
    save_state "LAB_INSTALLED_OTELCOL" "1"
    DEB_NAME="otelcol-contrib_${OTEL_VER}_linux_${arch}.deb"
    curl -fsSL -L "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTEL_VER}/${DEB_NAME}" \
      -o "/tmp/${DEB_NAME}"
    sudo dpkg -i "/tmp/${DEB_NAME}" || sudo apt-get -f install -y
  else
    TAR_NAME="otelcol-contrib_${OTEL_VER}_linux_${arch}.tar.gz"
    curl -fsSL -L "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTEL_VER}/${TAR_NAME}" \
      -o "/tmp/${TAR_NAME}"
    tar -xzf "/tmp/${TAR_NAME}" -C "${BIN_DIR}" otelcol-contrib
  fi
  save_state "OTELCOL_RUN_MODE" "${mode}"
  OTELCOL_RUN_MODE="${mode}"

  deploy_otel_config

  next_step \
    "Hands-on: add exporters to ${CFG_DIR}/otel-collector-config.yaml.starter (use the DEFAULT ports), then reload" \
    "Prometheus exporter 0.0.0.0:8889, OTLP to Jaeger localhost:14317, OpenSearch https://localhost:9200; then './lab.sh reload-otel-collector' and './lab.sh run-petclinic'" \
    "reload-otel-collector validates the config and prints 'running'"
}

step_reload_otel_collector() {
  echo "Validating and redeploying ${CFG_DIR}/otel-collector-config.yaml.starter..."
  deploy_otel_config
  next_step \
    "Start spring-petclinic with the OpenTelemetry Java agent" \
    "./lab.sh run-petclinic" \
    "spring-petclinic prints 'UP' with its URL (default http://localhost:8081)"
}

step_run_petclinic() {
  echo "Preparing to launch spring-petclinic with OpenTelemetry Java Agent..."
  JAR_PATH="$(find "${APP_DIR}/target" -name "spring-petclinic-*.jar" ! -name "*javadoc*" ! -name "*sources*" 2>/dev/null | head -n 1 || true)"
  if [ -z "${JAR_PATH}" ]; then
    echo "JAR not found. Building spring-petclinic..."
    (cd "${APP_DIR}" && ./mvnw -DskipTests package)
    JAR_PATH="$(find "${APP_DIR}/target" -name "spring-petclinic-*.jar" ! -name "*javadoc*" ! -name "*sources*" | head -n 1)"
  fi

  stop_pid petclinic "${APP_DIR}"
  choose_port APP_PORT "spring-petclinic"
  local otlp_http pid
  otlp_http="$(port_of OTLP_HTTP_PORT)"
  if ! port_in_use "${otlp_http}"; then
    echo "Warning: nothing is listening on the Collector port ${otlp_http}; telemetry will be lost until the Collector runs."
  fi

  # OTEL_METRIC_EXPORT_INTERVAL: metrics every 15s (agent default 60s), so spikes show up quickly.
  # logging.pattern.correlation prints the agent's trace_id/span_id in every log line,
  # so a line in petclinic.log can be matched to its trace in Jaeger.
  OTEL_SERVICE_NAME="spring-petclinic" \
  OTEL_TRACES_EXPORTER="otlp" \
  OTEL_METRICS_EXPORTER="otlp" \
  OTEL_LOGS_EXPORTER="otlp" \
  OTEL_EXPORTER_OTLP_ENDPOINT="http://localhost:${otlp_http}" \
  OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf" \
  OTEL_METRIC_EXPORT_INTERVAL="${OTEL_METRIC_EXPORT_INTERVAL:-15000}" \
  nohup java -Dserver.port="${APP_PORT}" \
    "-Dlogging.pattern.correlation=[trace_id=%X{trace_id:-} span_id=%X{span_id:-}] " \
    -javaagent:"${BIN_DIR}/opentelemetry-javaagent.jar" \
    -jar "${JAR_PATH}" > "${WORK_DIR}/petclinic.log" 2>&1 &
  pid=$!
  echo "${pid}" > "${WORK_DIR}/petclinic.pid"

  echo "Waiting for spring-petclinic on http://localhost:${APP_PORT}..."
  if wait_http "http://localhost:${APP_PORT}" 90 "${pid}"; then
    echo "spring-petclinic is UP at http://localhost:${APP_PORT} (sending OTLP to :${otlp_http})"
  else
    echo "spring-petclinic did not start. Last lines of ${WORK_DIR}/petclinic.log:"
    tail -n 30 "${WORK_DIR}/petclinic.log"
    exit 1
  fi

  curl -sf "http://localhost:${APP_PORT}/" >/dev/null || true
  curl -sf "http://localhost:${APP_PORT}/owners/find" >/dev/null || true

  next_step \
    "Generate traffic and verify metrics, traces and logs" \
    "Browse http://localhost:${APP_PORT}, then run './lab.sh status' for every URL" \
    "Metrics in Prometheus/Grafana, traces in Jaeger, logs in OpenSearch"
}

step_status() {
  local port scheme
  show() { printf '%-11s: %-5s %s\n' "$1" "$2" "$3"; }
  echo "=== Lab Status ==="

  if [ -n "${APP_PORT:-}" ]; then
    if curl -sf -o /dev/null "http://localhost:${APP_PORT}"; then show "PetClinic" "UP" "http://localhost:${APP_PORT}"; else show "PetClinic" "DOWN" "(port ${APP_PORT})"; fi
  else show "PetClinic" "-" "not started yet (./lab.sh run-petclinic)"; fi

  if [ -n "${PROM_PORT:-}" ]; then
    if curl -sf -o /dev/null "http://localhost:${PROM_PORT}/-/ready"; then show "Prometheus" "UP" "http://localhost:${PROM_PORT}"; else show "Prometheus" "DOWN" "(port ${PROM_PORT})"; fi
  else show "Prometheus" "-" "not started yet (./lab.sh install-prometheus or reload-prometheus)"; fi

  port="$(port_of GRAFANA_PORT)"
  if [ "${LAB_INSTALLED_GRAFANA:-}" != "1" ] && ! pkg_present grafana; then
    show "Grafana" "-" "not installed yet (./lab.sh install-grafana)"
  elif curl -sf -o /dev/null "http://localhost:${port}/api/health"; then show "Grafana" "UP" "http://localhost:${port}"
  else show "Grafana" "DOWN" "(port ${port})"; fi

  if [ -n "${JAEGER_UI_PORT:-}" ]; then
    if curl -sf -o /dev/null "http://localhost:${JAEGER_UI_PORT}"; then
      show "Jaeger" "UP" "http://localhost:${JAEGER_UI_PORT} (OTLP from Collector: :$(port_of JAEGER_OTLP_GRPC_PORT))"
    else show "Jaeger" "DOWN" "(port ${JAEGER_UI_PORT})"; fi
  else show "Jaeger" "-" "not started yet (./lab.sh install-jaeger)"; fi

  port="$(port_of OPENSEARCH_PORT)"
  if [ "${LAB_INSTALLED_OPENSEARCH:-}" != "1" ] && ! pkg_present opensearch; then
    show "OpenSearch" "-" "not installed yet (./lab.sh install-opensearch)"
  elif scheme="$(opensearch_scheme "${port}")"; then
    show "OpenSearch" "UP" "${scheme}://localhost:${port}$([ "${scheme}" = "https" ] && echo " (login required)")"
  else show "OpenSearch" "DOWN" "(port ${port})"; fi

  if [ -n "${OTELCOL_RUN_MODE:-}" ]; then
    if port_in_use "$(port_of OTLP_HTTP_PORT)"; then
      show "Collector" "UP" "OTLP gRPC :$(port_of OTLP_GRPC_PORT), HTTP :$(port_of OTLP_HTTP_PORT) (${OTELCOL_RUN_MODE})"
    else show "Collector" "DOWN" "(OTLP HTTP port $(port_of OTLP_HTTP_PORT))"; fi
  else show "Collector" "-" "not installed yet (./lab.sh install-otel-collector)"; fi

  next_step \
    "Run fault/traffic checks or inspect logs in ${WORK_DIR}" \
    "tail -n 30 ${WORK_DIR}/petclinic.log" \
    "Live HTTP requests and OTel agent startup logs are visible without fatal errors"
}

stop_all() {
  echo "Stopping lab processes..."
  stop_pid petclinic  "${APP_DIR}"
  stop_pid otelcol    "${BIN_DIR}"
  stop_pid jaeger     "${BIN_DIR}"
  stop_pid prometheus "${BIN_DIR}"
  # Only services this lab installed; a Grafana/OpenSearch you had before is left alone.
  if [ "${LAB_INSTALLED_OTELCOL:-}" = "1" ]; then stop_service otelcol-contrib; fi
  if [ "${LAB_INSTALLED_GRAFANA:-}" = "1" ]; then stop_service grafana-server; fi
  if [ "${LAB_INSTALLED_OPENSEARCH:-}" = "1" ]; then stop_service opensearch; fi
}

step_stop() {
  stop_all
  next_step \
    "Lab is stopped; installed tools and data are kept" \
    "Re-run the install steps to start again, or './lab.sh uninstall' to remove everything" \
    "'./lab.sh status' shows every service as DOWN"
}

# ---------------------------------------------------------------------------
# Uninstall: one tool, several tools, or everything
# ---------------------------------------------------------------------------
UNINSTALL_TOOLS=(petclinic prometheus grafana jaeger opensearch otel-collector)

# The plan, filled by plan_uninstall_* and carried out by step_uninstall.
U_PROCS=()      # "pidname" entries for stop_pid (owner path in U_PROC_OWNER)
U_PROC_OWNER=()
U_SERVICES=()   # systemd services to stop
U_PKGS=()       # apt packages to purge
U_SUDO_PATHS=() # system files/folders (removed with sudo)
U_PATHS=()      # lab files in workspace/ and /tmp
U_KEYS=()       # keys to drop from workspace/.lab_state
U_NOTES=()      # lines shown in the plan

u_add_path()      { local p; for p in "$@"; do if [ -e "${p}" ] || [ -L "${p}" ]; then U_PATHS+=("${p}"); fi; done; }
u_add_sudo_path() { local p; for p in "$@"; do if [ -e "${p}" ] || [ -L "${p}" ]; then U_SUDO_PATHS+=("${p}"); fi; done; }
u_add_proc()      { U_PROCS+=("$1"); U_PROC_OWNER+=("$2"); }

# Plan for an apt-installed tool: only if this lab installed it.
u_plan_apt_tool() {
  local label="$1" marker="$2" pkg="$3" service="$4"
  if [ "${!marker:-}" = "1" ]; then
    U_SERVICES+=("${service}")
    if pkg_present "${pkg}"; then U_PKGS+=("${pkg}"); fi
    U_KEYS+=("${marker}")
    return 0
  fi
  if pkg_present "${pkg}"; then
    U_NOTES+=("${label} is installed, but not by this lab, so it is kept.")
  else
    U_NOTES+=("${label} is not installed.")
  fi
  return 1
}

plan_uninstall_petclinic() {
  u_add_proc petclinic "${APP_DIR}"
  u_add_path "${APP_DIR}" "${BIN_DIR}/opentelemetry-javaagent.jar" \
             "${WORK_DIR}/petclinic.log" "${WORK_DIR}/petclinic.pid" "${WORK_DIR}/student-baseline"
  U_KEYS+=(APP_PORT)
}

plan_uninstall_prometheus() {
  u_add_proc prometheus "${BIN_DIR}"
  u_add_path "${BIN_DIR}"/prometheus-*.linux-* "${BIN_DIR}/prometheus" "${BIN_DIR}/promtool" \
             "${WORK_DIR}/prom-data" "${WORK_DIR}/prometheus.yml" "${WORK_DIR}/prometheus.log" \
             "${WORK_DIR}/prometheus.pid" /tmp/prometheus-*.linux-*.tar.gz
  U_KEYS+=(PROM_PORT)
}

plan_uninstall_jaeger() {
  u_add_proc jaeger "${BIN_DIR}"
  u_add_path "${BIN_DIR}"/jaeger-*-linux-* "${BIN_DIR}/jaeger" "${WORK_DIR}/jaeger-config.yaml" \
             "${WORK_DIR}/jaeger.log" "${WORK_DIR}/jaeger.pid" /tmp/jaeger-*-linux-*.tar.gz
  U_KEYS+=(JAEGER_UI_PORT JAEGER_QUERY_GRPC_PORT JAEGER_OTLP_GRPC_PORT JAEGER_OTLP_HTTP_PORT)
}

plan_uninstall_grafana() {
  if u_plan_apt_tool "Grafana" LAB_INSTALLED_GRAFANA grafana grafana-server; then
    u_add_sudo_path /etc/apt/sources.list.d/grafana.list /etc/apt/keyrings/grafana.gpg \
                    /etc/grafana /var/lib/grafana /var/log/grafana /etc/systemd/system/grafana-server.service.d
    U_KEYS+=(GRAFANA_PORT)
  fi
}

plan_uninstall_opensearch() {
  if u_plan_apt_tool "OpenSearch" LAB_INSTALLED_OPENSEARCH opensearch opensearch; then
    u_add_sudo_path /etc/apt/sources.list.d/opensearch-2.x.list /usr/share/keyrings/opensearch-keyring.gpg \
                    /etc/opensearch /var/lib/opensearch /var/log/opensearch
    U_KEYS+=(OPENSEARCH_PORT OPENSEARCH_TRANSPORT_PORT)
  fi
}

plan_uninstall_otel_collector() {
  # Debian package (service mode), if the lab installed it
  if [ "${LAB_INSTALLED_OTELCOL:-}" = "1" ]; then
    u_plan_apt_tool "The Collector package" LAB_INSTALLED_OTELCOL otelcol-contrib otelcol-contrib || true
    u_add_sudo_path /etc/otelcol-contrib
  elif pkg_present otelcol-contrib; then
    U_NOTES+=("The otelcol-contrib package is installed, but not by this lab, so it is kept.")
  fi
  # Plain process (binary mode)
  u_add_proc otelcol "${BIN_DIR}"
  u_add_path "${BIN_DIR}/otelcol-contrib" "${WORK_DIR}/otelcol-config.yaml" "${WORK_DIR}/otelcol.log" \
             "${WORK_DIR}/otelcol.pid" /tmp/otelcol-contrib_*.deb /tmp/otelcol-contrib_*.tar.gz
  U_KEYS+=(OTELCOL_RUN_MODE OTLP_GRPC_PORT OTLP_HTTP_PORT OTEL_PROM_EXPORTER_PORT)
}

uninstall_usage() {
  cat << 'EOF'
Usage: ./lab.sh uninstall <tool> [<tool> ...] [--yes]
       ./lab.sh uninstall all [--yes]

Tools:
  petclinic        the app: PetClinic clone/build, OTel Java agent, app log, student baseline
  prometheus       Prometheus binaries, data and config copy
  grafana          Grafana package, its apt repo/key, config, data (dashboards!) and logs
  jaeger           Jaeger binary and generated config (traces are in memory only)
  opensearch       OpenSearch package, its apt repo/key, config, data (stored logs!) and logs
  otel-collector   Collector package or binary, its config and logs
  all              everything above, plus the whole workspace/ folder

Every uninstall shows exactly what it will remove and asks for 'yes' first
(--yes skips the question). Tools installed before the lab are never removed.

Examples:
  ./lab.sh uninstall grafana
  ./lab.sh uninstall jaeger opensearch
  ./lab.sh uninstall all
EOF
}

# Show a path relative to the repo when it is inside it.
u_show() { local p="$1"; echo "${p#"${REPO_ROOT}/"}"; }

step_uninstall() {
  local confirm="" all="" tools=() arg t i
  for arg in "$@"; do
    case "${arg}" in
      --yes) confirm="--yes" ;;
      all) all=1 ;;
      collector|otelcol|otel-collector) tools+=(otel-collector) ;;
      app) tools+=(petclinic) ;;
      petclinic|prometheus|grafana|jaeger|opensearch) tools+=("${arg}") ;;
      "") ;;
      *) echo "Unknown tool: ${arg}"; echo ""; uninstall_usage; exit 1 ;;
    esac
  done
  if [ -n "${all}" ]; then tools=("${UNINSTALL_TOOLS[@]}"); fi
  if [ "${#tools[@]}" -eq 0 ]; then uninstall_usage; return 0; fi
  # de-duplicate, keep order
  local uniq=() seen=" "
  for t in "${tools[@]}"; do
    if [[ "${seen}" != *" ${t} "* ]]; then uniq+=("${t}"); seen+="${t} "; fi
  done
  tools=("${uniq[@]}")

  for t in "${tools[@]}"; do
    "plan_uninstall_${t//-/_}"
  done

  local label="${tools[*]}"
  if [ -n "${all}" ]; then label="all"; fi
  echo "=== ./lab.sh uninstall ${label} will ==="
  local stop_list=()
  for i in "${!U_PROCS[@]}"; do
    if [ -f "${WORK_DIR}/${U_PROCS[$i]}.pid" ]; then stop_list+=("${U_PROCS[$i]}"); fi
  done
  stop_list+=("${U_SERVICES[@]}")
  if [ "${#stop_list[@]}" -gt 0 ]; then echo "  - stop: ${stop_list[*]}"; fi
  if [ "${#U_PKGS[@]}" -gt 0 ]; then echo "  - purge apt packages: ${U_PKGS[*]}"; fi
  if [ "${#U_SUDO_PATHS[@]}" -gt 0 ]; then
    echo "  - delete system files (sudo):"
    printf '      %s\n' "${U_SUDO_PATHS[@]}"
  fi
  if [ -n "${all}" ]; then
    echo "  - delete the whole $(u_show "${WORK_DIR}")/ folder (binaries, PetClinic clone, data, logs, lab state)"
    echo "  - delete the lab's downloaded archives in /tmp"
  elif [ "${#U_PATHS[@]}" -gt 0 ]; then
    echo "  - delete lab files:"
    for i in "${U_PATHS[@]}"; do printf '      %s\n' "$(u_show "${i}")"; done
  fi
  for i in "${U_NOTES[@]}"; do echo "  Note: ${i}"; done
  if [ -n "${all}" ]; then
    echo "Kept: Java, git, curl/wget/gnupg and other apt prerequisites, and the ~/.m2 Maven cache."
  fi

  if [ "${#stop_list[@]}" -eq 0 ] && [ "${#U_PKGS[@]}" -eq 0 ] && [ "${#U_SUDO_PATHS[@]}" -eq 0 ] \
     && [ "${#U_PATHS[@]}" -eq 0 ] && [ -z "${all}" ]; then
    echo "  Nothing to remove."
    return 0
  fi
  echo ""

  if [ "${confirm}" != "--yes" ]; then
    local answer=""
    read -r -p "This cannot be undone. Type 'yes' to continue: " answer || true
    if [ "${answer}" != "yes" ]; then
      echo "Aborted. Nothing was removed."
      return 0
    fi
  fi

  for i in "${!U_PROCS[@]}"; do stop_pid "${U_PROCS[$i]}" "${U_PROC_OWNER[$i]}"; done
  for t in "${U_SERVICES[@]}"; do stop_service "${t}"; done

  if [ "${#U_PKGS[@]}" -gt 0 ]; then
    echo "Purging ${U_PKGS[*]}..."
    sudo apt-get purge -y "${U_PKGS[@]}"
  fi
  if [ "${#U_SUDO_PATHS[@]}" -gt 0 ]; then
    sudo rm -rf "${U_SUDO_PATHS[@]}"
  fi
  if [ "${#U_PKGS[@]}" -gt 0 ] || [ "${#U_SUDO_PATHS[@]}" -gt 0 ]; then
    if command -v systemctl >/dev/null 2>&1; then sudo systemctl daemon-reload || true; fi
  fi

  # Lab files: only ever inside workspace/ or the lab's archives in /tmp.
  for i in "${U_PATHS[@]}"; do
    case "${i}" in
      "${WORK_DIR}"/*|/tmp/prometheus-*|/tmp/jaeger-*|/tmp/otelcol-contrib_*) rm -rf "${i}" ;;
      *) echo "Refusing to delete unexpected path: ${i}" ;;
    esac
  done

  if [ -n "${all}" ]; then
    case "${WORK_DIR}" in
      "${REPO_ROOT}/workspace") rm -rf "${WORK_DIR}" ;;
      *) echo "Refusing to delete unexpected path: ${WORK_DIR}"; exit 1 ;;
    esac
    echo "Uninstall complete."
    next_step \
      "Start the lab again from scratch (optional)" \
      "./lab.sh install-all   (or one by one, starting with ./lab.sh clone-app)" \
      "'./lab.sh status' shows every component as not installed until you reinstall"
  else
    local key
    for key in "${U_KEYS[@]}"; do
      grep -v "^${key}=" "${STATE_FILE}" > "${STATE_FILE}.tmp" || true
      mv "${STATE_FILE}.tmp" "${STATE_FILE}"
    done
    echo "Uninstalled: ${tools[*]}"
    next_step \
      "Reinstall a tool whenever you need it" \
      "./lab.sh help lists the install command for each tool (petclinic: ./lab.sh clone-app)" \
      "'./lab.sh status' shows the removed tools as not installed"
  fi
}

# ---------------------------------------------------------------------------
# Install everything in one go
# ---------------------------------------------------------------------------
step_install_all() {
  echo "Installing every tool, one after the other. You may be asked about ports and the OpenSearch password."
  NEXT_STEP_QUIET=1
  ( step_clone_app )
  step_install_prometheus
  step_install_grafana
  install_jaeger
  install_opensearch
  step_install_otel_collector
  echo ""
  echo "All tools are installed."
  step_status
  NEXT_STEP_QUIET=""
  next_step \
    "Hands-on: add the exporters and the Prometheus scrape job (see README, 'Hands-on tasks')" \
    "Edit configs/otel-collector-config.yaml.starter and configs/prometheus.yml.starter, then './lab.sh reload-otel-collector', './lab.sh reload-prometheus' and './lab.sh run-petclinic'" \
    "'./student-lab.sh check' reports metrics, traces and logs as OK"
}

case "${1:-help}" in
  clone-app) step_clone_app ;;
  install-prometheus) step_install_prometheus ;;
  reload-prometheus) step_reload_prometheus ;;
  install-grafana) step_install_grafana ;;
  setup-grafana) step_setup_grafana ;;
  install-jaeger-opensearch) step_install_jaeger_opensearch ;;
  install-jaeger) step_install_jaeger ;;
  install-opensearch) step_install_opensearch ;;
  install-otel-collector) step_install_otel_collector ;;
  reload-otel-collector) step_reload_otel_collector ;;
  run-petclinic) step_run_petclinic ;;
  status) step_status ;;
  stop) step_stop ;;
  install-all) step_install_all ;;
  uninstall) shift; step_uninstall "$@" ;;
  *)
    cat << 'EOF'
Usage: ./lab.sh <command>

Commands:
  install-all               Install every tool below in one go (clone-app ... install-otel-collector)
  clone-app                 Clone spring-petclinic, build JAR, and download OTel Java agent
  install-prometheus        Install Prometheus binary and start it with the starter config
  reload-prometheus         Validate & restart Prometheus after editing prometheus.yml.starter
  install-grafana           Install open-source Grafana, start it and load the lab dashboard
  setup-grafana             (Re)load the Prometheus data source and lab dashboard into Grafana
  install-jaeger-opensearch Install Jaeger and OpenSearch (same as the two commands below)
  install-jaeger            Install and start Jaeger only
  install-opensearch        Install and start OpenSearch only
  install-otel-collector    Install OpenTelemetry Collector Contrib and apply the starter config
  reload-otel-collector     Validate & redeploy the Collector after editing its starter config
  run-petclinic             Start spring-petclinic + OTel agent (default port 8081)
  status                    Check health and URLs of lab services
  stop                      Stop all lab processes/services (keeps everything installed)
  uninstall <tool>... [--yes]  Remove one or more tools: petclinic, prometheus, grafana,
                            jaeger, opensearch, otel-collector (asks first)
  uninstall all [--yes]     Remove everything the lab installed, plus workspace/

Ports:
  Every command checks its ports first. If a default port (e.g. 9090) is busy, it proposes
  the next free one and asks yes/no; "no" proposes another. Choices are remembered.
  Always write the DEFAULT ports in configs/*.starter; the lab rewrites them in the
  running copies under workspace/ when a port was moved.
  LAB_AUTO_YES=1 ./lab.sh <command>   accept proposed ports without asking

Environment:
  OPENSEARCH_INITIAL_ADMIN_PASSWORD   OpenSearch admin password (asked for if not set)
  LAB_OTELCOL_MODE=binary             run the Collector from workspace/bin instead of apt/systemd
EOF
    ;;
esac
