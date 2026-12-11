#!/usr/bin/env bash
# lab.sh - guided runner for the SRE OpenTelemetry hands-on lab.
#
# Runs Spring PetClinic with the OpenTelemetry Java agent, an OTel Collector, Prometheus
# and Jaeger as plain processes (no Docker). Everything is downloaded into workspace/.
# Every command ends by printing the NEXT STEP. Run `./lab.sh help` to see all commands.
set -euo pipefail

LAB_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
WS="$LAB_DIR/workspace"
BIN="$WS/bin"
CFG="$WS/configs"
LOGS="$WS/logs"
RUN="$WS/run"
DATA="$WS/data"
STATE="$WS/.lab_state"
APP_DIR="$WS/spring-petclinic"

# Pinned versions (override with env vars, e.g. PROM_VERSION=3.17.0 ./lab.sh install).
PROM_VERSION="${PROM_VERSION:-3.17.0}"
OTELCOL_VERSION="${OTELCOL_VERSION:-0.167.0}"
JAEGER_VERSION="${JAEGER_VERSION:-2.23.0}"
OTEL_JAVA_AGENT_VERSION="${OTEL_JAVA_AGENT_VERSION:-2.34.0}"
PETCLINIC_REPO="${PETCLINIC_REPO:-https://github.com/spring-projects/spring-petclinic.git}"

# Address the web UIs (PetClinic, Prometheus, Jaeger) listen on. Use 0.0.0.0 to reach
# them from another machine, e.g. when the lab runs in a VM: LAB_BIND=0.0.0.0 ./lab.sh start
LAB_BIND="${LAB_BIND:-127.0.0.1}"

# Fixed ports. They also appear in the config files students edit.
OTLP_GRPC_PORT=4317
OTLP_HTTP_PORT=4318
COLLECTOR_TELEMETRY_PORT=8888
COLLECTOR_PROM_PORT=8889
JAEGER_OTLP_PORT=14317
JAEGER_UI_PORT=16686
JAEGER_GRPC_PORT=16685

STEPS=(setup install configs check start traffic verify incident)
CMD="${1:-help}"

# ---------------------------------------------------------------- output helpers
if [ -t 1 ]; then
  BOLD=$'\e[1m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RED=$'\e[31m'; CYAN=$'\e[36m'; RESET=$'\e[0m'
else
  BOLD=''; GREEN=''; YELLOW=''; RED=''; CYAN=''; RESET=''
fi
header() { printf '\n%s=== %s ===%s\n' "$BOLD" "$*" "$RESET"; }
say()    { printf '  %s\n' "$*"; }
ok()     { printf '  %s[ok]%s %s\n' "$GREEN" "$RESET" "$*"; }
warn()   { printf '  %s[!!]%s %s\n' "$YELLOW" "$RESET" "$*"; }
bad()    { printf '  %s[XX]%s %s\n' "$RED" "$RESET" "$*"; }
die()    { printf '\n%sERROR:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
run()    { printf '  %s$ %s%s\n' "$CYAN" "$*" "$RESET"; "$@"; }

# ---------------------------------------------------------------- state (.lab_state)
state_get() {
  [ -f "$STATE" ] || return 0
  sed -n "s/^$1=//p" "$STATE" | tail -n 1
}
state_set() {
  mkdir -p "$WS"
  touch "$STATE"
  { grep -v "^$1=" "$STATE" || true; printf '%s=%s\n' "$1" "$2"; } > "$STATE.tmp"
  mv "$STATE.tmp" "$STATE"
}
mark_done() { state_set "DONE_$1" "$(date '+%Y-%m-%dT%H:%M:%S')"; }
is_done()   { [ -n "$(state_get "DONE_$1")" ]; }
require()   { is_done "$1" || die "Step '$1' is not done yet. Run: ./lab.sh $1"; }

app_port()  { state_get APP_PORT; }
prom_port() { state_get PROM_PORT; }
service_name() {
  local n=""
  [ -f "$CFG/petclinic-otel.env" ] && n="$(sed -n 's/^OTEL_SERVICE_NAME=//p' "$CFG/petclinic-otel.env" | tail -n 1 | tr -d '"'"'")"
  printf '%s' "${n:-petclinic}"
}

# ---------------------------------------------------------------- NEXT STEP (printed on every exit)
stack_running() { running app && running otelcol && running prometheus && running jaeger; }

next_step() {
  local rc="$1" msg="" s
  if [ "$rc" -ne 0 ]; then
    msg="Fix the problem shown above, then run again:  ./lab.sh $CMD
           Need detail? ./lab.sh logs <app|otelcol|prometheus|jaeger>   Progress: ./lab.sh status"
  else
    for s in "${STEPS[@]}"; do
      is_done "$s" && continue
      case "$s" in
        setup)    msg="./lab.sh setup     - check prerequisites and choose the app port" ;;
        install)  msg="./lab.sh install   - download Prometheus, the Collector, Jaeger and the Java agent, and build PetClinic" ;;
        configs)  msg="./lab.sh configs   - copy the starter configs into workspace/configs/" ;;
        check)    msg="Edit workspace/configs/prometheus.yml and workspace/configs/otel-collector-config.yaml
           as described in exercises/01-install-and-configs.md (Parts 2-4), then run:  ./lab.sh check" ;;
        start)    msg="./lab.sh start     - start Jaeger, the Collector, Prometheus and PetClinic" ;;
        traffic)  msg="./lab.sh traffic   - send normal traffic to PetClinic so there is something to observe" ;;
        verify)   msg="./lab.sh verify    - check RED metrics, traces and logs (exercises/02-red-traces-logs-alerts.md, Parts 1-3)" ;;
        incident) msg="Write the alert rules in workspace/configs/alert-rules.yml (exercises/02, Part 4),
           run ./lab.sh reload, then run the incident drill:  ./lab.sh incident" ;;
      esac
      if is_done start && ! stack_running && [[ " traffic verify incident " == *" $s "* ]]; then
        msg="The lab is not running. Start it again:  ./lab.sh start   (then continue with: ./lab.sh $s)"
      fi
      break
    done
    if [ -z "$msg" ]; then
      msg="All steps complete. Answer the debrief questions in exercises/02-red-traces-logs-alerts.md (Part 6),
           then shut everything down:  ./lab.sh stop"
      [ "$CMD" = "stop" ] && msg="Lab finished and stopped. Start over with ./lab.sh reset, or resume with ./lab.sh start"
    fi
  fi
  printf '\n%s------------------------------------------------------------------------%s\n' "$BOLD" "$RESET"
  printf '%sNEXT STEP:%s %s\n' "$BOLD$GREEN" "$RESET" "$msg"
}
trap 'next_step $?' EXIT

