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

save_state() {
  local key="$1" val="$2"
  grep -v "^${key}=" "${STATE_FILE}" > "${STATE_FILE}.tmp" || true
  echo "${key}=${val}" >> "${STATE_FILE}.tmp"
  mv "${STATE_FILE}.tmp" "${STATE_FILE}"
}

next_step() {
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
    "Install open-source Prometheus using real installation commands" \
    "./lab.sh install-prometheus" \
    "prometheus binary is installed and http://localhost:9090/-/ready returns ready"
}

step_install_prometheus() {
  echo "Installing open-source Prometheus..."
  require_cmd curl
  require_cmd tar
  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64) PROM_ARCH="amd64" ;;
    aarch64|arm64) PROM_ARCH="arm64" ;;
    *) echo "Unsupported arch: ${ARCH}"; exit 1 ;;
  esac

  PROM_VERSION="2.55.1"
  TARBALL="prometheus-${PROM_VERSION}.linux-${PROM_ARCH}.tar.gz"
  curl -fsSL -L "https://github.com/prometheus/prometheus/releases/download/v${PROM_VERSION}/${TARBALL}" \
    -o "/tmp/${TARBALL}"
  tar -xzf "/tmp/${TARBALL}" -C "${BIN_DIR}"
  ln -sf "${BIN_DIR}/prometheus-${PROM_VERSION}.linux-${PROM_ARCH}/prometheus" "${BIN_DIR}/prometheus"
  ln -sf "${BIN_DIR}/prometheus-${PROM_VERSION}.linux-${PROM_ARCH}/promtool" "${BIN_DIR}/promtool"

  "${BIN_DIR}/promtool" check config "${CFG_DIR}/prometheus.yml.starter"
  nohup "${BIN_DIR}/prometheus" \
    --config.file="${CFG_DIR}/prometheus.yml.starter" \
    --storage.tsdb.path="${WORK_DIR}/prom-data" \
    > "${WORK_DIR}/prometheus.log" 2>&1 &
  echo $! > "${WORK_DIR}/prometheus.pid"
  sleep 2
  curl -sf http://localhost:9090/-/ready

  next_step \
    "Manually edit ${CFG_DIR}/prometheus.yml.starter to add a scrape target, validate & restart Prometheus" \
    "Edit ${CFG_DIR}/prometheus.yml.starter, run './lab.sh reload-prometheus', then run './lab.sh install-grafana'" \
    "promtool check config passes and http://localhost:9090/targets shows your added scrape job"
}

step_reload_prometheus() {
  echo "Validating and restarting Prometheus with ${CFG_DIR}/prometheus.yml.starter..."
  "${BIN_DIR}/promtool" check config "${CFG_DIR}/prometheus.yml.starter"
  if [ -f "${WORK_DIR}/prometheus.pid" ]; then
    kill "$(cat "${WORK_DIR}/prometheus.pid")" 2>/dev/null || true
    sleep 1
  fi
  nohup "${BIN_DIR}/prometheus" \
    --config.file="${CFG_DIR}/prometheus.yml.starter" \
    --storage.tsdb.path="${WORK_DIR}/prom-data" \
    > "${WORK_DIR}/prometheus.log" 2>&1 &
  echo $! > "${WORK_DIR}/prometheus.pid"
  sleep 2
  curl -sf http://localhost:9090/-/ready
  next_step \
    "Install open-source Grafana" \
    "./lab.sh install-grafana" \
    "Grafana service/process is running and http://localhost:3000/api/health responds"
}

step_install_grafana() {
  echo "Installing open-source Grafana..."
  if command -v apt-get >/dev/null 2>&1; then
    # Remember that the lab installed Grafana, so 'uninstall' removes it (and never a Grafana you had before).
    pkg_present grafana || save_state "LAB_INSTALLED_GRAFANA" "1"
    sudo apt-get update -y
    sudo apt-get install -y apt-transport-https wget gnupg
    sudo mkdir -p /etc/apt/keyrings/
    wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor | sudo tee /etc/apt/keyrings/grafana.gpg >/dev/null
    echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" | sudo tee /etc/apt/sources.list.d/grafana.list >/dev/null
    sudo apt-get update -y
    sudo apt-get install -y grafana
    sudo systemctl daemon-reload
    sudo systemctl enable --now grafana-server
  else
    echo "On non-APT systems, install Grafana OSS from https://grafana.com/grafana/download and start grafana-server."
  fi
  sleep 2
  curl -sf http://localhost:3000/api/health || echo "Grafana may still be starting on :3000"
  next_step \
    "Install open-source Jaeger and OpenSearch" \
    "./lab.sh install-jaeger-opensearch" \
    "Jaeger responds on :16686 and OpenSearch responds on http://localhost:9200"
}