# ---------------------------------------------------------------- helpers
port_busy() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

first_free_port() {
  local p
  for p in "$@"; do port_busy "$p" || { printf '%s' "$p"; return 0; }; done
  return 1
}

detect_platform() {
  case "$(uname -s)" in
    Linux)  OS=linux ;;
    Darwin) OS=darwin ;;
    *) die "Unsupported OS $(uname -s). Use Linux or macOS (on Windows, use WSL2)." ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64)  ARCH=amd64 ;;
    aarch64|arm64) ARCH=arm64 ;;
    *) die "Unsupported CPU architecture $(uname -m)." ;;
  esac
}

java_major() {
  local v
  v="$(java -version 2>&1 | sed -n 's/.*version "\([^"]*\)".*/\1/p' | head -n 1)"
  case "$v" in 1.*) v="${v#1.}" ;; esac
  printf '%s' "${v%%.*}"
}

download() {  # download <url> <dest>
  local url="$1" dest="$2"
  if [ -s "$dest" ]; then ok "Already downloaded: ${dest#"$LAB_DIR"/}"; return 0; fi
  run curl -fL --retry 3 --progress-bar -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
}

pidfile() { printf '%s/%s.pid' "$RUN" "$1"; }
running() {
  local f; f="$(pidfile "$1")"
  [ -f "$f" ] && kill -0 "$(cat "$f")" 2>/dev/null
}

wait_for() {  # wait_for <name> <seconds> <command...>
  local name="$1" secs="$2"; shift 2
  local end=$(( $(date +%s) + secs ))
  printf '  waiting for %s ' "$name"
  until "$@" >/dev/null 2>&1; do
    if ! running "$name"; then echo; die "$name exited during startup. See: ./lab.sh logs $name"; fi
    if [ "$(date +%s)" -ge "$end" ]; then echo; die "$name did not become ready within ${secs}s. See: ./lab.sh logs $name"; fi
    printf '.'; sleep 2
  done
  # A stale process on the same port could answer the probe; make sure OURS is still alive.
  sleep 1
  running "$name" || { echo; die "$name exited right after starting. See: ./lab.sh logs $name"; }
  echo " ready"
}

wait_ports_free() {  # wait_ports_free <name> <port...>: up to 15s for ports to be released
  local name="$1" p i; shift
  for p in "$@"; do
    for i in $(seq 1 15); do port_busy "$p" || break; sleep 1; done
    port_busy "$p" && die "Port $p is still in use after stopping $name. Find the owner: ss -ltnp 'sport = :$p'"
  done
  return 0
}

app_jar() {
  find "$APP_DIR/target" -maxdepth 1 -name 'spring-petclinic-*.jar' ! -name '*sources*' ! -name '*javadoc*' 2>/dev/null | head -n 1
}

prom_query() {  # prints the first value of an instant query, or nothing
  curl -fsS --max-time 10 "http://127.0.0.1:$(prom_port)/api/v1/query" --data-urlencode "query=$1" 2>/dev/null \
    | sed -n 's/.*"value":\[[^,]*,"\([^"]*\)"\].*/\1/p' | head -n 1 || true
}

is_number()   { [[ "$1" =~ ^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]]; }
is_positive() { is_number "$1" && awk -v v="$1" 'BEGIN { exit !(v > 0) }'; }
fmt_num() { awk -v v="$1" -v f="$2" 'BEGIN { if (v == "" || v == "NaN") print "n/a"; else printf f, v }'; }

http_code() { curl -s -o /dev/null --max-time 15 -w '%{http_code}' "$1" || true; }

# ---------------------------------------------------------------- commands
cmd_help() {
  cat <<EOF
${BOLD}SRE OpenTelemetry hands-on lab${RESET}  (Spring PetClinic + OTel Java agent -> Collector -> Prometheus / Jaeger / log file)

Lab steps, in order:
  ./lab.sh setup        Check prerequisites, choose the app port, create workspace/
  ./lab.sh install      Download Prometheus, OTel Collector, Jaeger, OTel Java agent; clone + build PetClinic
  ./lab.sh configs      Copy starter configs to workspace/configs/ for you to edit by hand
  ./lab.sh check        Validate your edited configs (promtool + otelcol validate)
  ./lab.sh start        Start Jaeger, the Collector, Prometheus and PetClinic
  ./lab.sh traffic [S]  Send normal traffic to PetClinic for S seconds (default 60, ~5 req/s)
  ./lab.sh verify       Check RED metrics, traces and trace-correlated logs
  ./lab.sh incident [S] Incident drill: S seconds of failing requests (default 180) - watch the alert fire

Anytime:
  ./lab.sh status       Progress, running processes and URLs
  ./lab.sh reload       Re-validate configs, reload Prometheus and restart the Collector
  ./lab.sh logs <name>  Follow a log: app | otelcol | prometheus | jaeger
  ./lab.sh stop         Stop everything
  ./lab.sh reset        Stop and clear progress + edited configs (keeps downloads). --all deletes workspace/

Guides: exercises/01-install-and-configs.md, exercises/02-red-traces-logs-alerts.md
EOF
}

cmd_setup() {
  header "Step 1/8: setup - prerequisites and ports"
  detect_platform
  ok "Platform: $OS/$ARCH"

  local missing=0 t
  for t in java curl tar git; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t found"; else bad "$t is not installed"; missing=1; fi
  done
  [ "$missing" -eq 0 ] || die "Install the missing tools above, then re-run ./lab.sh setup."

  local jv; jv="$(java_major)"
  if [ -z "$jv" ] || [ "$jv" -lt 17 ]; then
    die "Java 17 or newer is required (found: ${jv:-unknown}). Install a JDK 17+ (e.g. Temurin) and re-run."
  fi
  ok "Java $jv (17+ required)"

  # App port: env var > saved value > ask (suggest a free one).
  local port="${APP_PORT:-$(app_port)}" suggest
  if [ -z "$port" ]; then
    suggest="$(first_free_port 8080 8081 8082 8083 8090 9966 18080)" || suggest=""
    if [ -t 0 ]; then
      read -r -p "  Port for PetClinic [${suggest}]: " port
    fi
    port="${port:-$suggest}"
  fi
  [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] \
    || die "Invalid app port '$port'. Use a number between 1024 and 65535, e.g. APP_PORT=8081 ./lab.sh setup"
  if port_busy "$port" && ! running app; then
    die "Port $port is already in use. Pick another, e.g. APP_PORT=8081 ./lab.sh setup"
  fi
  state_set APP_PORT "$port"
  ok "PetClinic will listen on port $port"

  local pport="${PROM_PORT:-$(prom_port)}"
  if [ -z "$pport" ]; then
    pport="$(first_free_port 9090 9091 9092 9093 19090)" || die "No free port for Prometheus (tried 9090-9093, 19090)."
  fi
  state_set PROM_PORT "$pport"
  if [ "$pport" = "9090" ]; then ok "Prometheus will listen on port 9090"
  else warn "Port 9090 is busy, so Prometheus will listen on port $pport instead"; fi

  local p busy=0
  for p in $OTLP_GRPC_PORT $OTLP_HTTP_PORT $COLLECTOR_TELEMETRY_PORT $COLLECTOR_PROM_PORT $JAEGER_OTLP_PORT $JAEGER_UI_PORT $JAEGER_GRPC_PORT; do
    if port_busy "$p" && ! stack_running; then warn "Port $p is in use. Stop whatever uses it before ./lab.sh start"; busy=1; fi
  done
  [ "$busy" -eq 0 ] && ok "Ports 4317, 4318, 8888, 8889, 14317, 16685 and 16686 are free"

  mkdir -p "$BIN" "$CFG" "$LOGS" "$RUN" "$DATA"
  state_set OS "$OS"; state_set ARCH "$ARCH"
  ok "Workspace ready: workspace/ (state saved in workspace/.lab_state)"
  mark_done setup
}

cmd_install() {
  require setup
  header "Step 2/8: install - binaries, Java agent and PetClinic"
  detect_platform
  mkdir -p "$BIN"
  local tmp; tmp="$(mktemp -d)"

  say "Prometheus $PROM_VERSION"
  if [ -x "$BIN/prometheus" ] && [ -x "$BIN/promtool" ]; then ok "Already installed"
  else
    download "https://github.com/prometheus/prometheus/releases/download/v${PROM_VERSION}/prometheus-${PROM_VERSION}.${OS}-${ARCH}.tar.gz" "$tmp/prom.tgz"
    tar -xzf "$tmp/prom.tgz" -C "$tmp"
    cp "$tmp/prometheus-${PROM_VERSION}.${OS}-${ARCH}/prometheus" "$tmp/prometheus-${PROM_VERSION}.${OS}-${ARCH}/promtool" "$BIN/"
    ok "Installed bin/prometheus and bin/promtool"
  fi

  say "OpenTelemetry Collector (contrib) $OTELCOL_VERSION"
  if [ -x "$BIN/otelcol-contrib" ]; then ok "Already installed"
  else
    download "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTELCOL_VERSION}/otelcol-contrib_${OTELCOL_VERSION}_${OS}_${ARCH}.tar.gz" "$tmp/otelcol.tgz"
    tar -xzf "$tmp/otelcol.tgz" -C "$tmp" otelcol-contrib
    cp "$tmp/otelcol-contrib" "$BIN/"
    ok "Installed bin/otelcol-contrib"
  fi

  say "Jaeger $JAEGER_VERSION"
  if [ -x "$BIN/jaeger" ]; then ok "Already installed"
  else
    download "https://github.com/jaegertracing/jaeger/releases/download/v${JAEGER_VERSION}/jaeger-${JAEGER_VERSION}-${OS}-${ARCH}.tar.gz" "$tmp/jaeger.tgz"
    tar -xzf "$tmp/jaeger.tgz" -C "$tmp"
    cp "$(find "$tmp" -type f -name jaeger -perm -u+x | head -n 1)" "$BIN/jaeger"
    ok "Installed bin/jaeger"
  fi

  say "OpenTelemetry Java agent $OTEL_JAVA_AGENT_VERSION"
  download "https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/download/v${OTEL_JAVA_AGENT_VERSION}/opentelemetry-javaagent.jar" "$BIN/opentelemetry-javaagent.jar"
  rm -rf "$tmp"

  say "Spring PetClinic"
  if [ -d "$APP_DIR/.git" ]; then ok "Already cloned: workspace/spring-petclinic"
  else run git clone --depth 1 "$PETCLINIC_REPO" "$APP_DIR"; fi
  if [ -n "$(app_jar)" ]; then ok "Already built: ${APP_DIR#"$LAB_DIR"/}/target/$(basename "$(app_jar)")"
  else
    say "Building with Maven (first build downloads dependencies, a few minutes)..."
    (cd "$APP_DIR" && run ./mvnw -B -q -DskipTests package) || die "PetClinic build failed. Check the Maven output above."
    [ -n "$(app_jar)" ] || die "Build finished but no jar found in workspace/spring-petclinic/target/."
    ok "Built ${APP_DIR#"$LAB_DIR"/}/target/$(basename "$(app_jar)")"
  fi
  state_set PETCLINIC_COMMIT "$(git -C "$APP_DIR" rev-parse --short HEAD)"

  header "Installed"
  "$BIN/prometheus" --version 2>&1 | head -n 1 | sed 's/^/  /'
  "$BIN/otelcol-contrib" --version 2>&1 | head -n 1 | sed 's/^/  /'
  say "jaeger $JAEGER_VERSION, opentelemetry-javaagent $OTEL_JAVA_AGENT_VERSION, spring-petclinic @ $(state_get PETCLINIC_COMMIT)"
  mark_done install
}

write_jaeger_config() {
  # Jaeger is not part of the exercise, so its config is generated, not edited by students.
  cat > "$CFG/jaeger-config.yaml" <<EOF
# Generated by lab.sh - Jaeger v2 all-in-one with in-memory storage.
# OTLP gRPC moves to :${JAEGER_OTLP_PORT} so the OTel Collector can own :${OTLP_GRPC_PORT}/:${OTLP_HTTP_PORT}.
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
extensions:
  jaeger_query:
    storage:
      traces: memstore
    http:
      endpoint: ${LAB_BIND}:${JAEGER_UI_PORT}
    grpc:
      endpoint: 127.0.0.1:${JAEGER_GRPC_PORT}
  jaeger_storage:
    backends:
      memstore:
        memory:
          max_traces: 50000
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 127.0.0.1:${JAEGER_OTLP_PORT}
processors:
  batch: {}
exporters:
  jaeger_storage_exporter:
    trace_storage: memstore
EOF
}

cmd_configs() {
  require install
  header "Step 3/8: configs - starter files for you to edit"
  mkdir -p "$CFG"
  local force=0; [ "${2:-}" = "--force" ] && force=1
  local src dst
  for pair in "prometheus.yml.starter:prometheus.yml" \
              "otel-collector-config.yaml.starter:otel-collector-config.yaml" \
              "petclinic-otel.env.example:petclinic-otel.env"; do
    src="$LAB_DIR/configs/${pair%%:*}"; dst="$CFG/${pair#*:}"
    if [ -f "$dst" ] && [ "$force" -eq 0 ]; then
      ok "Kept your edited workspace/configs/${pair#*:} (use ./lab.sh configs --force to start over)"
    else
      cp "$src" "$dst"; ok "Copied configs/${pair%%:*} -> workspace/configs/${pair#*:}"
    fi
  done
  sed -i.bak "s/^APP_PORT=.*/APP_PORT=$(app_port)/" "$CFG/petclinic-otel.env" && rm -f "$CFG/petclinic-otel.env.bak"
  ok "Set APP_PORT=$(app_port) in workspace/configs/petclinic-otel.env"

  if [ ! -f "$CFG/alert-rules.yml" ] || [ "$force" -eq 1 ]; then
    cat > "$CFG/alert-rules.yml" <<'EOF'
# Prometheus alert rules - you write these in exercises/02-red-traces-logs-alerts.md (Part 4).
# After editing, apply them with: ./lab.sh reload
groups: []
EOF
    ok "Created an empty workspace/configs/alert-rules.yml"
  fi
  write_jaeger_config
  ok "Generated workspace/configs/jaeger-config.yaml (no edits needed)"

  header "Your turn"
  say "Open exercises/01-install-and-configs.md and follow Parts 2-4. You will edit:"
  say "  workspace/configs/prometheus.yml              - add the scrape job for the Collector"
  say "  workspace/configs/otel-collector-config.yaml  - wire up the traces, metrics and logs pipelines"
  say "  workspace/configs/petclinic-otel.env          - review the Java agent settings"
  mark_done configs
}

validate_configs() {  # returns non-zero if anything is wrong
  local fail=0 col="$CFG/otel-collector-config.yaml" prom="$CFG/prometheus.yml" env="$CFG/petclinic-otel.env"
  local cfgfile
  for cfgfile in "$col" "$prom" "$env"; do
    [ -f "$cfgfile" ] || { bad "Missing ${cfgfile#"$LAB_DIR"/}. Run ./lab.sh configs"; return 1; }
  done

  say "Prometheus: promtool check config workspace/configs/prometheus.yml"
  if out="$("$BIN/promtool" check config "$prom" 2>&1)"; then ok "prometheus.yml and alert-rules.yml are valid"
  else bad "promtool found problems:"; printf '%s\n' "$out" | sed 's/^/       /'; fail=1; fi
  if ! grep -Eq '^[^#]*(localhost|127\.0\.0\.1):8889' "$prom"; then
    bad "prometheus.yml has no scrape target for the Collector at localhost:8889"; fail=1
  elif ! grep -Eq '^[^#]*honor_labels:[[:space:]]*true' "$prom"; then
    bad "prometheus.yml: set honor_labels: true on the otel-collector job (otherwise job=\"petclinic\" is lost)"; fail=1
  else ok "prometheus.yml scrapes the Collector on :8889 with honor_labels: true"; fi

  say "Collector: otelcol-contrib validate --config workspace/configs/otel-collector-config.yaml"
  if out="$(cd "$WS" && "$BIN/otelcol-contrib" validate --config "$col" 2>&1)"; then ok "otel-collector-config.yaml is valid"
  else bad "The Collector rejected the config:"; printf '%s\n' "$out" | sed 's/^/       /'; fail=1; fi
  local sig
  for sig in traces metrics logs; do
    if grep -Eq "^[[:space:]]+${sig}(/[A-Za-z0-9_-]+)?:[[:space:]]*\$" "$col"; then ok "Collector has a $sig pipeline"
    else bad "Collector has no $sig pipeline under service.pipelines"; fail=1; fi
  done

  if grep -Eq '^OTEL_EXPORTER_OTLP_ENDPOINT=.*:(4317|4318)' "$env"; then ok "petclinic-otel.env sends OTLP to the Collector"
  else bad "petclinic-otel.env: OTEL_EXPORTER_OTLP_ENDPOINT must point at the Collector (port 4318 or 4317)"; fail=1; fi
  return "$fail"
}

cmd_check() {
  require configs
  header "Step 4/8: check - validate your configs"
  validate_configs || die "Some checks failed. Fix the files in workspace/configs/ (see exercises/01-install-and-configs.md)."
  mark_done check
  ok "All configs look good"
}

start_proc() {  # start_proc <name> <command...>  (runs in workspace/, logs to workspace/logs/<name>.log)
  local name="$1"; shift
  if running "$name"; then ok "$name already running (pid $(cat "$(pidfile "$name")"))"; return 0; fi
  # cd first, then background a single simple command, so $! is the real program's pid
  # (nohup and `bash -c '... exec java'` both exec in place).
  ( cd "$WS" || exit 1; nohup "$@" >> "$LOGS/$name.log" 2>&1 & echo $! > "$(pidfile "$name")" )
  say "started $name (pid $(cat "$(pidfile "$name")")), log: workspace/logs/$name.log"
}

stop_proc() {
  local name="$1" f pid i
  f="$(pidfile "$name")"
  if running "$name"; then
    pid="$(cat "$f")"
    kill "$pid" 2>/dev/null || true
    for i in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -9 "$pid" 2>/dev/null || true
    ok "stopped $name"
  fi
  rm -f "$f"
}

check_ports_for() {  # check_ports_for <name> <port...>
  local name="$1" p; shift
  running "$name" && return 0
  for p in "$@"; do
    port_busy "$p" && die "Port $p (needed by $name) is already in use by another program. Free it and re-run ./lab.sh start.
       Find the owner with:  ss -ltnp 'sport = :$p'   (or: lsof -i :$p)"
  done
  return 0
}

start_app() {
  local jar; jar="$(app_jar)"
  [ -n "$jar" ] || die "PetClinic jar not found. Run ./lab.sh install"
  # shellcheck disable=SC2016
  start_proc app bash -c 'set -a; . "$1"; set +a; shift
    exec java $JAVA_OPTS -javaagent:"$2" -jar "$3" --server.port="$APP_PORT" --server.address="$1"' \
    _ "$CFG/petclinic-otel.env" "$LAB_BIND" "$BIN/opentelemetry-javaagent.jar" "$jar"
}

cmd_start() {
  require check
  header "Step 5/8: start - Jaeger, Collector, Prometheus, PetClinic"
  mkdir -p "$LOGS" "$RUN" "$DATA"
  validate_configs >/dev/null || die "Your configs no longer validate. Run ./lab.sh check to see why."
  write_jaeger_config
  local aport pport; aport="$(app_port)"; pport="$(prom_port)"
  check_ports_for jaeger $JAEGER_OTLP_PORT $JAEGER_UI_PORT $JAEGER_GRPC_PORT
  check_ports_for otelcol $OTLP_GRPC_PORT $OTLP_HTTP_PORT $COLLECTOR_PROM_PORT $COLLECTOR_TELEMETRY_PORT
  check_ports_for prometheus "$pport"
  check_ports_for app "$aport"

  start_proc jaeger "$BIN/jaeger" --config "$CFG/jaeger-config.yaml"
  wait_for jaeger 60 curl -fs "http://127.0.0.1:$JAEGER_UI_PORT/"

  start_proc otelcol "$BIN/otelcol-contrib" --config "$CFG/otel-collector-config.yaml"
  wait_for otelcol 60 curl -fs "http://127.0.0.1:$COLLECTOR_PROM_PORT/metrics"

  start_proc prometheus "$BIN/prometheus" --config.file="$CFG/prometheus.yml" \
    --storage.tsdb.path="$DATA/prometheus" --web.listen-address="$LAB_BIND:$pport" --web.enable-lifecycle
  wait_for prometheus 60 curl -fs "http://127.0.0.1:$pport/-/ready"

  start_app
  wait_for app 180 curl -fs "http://127.0.0.1:$aport/"

  mark_done start
  print_urls
}

print_urls() {
  header "Open in your browser"
  say "PetClinic   http://localhost:$(app_port)/"
  say "Prometheus  http://localhost:$(prom_port)/   (Status > Target health, Alerts, Query)"
  say "Jaeger      http://localhost:$JAEGER_UI_PORT/    (Service: $(service_name))"
  say "Logs        workspace/logs/otel-logs.json   (written by the Collector's file/logs exporter)"
}

require_running() {
  stack_running || die "The lab is not fully running. Start it with ./lab.sh start (./lab.sh status shows what is down)."
}

# Pages that work on a fresh PetClinic (in-memory H2 database with sample data).
GOOD_PATHS=("/" "/owners/find" "/owners?lastName=" "/owners?lastName=Davis" "/owners/1" "/owners/2" "/owners/3"
            "/owners/4" "/owners/5/pets/new" "/vets.html" "/vets")

cmd_traffic() {
  require start; require_running
  local secs="${2:-60}"
  [[ "$secs" =~ ^[0-9]+$ ]] && [ "$secs" -gt 0 ] || die "Usage: ./lab.sh traffic [seconds]"
  header "Step 6/8: traffic - ${secs}s of normal traffic to PetClinic"
  say "Mostly normal page views, plus /oups (PetClinic's built-in failing page) for about 1 in 50"
  say "requests - real services always have a small error rate. Spread over time on purpose:"
  say "rate() needs the counters to grow between Prometheus scrapes (every 15s)."
  local base="http://127.0.0.1:$(app_port)" i=0 path code ok2=0 err4=0 err5=0 end next
  end=$(( $(date +%s) + secs )); next=$(( $(date +%s) + 10 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    i=$((i+1))
    if [ $(( i % 50 )) -eq 0 ]; then path="/oups"; else path="${GOOD_PATHS[$(( RANDOM % ${#GOOD_PATHS[@]} ))]}"; fi
    code="$(http_code "$base$path")"
    case "$code" in 2*|3*) ok2=$((ok2+1)) ;; 4*) err4=$((err4+1)) ;; *) err5=$((err5+1)) ;; esac
    if [ "$(date +%s)" -ge "$next" ]; then
      printf '  %3ss left | %d requests sent\n' "$(( end - $(date +%s) ))" "$i"; next=$(( $(date +%s) + 10 ))
    fi
    sleep 0.2
  done
  ok "Done: $i requests - $ok2 ok, $err4 client errors (4xx), $err5 server errors (5xx or no answer)"
  say "Metrics reach Prometheus within ~30s (10s agent push + 15s scrape)."
  mark_done traffic
}

cmd_verify() {
  require traffic; require_running
  header "Step 7/8: verify - RED metrics, traces, logs"
  local svc pport fail=0 v
  svc="$(service_name)"; pport="$(prom_port)"
  local sel="job=\"$svc\""

  say "Metrics (Prometheus, last 5 minutes):"
  if curl -fsS "http://127.0.0.1:$pport/api/v1/targets?state=active" | grep -q '"health":"up"'; then
    ok "Prometheus target for the Collector is UP"
  else bad "Prometheus target is not up. Check Status > Target health at http://localhost:$pport/targets"; fail=1; fi

  local q_rate="sum(rate(http_server_request_duration_seconds_count{$sel}[5m]))"
  local q_err="(sum(rate(http_server_request_duration_seconds_count{$sel,http_response_status_code=~\"5..\"}[5m])) or vector(0)) / sum(rate(http_server_request_duration_seconds_count{$sel}[5m]))"
  local q_p95="histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{$sel}[5m])))"
  v="$(prom_query "$q_rate")"
  if is_positive "$v"; then
    ok "Rate     $(fmt_num "$v" '%.2f') req/s"
    v="$(prom_query "$q_err")"
    is_number "$v" && ok "Errors   $(awk -v v="$v" 'BEGIN{printf "%.2f", v*100}')% of requests returned 5xx"
    v="$(prom_query "$q_p95")"
    is_number "$v" && ok "Duration p95 = $(fmt_num "$v" '%.3f') s"
  else
    bad "No requests counted for {$sel} in the last 5 minutes."
    say "     Run ./lab.sh traffic, wait 30s and verify again. Still nothing? Check the Collector's metrics"
    say "     pipeline and that the Prometheus job has honor_labels: true."
    fail=1
  fi

  say "Traces (Jaeger):"
  if curl -fsS "http://127.0.0.1:$JAEGER_UI_PORT/api/v3/services" 2>/dev/null | grep -q "\"$svc\""; then
    local n
    n="$(curl -fsS -G "http://127.0.0.1:$JAEGER_UI_PORT/api/v3/traces" \
          --data-urlencode "query.service_name=$svc" \
          --data-urlencode "query.start_time_min=$(date -u -d '-1 hour' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v-1H +%Y-%m-%dT%H:%M:%SZ)" \
          --data-urlencode "query.start_time_max=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
          --data-urlencode "query.search_depth=50" 2>/dev/null \
        | { grep -oE '"traceId":"[0-9a-f]+"' || true; } | sort -u | wc -l | tr -d ' ')"
    ok "Service '$svc' is in Jaeger ($n traces from the last hour in a 50-trace sample)"
  else bad "Service '$svc' not found in Jaeger. Is the traces pipeline exporting to otlp_grpc/jaeger?"; fail=1; fi

  say "Logs (Collector file exporter):"
  local lf="$LOGS/otel-logs.json"
  if [ -s "$lf" ]; then
    local total withtrace
    total="$({ grep -o '"timeUnixNano"' "$lf" || true; } | wc -l | tr -d ' ')"
    withtrace="$({ grep -oE '"traceId":"[0-9a-f]{32}"' "$lf" || true; } | wc -l | tr -d ' ')"
    ok "workspace/logs/otel-logs.json has $total log records"
    if [ "$withtrace" -gt 0 ]; then ok "$withtrace log records carry a traceId (trace <-> log correlation works)"
    else warn "No log records with a traceId yet. They appear when a request logs something, e.g. an /oups error"; fi
  else bad "workspace/logs/otel-logs.json is missing or empty. Is the logs pipeline exporting to file/logs?"; fail=1; fi

  header "Try these in Prometheus (http://localhost:$pport/query)"
  say "$q_rate"
  say "$q_err"
  say "$q_p95"
  [ "$fail" -eq 0 ] || die "Some checks failed - see above. Fix the config, run ./lab.sh reload, then ./lab.sh verify again."
  mark_done verify
}