step_install_jaeger_opensearch() {
  echo "Installing open-source Jaeger..."
  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64) JAEGER_ARCH="linux-amd64" ;;
    aarch64|arm64) JAEGER_ARCH="linux-arm64" ;;
    *) echo "Unsupported arch: ${ARCH}"; exit 1 ;;
  esac
  JAEGER_VER="2.23.0"
  JAEGER_TAR="jaeger-${JAEGER_VER}-${JAEGER_ARCH}.tar.gz"
  curl -fsSL -L "https://github.com/jaegertracing/jaeger/releases/download/v${JAEGER_VER}/${JAEGER_TAR}" \
    -o "/tmp/${JAEGER_TAR}"
  tar -xzf "/tmp/${JAEGER_TAR}" -C "${BIN_DIR}"
  JAEGER_BIN="$(find "${BIN_DIR}" -maxdepth 2 -type f -name "jaeger*" ! -name "*.tar.gz" | head -n 1)"
  chmod +x "${JAEGER_BIN}"
  nohup "${JAEGER_BIN}" > "${WORK_DIR}/jaeger.log" 2>&1 &
  echo $! > "${WORK_DIR}/jaeger.pid"

  echo "Installing open-source OpenSearch..."
  if command -v apt-get >/dev/null 2>&1; then
    pkg_present opensearch || save_state "LAB_INSTALLED_OPENSEARCH" "1"
    sudo apt-get update -y
    sudo apt-get install -y lsb-release ca-certificates curl gnupg
    curl -fsSL https://artifacts.opensearch.org/publickeys/opensearch.pgp | sudo gpg --dearmor -o /usr/share/keyrings/opensearch-keyring.gpg
    echo "deb [signed-by=/usr/share/keyrings/opensearch-keyring.gpg] https://artifacts.opensearch.org/releases/bundle/opensearch/2.x/apt stable main" | sudo tee /etc/apt/sources.list.d/opensearch-2.x.list >/dev/null
    sudo apt-get update -y
    sudo env OPENSEARCH_INITIAL_ADMIN_PASSWORD="${OPENSEARCH_INITIAL_ADMIN_PASSWORD:-StrongLabPass#123}" apt-get install -y opensearch
    sudo systemctl daemon-reload
    sudo systemctl enable --now opensearch
  else
    echo "Install OpenSearch 2.x from https://opensearch.org/downloads.html and start the service."
  fi

  sleep 4
  curl -sf http://localhost:16686 >/dev/null && echo "Jaeger UI reachable on :16686" || echo "Check ${WORK_DIR}/jaeger.log"
  curl -sk http://localhost:9200 >/dev/null && echo "OpenSearch reachable on :9200" || echo "OpenSearch may still be booting on :9200"

  next_step \
    "Install OpenTelemetry Collector Contrib and configure pipelines" \
    "./lab.sh install-otel-collector" \
    "otelcol-contrib is installed and listening on OTLP ports 4317 and 4318"
}

step_install_otel_collector() {
  echo "Installing OpenTelemetry Collector Contrib..."
  ARCH="$(uname -m)"
  case "${ARCH}" in
    x86_64) OTEL_ARCH="linux_amd64" ;;
    aarch64|arm64) OTEL_ARCH="linux_arm64" ;;
    *) echo "Unsupported arch: ${ARCH}"; exit 1 ;;
  esac

  OTEL_VER="0.140.0"
  if command -v apt-get >/dev/null 2>&1; then
    pkg_present otelcol-contrib || save_state "LAB_INSTALLED_OTELCOL" "1"
    DEB_NAME="otelcol-contrib_${OTEL_VER}_${OTEL_ARCH}.deb"
    curl -fsSL -L "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTEL_VER}/${DEB_NAME}" \
      -o "/tmp/${DEB_NAME}"
    sudo dpkg -i "/tmp/${DEB_NAME}" || sudo apt-get -f install -y
    sudo cp "${CFG_DIR}/otel-collector-config.yaml.starter" /etc/otelcol-contrib/config.yaml
    sudo systemctl restart otelcol-contrib
    sudo systemctl status otelcol-contrib --no-pager || true
  else
    TAR_NAME="otelcol-contrib_${OTEL_VER}_${OTEL_ARCH}.tar.gz"
    curl -fsSL -L "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTEL_VER}/${TAR_NAME}" \
      -o "/tmp/${TAR_NAME}"
    tar -xzf "/tmp/${TAR_NAME}" -C "${BIN_DIR}"
    nohup "${BIN_DIR}/otelcol-contrib" --config="${CFG_DIR}/otel-collector-config.yaml.starter" \
      > "${WORK_DIR}/otelcol.log" 2>&1 &
    echo $! > "${WORK_DIR}/otelcol.pid"
  fi

  next_step \
    "Manually edit OTel Collector config & prometheus.yml.starter, then start spring-petclinic on your chosen port (default 8081)" \
    "Edit ${CFG_DIR}/otel-collector-config.yaml.starter (and /etc/otelcol-contrib/config.yaml if using systemd) + ${CFG_DIR}/prometheus.yml.starter, restart services, then run './lab.sh run-petclinic'" \
    "spring-petclinic starts on http://localhost:<PORT> (default 8081) and sends OTLP telemetry to :4318"
}