alert_rule_count() {
  curl -fsS "http://127.0.0.1:$(prom_port)/api/v1/rules?type=alert" 2>/dev/null | { grep -o '"type":"alerting"' || true; } | wc -l | tr -d ' '
}

alert_summary() {  # one entry per alert rule: Name=inactive|pending|firing
  local port names active n st out=""
  port="$(prom_port)"
  names="$(curl -fsS "http://127.0.0.1:$port/api/v1/rules?type=alert" 2>/dev/null \
    | { grep -oE '"name":"[^"]+","query"' || true; } | sed -E 's/"name":"([^"]+)".*/\1/')"
  # The ALERTS series has one sample per pending/firing alert; labels come sorted, so
  # alertname is always followed by alertstate.
  active="$(curl -fsS "http://127.0.0.1:$port/api/v1/query" --data-urlencode 'query=ALERTS' 2>/dev/null \
    | { grep -oE '"alertname":"[^"]+","alertstate":"[a-z]+"' || true; } \
    | sed -E 's/"alertname":"([^"]+)","alertstate":"([a-z]+)"/\1=\2/')"
  for n in $names; do
    st="$(printf '%s\n' "$active" | sed -n "s/^$n=//p" | sort | head -n 1)"   # "firing" sorts before "pending"
    out="$out$n=${st:-inactive} "
  done
  printf '%s' "$out"
}

cmd_incident() {
  require verify; require_running
  local secs="${2:-180}"
  [[ "$secs" =~ ^[0-9]+$ ]] || die "Usage: ./lab.sh incident [seconds]"
  header "Step 8/8: incident drill - $secs seconds of failures"
  local rules; rules="$(alert_rule_count)"
  if [ "${rules:-0}" -eq 0 ]; then
    die "Prometheus has no alert rules loaded, so nothing would fire.
       Write them in workspace/configs/alert-rules.yml (exercises/02, Part 4), then run ./lab.sh reload."
  fi
  ok "$rules alert rule(s) loaded: $(alert_summary)"
  say "Sending a mix of normal requests and failing /oups requests (~1 in 3 fails)."
  say "Watch: Prometheus > Alerts (http://localhost:$(prom_port)/alerts) and Jaeger (search Tags: error=true)."
  local base="http://127.0.0.1:$(app_port)" end next i=0
  end=$(( $(date +%s) + secs )); next=$(( $(date +%s) + 15 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    i=$((i+1))
    if [ $(( i % 3 )) -eq 0 ]; then http_code "$base/oups" >/dev/null
    else http_code "$base${GOOD_PATHS[$(( RANDOM % ${#GOOD_PATHS[@]} ))]}" >/dev/null; fi
    if [ "$(date +%s)" -ge "$next" ]; then
      printf '  %3ss left | %s\n' "$(( end - $(date +%s) ))" "$(alert_summary)"
      next=$(( $(date +%s) + 15 ))
    fi
    sleep 0.1
  done
  header "Drill over - $i requests sent"
  say "Alert states now: $(alert_summary)"
  if alert_summary | grep -q '=firing'; then ok "An alert fired. Now investigate it with exercises/02, Part 5."
  else warn "No alert is firing yet. Alerts need 'for:' time - check again in a minute, or re-run with a longer drill."; fi
  say "Traffic is back to zero now, so the alert resolves in a few minutes. That is part of the drill."
  mark_done incident
}

cmd_reload() {
  require check
  header "reload - apply config changes"
  validate_configs || die "Configs are invalid - nothing was reloaded."
  if running prometheus; then
    curl -fsS -X POST "http://127.0.0.1:$(prom_port)/-/reload" && ok "Prometheus reloaded (rules loaded: $(alert_rule_count))"
  else warn "Prometheus is not running"; fi
  if running otelcol; then
    stop_proc otelcol
    wait_ports_free otelcol $OTLP_GRPC_PORT $OTLP_HTTP_PORT $COLLECTOR_PROM_PORT $COLLECTOR_TELEMETRY_PORT
    start_proc otelcol "$BIN/otelcol-contrib" --config "$CFG/otel-collector-config.yaml"
    wait_for otelcol 60 curl -fs "http://127.0.0.1:$COLLECTOR_PROM_PORT/metrics"
  else warn "The Collector is not running"; fi
  say "petclinic-otel.env changes need an app restart: ./lab.sh stop && ./lab.sh start"
}

cmd_status() {
  header "Progress"
  local s
  for s in "${STEPS[@]}"; do
    if is_done "$s"; then ok "$s  ($(state_get "DONE_$s"))"; else say "[  ] $s"; fi
  done
  header "Processes"
  for s in jaeger otelcol prometheus app; do
    if running "$s"; then ok "$s running (pid $(cat "$(pidfile "$s")"))"; else say "[  ] $s stopped"; fi
  done
  if [ -n "$(app_port)" ]; then print_urls; fi
}

cmd_logs() {
  local name="${2:-}"
  case "$name" in
    app|otelcol|prometheus|jaeger) ;;
    *) die "Usage: ./lab.sh logs <app|otelcol|prometheus|jaeger>" ;;
  esac
  [ -f "$LOGS/$name.log" ] || die "No log yet for $name (workspace/logs/$name.log)."
  say "Following workspace/logs/$name.log - press Ctrl+C to stop."
  trap - EXIT
  tail -n 50 -f "$LOGS/$name.log"
}