step_run_petclinic() {
  echo "Preparing to launch spring-petclinic with OpenTelemetry Java Agent..."
  JAR_PATH="$(find "${APP_DIR}/target" -name "spring-petclinic-*.jar" ! -name "*javadoc*" ! -name "*sources*" | head -n 1)"
  if [ -z "${JAR_PATH}" ]; then
    echo "JAR not found. Building spring-petclinic..."
    cd "${APP_DIR}" && ./mvnw -DskipTests package
    JAR_PATH="$(find "${APP_DIR}/target" -name "spring-petclinic-*.jar" ! -name "*javadoc*" ! -name "*sources*" | head -n 1)"
  fi

  local default_port="${APP_PORT:-8081}"
  local input_port=""
  read -r -p "Port 8080 is often in use. Enter port for spring-petclinic [${default_port}]: " input_port
  local chosen_port="${input_port:-$default_port}"
  save_state "APP_PORT" "${chosen_port}"

  OTEL_SERVICE_NAME="spring-petclinic" \
  OTEL_TRACES_EXPORTER="otlp" \
  OTEL_METRICS_EXPORTER="otlp" \
  OTEL_LOGS_EXPORTER="otlp" \
  OTEL_EXPORTER_OTLP_ENDPOINT="http://localhost:4318" \
  OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf" \
  nohup java -Dserver.port="${chosen_port}" \
    -javaagent:"${BIN_DIR}/opentelemetry-javaagent.jar" \
    -jar "${JAR_PATH}" > "${WORK_DIR}/petclinic.log" 2>&1 &
  echo $! > "${WORK_DIR}/petclinic.pid"

  echo "Waiting for spring-petclinic on http://localhost:${chosen_port}..."
  for _ in $(seq 1 30); do
    if curl -sf "http://localhost:${chosen_port}" >/dev/null; then
      echo "spring-petclinic is UP at http://localhost:${chosen_port}"
      break
    fi
    sleep 2
  done

  curl -sf "http://localhost:${chosen_port}/" >/dev/null || true
  curl -sf "http://localhost:${chosen_port}/owners/find" >/dev/null || true

  next_step \
    "Generate traffic on http://localhost:${chosen_port} and verify metrics in Prometheus/Grafana, traces in Jaeger, and logs in OpenSearch" \
    "Browse http://localhost:${chosen_port}, check :9090, :3000, :16686, and :9200, and run './lab.sh status'" \
    "Requests appear in petclinic.log, metrics appear in Prometheus, and traces/logs are visible in Jaeger/OpenSearch"
}