cmd_stop() {
  header "stop"
  [ -d "$RUN" ] || { say "Nothing is running."; return 0; }
  stop_proc app; stop_proc prometheus; stop_proc otelcol; stop_proc jaeger
  ok "All lab processes are stopped. Metrics data stays in workspace/data/ until ./lab.sh reset."
}

cmd_reset() {
  header "reset"
  local all=0; [ "${2:-}" = "--all" ] && all=1
  if [ "$all" -eq 1 ]; then say "This deletes ALL of workspace/ (downloads, PetClinic clone, your edited configs, logs, progress)."
  else say "This deletes your edited configs, logs, metrics data and progress. Downloads and the PetClinic build are kept."; fi
  if [ -t 0 ]; then
    local answer; read -r -p "  Type 'yes' to continue: " answer
    [ "$answer" = "yes" ] || die "Reset cancelled."
  fi
  cmd_stop
  if [ "$all" -eq 1 ]; then rm -rf "$WS"
  else rm -rf "$CFG" "$LOGS" "$RUN" "$DATA" "$STATE"; fi
  ok "Reset done."
}

case "$CMD" in
  help|-h|--help) cmd_help ;;
  setup)    cmd_setup ;;
  install)  cmd_install ;;
  configs)  cmd_configs "$@" ;;
  check)    cmd_check ;;
  start)    cmd_start ;;
  traffic)  cmd_traffic "$@" ;;
  verify)   cmd_verify ;;
  incident) cmd_incident "$@" ;;
  reload)   cmd_reload ;;
  status)   cmd_status ;;
  logs)     cmd_logs "$@" ;;
  stop)     cmd_stop ;;
  reset)    cmd_reset "$@" ;;
  *) cmd_help; die "Unknown command '$CMD'." ;;
esac