step_status() {
  echo "=== Lab Status ==="
  [ -n "${APP_PORT:-}" ] && echo "PetClinic URL : http://localhost:${APP_PORT}"
  curl -sf http://localhost:9090/-/ready >/dev/null && echo "Prometheus    : UP (:9090)" || echo "Prometheus    : DOWN"
  curl -sf http://localhost:3000/api/health >/dev/null && echo "Grafana       : UP (:3000)" || echo "Grafana       : DOWN"
  curl -sf http://localhost:16686 >/dev/null && echo "Jaeger        : UP (:16686)" || echo "Jaeger        : DOWN"
  curl -sk http://localhost:9200 >/dev/null && echo "OpenSearch    : UP (:9200)" || echo "OpenSearch    : DOWN"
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

step_uninstall() {
  local confirm="${1:-}"
  local pkgs=() files=() dirs=() candidates=()

  if [ "${LAB_INSTALLED_GRAFANA:-}" = "1" ]; then
    if pkg_present grafana; then pkgs+=(grafana); fi
    candidates+=(/etc/apt/sources.list.d/grafana.list /etc/apt/keyrings/grafana.gpg)
    dirs+=(/etc/grafana /var/lib/grafana /var/log/grafana)
  fi
  if [ "${LAB_INSTALLED_OPENSEARCH:-}" = "1" ]; then
    if pkg_present opensearch; then pkgs+=(opensearch); fi
    candidates+=(/etc/apt/sources.list.d/opensearch-2.x.list /usr/share/keyrings/opensearch-keyring.gpg)
    dirs+=(/etc/opensearch /var/lib/opensearch /var/log/opensearch)
  fi
  if [ "${LAB_INSTALLED_OTELCOL:-}" = "1" ]; then
    if pkg_present otelcol-contrib; then pkgs+=(otelcol-contrib); fi
    dirs+=(/etc/otelcol-contrib)
  fi
  for f in "${candidates[@]}"; do
    if [ -e "${f}" ]; then files+=("${f}"); fi
  done
  local existing_dirs=()
  for d in "${dirs[@]}"; do
    if [ -e "${d}" ]; then existing_dirs+=("${d}"); fi
  done

  echo "=== ./lab.sh uninstall will ==="
  echo "  - stop all lab processes and services"
  [ "${#pkgs[@]}" -gt 0 ]          && echo "  - purge apt packages        : ${pkgs[*]}"
  [ "${#files[@]}" -gt 0 ]         && echo "  - remove apt repos and keys : ${files[*]}"
  [ "${#existing_dirs[@]}" -gt 0 ] && echo "  - delete config/data/logs   : ${existing_dirs[*]}"
  echo "  - delete ${WORK_DIR}"
  echo "      (Prometheus/Jaeger/Collector binaries, PetClinic clone, Prometheus data, logs, lab state)"
  echo "  - delete downloaded archives in /tmp"
  echo "Kept: Java, git, curl/wget/gnupg and other apt prerequisites, ~/.m2 Maven cache, and any"
  echo "      Grafana/OpenSearch/Collector that was already installed before the lab."
  for p in grafana opensearch otelcol-contrib; do
    if pkg_present "${p}" && [[ " ${pkgs[*]} " != *" ${p} "* ]]; then
      echo "      -> ${p} is installed but was not installed by this lab, so it is kept."
    fi
  done
  echo ""

  if [ "${confirm}" != "--yes" ]; then
    local answer=""
    read -r -p "This cannot be undone. Type 'yes' to continue: " answer
    if [ "${answer}" != "yes" ]; then
      echo "Aborted. Nothing was removed."
      return 0
    fi
  fi

  stop_all

  if [ "${#pkgs[@]}" -gt 0 ]; then
    echo "Purging ${pkgs[*]}..."
    sudo apt-get purge -y "${pkgs[@]}"
  fi
  if [ "${#files[@]}" -gt 0 ]; then
    sudo rm -f "${files[@]}"
  fi
  if [ "${#existing_dirs[@]}" -gt 0 ]; then
    sudo rm -rf "${existing_dirs[@]}"
  fi
  if command -v systemctl >/dev/null 2>&1; then
    sudo systemctl daemon-reload || true
  fi

  rm -f /tmp/prometheus-*.linux-*.tar.gz /tmp/jaeger-*-linux-*.tar.gz \
        /tmp/otelcol-contrib_*.deb /tmp/otelcol-contrib_*.tar.gz

  case "${WORK_DIR}" in
    "${REPO_ROOT}/workspace") rm -rf "${WORK_DIR}" ;;
    *) echo "Refusing to delete unexpected path: ${WORK_DIR}"; exit 1 ;;
  esac

  echo "Uninstall complete."
  next_step \
    "Start the lab again from scratch (optional)" \
    "./lab.sh clone-app" \
    "'./lab.sh status' shows every service as DOWN until you reinstall"
}

case "${1:-help}" in
  clone-app) step_clone_app ;;
  install-prometheus) step_install_prometheus ;;
  reload-prometheus) step_reload_prometheus ;;
  install-grafana) step_install_grafana ;;
  install-jaeger-opensearch) step_install_jaeger_opensearch ;;
  install-otel-collector) step_install_otel_collector ;;
  run-petclinic) step_run_petclinic ;;
  status) step_status ;;
  stop) step_stop ;;
  uninstall) step_uninstall "${2:-}" ;;
  *)
    cat << 'EOF'
Usage: ./lab.sh <command>

Commands:
  clone-app                 Clone spring-petclinic, build JAR, and download OTel Java agent
  install-prometheus        Install Prometheus binary and start with starter config
  reload-prometheus         Validate & restart Prometheus after manual prometheus.yml edits
  install-grafana           Install open-source Grafana and start service
  install-jaeger-opensearch Install Jaeger binary and OpenSearch package
  install-otel-collector    Install OpenTelemetry Collector Contrib and apply starter config
  run-petclinic             Prompt for port (default 8081) and start spring-petclinic + OTel agent
  status                    Check health of lab services
  stop                      Stop all lab processes/services (keeps everything installed)
  uninstall [--yes]         Stop the lab and remove everything it installed (asks first)
EOF
    ;;
esac
