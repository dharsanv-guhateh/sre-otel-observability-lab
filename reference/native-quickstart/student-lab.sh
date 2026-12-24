#!/usr/bin/env bash
# student-lab.sh - guided exercises for the SRE / OpenTelemetry hands-on lab (no Docker).
#
# Every command explains what it is about to do and why, does it, measures the result
# (Prometheus, Jaeger, the app log), then asks questions to think about.
# It reads the lab's ports from workspace/.lab_state, so moved ports are handled.
# Run with no arguments for the suggested order.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${REPO_ROOT}/workspace"
STATE_FILE="${WORK_DIR}/.lab_state"
if [ -f "${STATE_FILE}" ]; then
  # shellcheck disable=SC1090
  source "${STATE_FILE}"
fi

# ---------------------------------------------------------------- settings --
SVC="${SVC:-spring-petclinic}"                    # OTel service.name = Prometheus job label
APP_URL="${APP_URL:-http://localhost:${APP_PORT:-8081}}"
PROM_URL="${PROM_URL:-http://localhost:${PROM_PORT:-9090}}"
GRAFANA_URL="${GRAFANA_URL:-http://localhost:${GRAFANA_PORT:-3000}}"
JAEGER_URL="${JAEGER_URL:-http://localhost:${JAEGER_UI_PORT:-16686}}"
OPENSEARCH_URL="${OPENSEARCH_URL:-https://localhost:${OPENSEARCH_PORT:-9200}}"
APP_LOG="${WORK_DIR}/petclinic.log"
APP_PID_FILE="${WORK_DIR}/petclinic.pid"
DASHBOARD_URL="${GRAFANA_URL}/d/petclinic-red"

BASELINE_SECONDS="${BASELINE_SECONDS:-60}"  # how long baseline traffic runs
ERROR_REQUESTS="${ERROR_REQUESTS:-40}"      # failing requests sent by 'errors'
OK_REQUESTS="${OK_REQUESTS:-20}"            # normal page loads sent by 'errors'
CPU_SECONDS="${CPU_SECONDS:-60}"            # how long the load spike lasts
CPU_WORKERS="${CPU_WORKERS:-8}"             # concurrent clients during the spike
METRIC_WAIT="${METRIC_WAIT:-60}"            # max seconds to wait for metrics (0 = don't wait)
WINDOW="${WINDOW:-1m}"                      # PromQL range window for rate()
BASELINE_FILE="${WORK_DIR}/student-baseline"

CMD="${1:-help}"
LAB_TMP=""          # scratch dir for one command, removed on exit
LOAD_PIDS=()        # background load workers, stopped on exit / Ctrl-C

cleanup() {
  local p
  for p in "${LOAD_PIDS[@]}"; do kill "$p" 2>/dev/null || true; done
  if [ -n "$LAB_TMP" ]; then rm -rf "$LAB_TMP"; fi
}
trap cleanup EXIT
trap 'echo; echo "Interrupted."; exit 130' INT TERM

# ------------------------------------------------------------- formatting --
if [ -t 1 ]; then
  B=$'\e[1m'; DIM=$'\e[2m'; RED=$'\e[31m'; GRN=$'\e[32m'; YEL=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
else
  B=""; DIM=""; RED=""; GRN=""; YEL=""; CYN=""; RST=""
fi

title()  { printf '\n%s==== %s ====%s\n' "$B" "$*" "$RST"; }
step()   { printf '\n%s>> %s%s\n' "$CYN" "$*" "$RST"; }
ok()     { printf '  %s[ OK ]%s %s\n' "$GRN" "$RST" "$*"; }
bad()    { printf '  %s[FAIL]%s %s\n' "$RED" "$RST" "$*"; }
warn()   { printf '  %s[WARN]%s %s\n' "$YEL" "$RST" "$*"; }
learn()  { printf '\n%s[LEARN]%s\n' "$YEL" "$RST"; sed 's/^/  /'; }
think()  { printf '\n%s[THINK ABOUT IT]%s\n' "$YEL" "$RST"; sed 's/^/  - /'; }
query()  { printf '  %sPromQL:%s %s\n' "$DIM" "$RST" "$*"; }

need() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || { echo "This script needs '$c' installed." >&2; exit 1; }
  done
}

is_num() { [[ "${1:-}" =~ ^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]]; }
fmt_pct()  { if is_num "${1:-}"; then awk -v v="$1" 'BEGIN{printf "%.1f %%", v*100}'; else echo "n/a"; fi; }
fmt_ms()   { if is_num "${1:-}"; then awk -v v="$1" 'BEGIN{printf "%.0f ms", v*1000}'; else echo "n/a"; fi; }
fmt_num()  { if is_num "${1:-}"; then awk -v v="$1" 'BEGIN{printf "%.2f", v}'; else echo "n/a"; fi; }
gt()       { is_num "${1:-}" && is_num "${2:-}" && awk -v a="$1" -v b="$2" 'BEGIN{exit !(a>b)}'; }

# --------------------------------------------------------------- prometheus --
# prom_value <promql>: prints the first result's value, or nothing.
prom_value() {
  curl -sf --get "${PROM_URL}/api/v1/query" --data-urlencode "query=$1" 2>/dev/null \
    | jq -r '.data.result[0].value[1] // empty' 2>/dev/null || true
}

HTTP_COUNT="http_server_request_duration_seconds_count{job=\"${SVC}\""
Q_TOTAL="sum(${HTTP_COUNT}})"
Q_RATE="sum(rate(${HTTP_COUNT}}[${WINDOW}]))"
Q_ERR="(sum(rate(${HTTP_COUNT},http_response_status_code=~\"4..|5..\"}[${WINDOW}])) or vector(0)) / ${Q_RATE}"
Q_5XX="(sum(rate(${HTTP_COUNT},http_response_status_code=~\"5..\"}[${WINDOW}])) or vector(0)) / ${Q_RATE}"
Q_P95="histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job=\"${SVC}\"}[${WINDOW}])))"
Q_CPU="sum(rate(jvm_cpu_time_seconds_total{job=\"${SVC}\"}[${WINDOW}]))"
Q_CPU_UTIL="max(jvm_cpu_recent_utilization_ratio{job=\"${SVC}\"})"

# collect_red: fills R_RATE R_ERR R_5XX R_P95 R_CPU from Prometheus.
collect_red() {
  R_RATE="$(prom_value "$Q_RATE")"
  R_ERR="$(prom_value "$Q_ERR")"
  R_5XX="$(prom_value "$Q_5XX")"
  R_P95="$(prom_value "$Q_P95")"
  R_CPU="$(prom_value "$Q_CPU")"
}

# print_red [show-queries]: prints the RED snapshot, next to the saved baseline if there is one.
print_red() {
  local show="${1:-}" b_rate="" b_err="" b_5xx="" b_p95="" b_cpu=""
  if [ -f "$BASELINE_FILE" ]; then
    # shellcheck disable=SC1090
    . "$BASELINE_FILE"
    b_rate="${BASE_RATE:-}"; b_err="${BASE_ERR:-}"; b_5xx="${BASE_5XX:-}"; b_p95="${BASE_P95:-}"; b_cpu="${BASE_CPU:-}"
  fi
  local fmt='  %-34s %14s %14s\n'
  printf "$fmt" "${SVC} (last ${WINDOW})" "NOW" "BASELINE"
  printf "$fmt" "R  Rate (requests/second)"        "$(fmt_num "$R_RATE")" "$(fmt_num "$b_rate")"
  if [ -n "$show" ]; then query "$Q_RATE"; fi
  printf "$fmt" "E  Error ratio (HTTP 4xx+5xx)"    "$(fmt_pct "$R_ERR")"  "$(fmt_pct "$b_err")"
  if [ -n "$show" ]; then query "$Q_ERR"; fi
  printf "$fmt" "E  Error ratio (HTTP 5xx only)"   "$(fmt_pct "$R_5XX")"  "$(fmt_pct "$b_5xx")"
  if [ -n "$show" ]; then query "$Q_5XX"; fi
  printf "$fmt" "D  Duration (p95 latency)"        "$(fmt_ms "$R_P95")"   "$(fmt_ms "$b_p95")"
  if [ -n "$show" ]; then query "$Q_P95"; fi
  printf "$fmt" "   JVM CPU (cores used)"          "$(fmt_num "$R_CPU")"  "$(fmt_num "$b_cpu")"
  if [ -n "$show" ]; then query "$Q_CPU"; fi
  if [ -z "$R_RATE" ]; then
    warn "No data yet. Run './student-lab.sh check' to see which part of the pipeline is missing."
  fi
  return 0
}

# wait_for_requests <count before> <requests sent>: waits until Prometheus has counted
# (almost) all requests we sent, so the numbers include this run.
wait_for_requests() {
  local before="$1" sent="$2" waited=0 now target
  if [ "$METRIC_WAIT" -le 0 ]; then
    warn "METRIC_WAIT=0: not waiting, so the numbers may not include this run yet."
    return 0
  fi
  if ! is_num "$before"; then before=0; fi
  target="$(awk -v b="$before" -v s="$sent" 'BEGIN{printf "%d", b + s*0.9}')"
  printf '  Waiting for Prometheus to count our %s requests (the app pushes metrics every 15s, Prometheus scrapes every 15s)...\n' "$sent"
  while :; do
    now="$(prom_value "$Q_TOTAL")"
    if is_num "$now" && ! gt "$target" "$now"; then
      printf '\r  Counted after %ss.                                  \n' "$waited"
      return 0
    fi
    if [ "$waited" -ge "$METRIC_WAIT" ]; then
      printf '\n'
      warn "Prometheus has not counted them after ${METRIC_WAIT}s. Showing what it has now; run './student-lab.sh red' in a minute."
      return 0
    fi
    printf '\r  ...%3ss' "$waited"
    sleep 5
    waited=$((waited + 5))
  done
}

save_baseline() {
  {
    echo "BASE_TIME='$(date '+%Y-%m-%d %H:%M:%S')'"
    echo "BASE_RATE='${R_RATE}'"
    echo "BASE_ERR='${R_ERR}'"
    echo "BASE_5XX='${R_5XX}'"
    echo "BASE_P95='${R_P95}'"
    echo "BASE_CPU='${R_CPU}'"
  } > "$BASELINE_FILE"
}

# ------------------------------------------------------------------ jaeger --
# jaeger_spans <since, RFC 3339 UTC>: fills J_SERVER J_ERRORS J_EXAMPLE (one error trace id)
# from Jaeger's v3 API. It looks at up to 1000 recent traces.
jaeger_spans() {
  local min="$1" max json
  J_SERVER=""; J_ERRORS=""; J_EXAMPLE=""
  max="$(date -u -d '+1 minute' +%Y-%m-%dT%H:%M:%SZ)"
  json="$(curl -sf --get "${JAEGER_URL}/api/v3/traces" \
      --data-urlencode "query.service_name=${SVC}" \
      --data-urlencode "query.start_time_min=${min}" \
      --data-urlencode "query.start_time_max=${max}" \
      --data-urlencode "query.search_depth=1000" 2>/dev/null || true)"
  [ -n "$json" ] || return 0
  read -r J_SERVER J_ERRORS J_EXAMPLE < <(echo "$json" | jq -r '
    [.result.resourceSpans[]?.scopeSpans[]?.spans[]?] as $s
    | [$s[] | select(.kind == 2 or .kind == "SPAN_KIND_SERVER")] as $srv
    | [$srv[] | select(.status.code == 2 or .status.code == "STATUS_CODE_ERROR")] as $err
    | "\($srv | length) \($err | length) \($err[0].traceId // "-")"' 2>/dev/null || echo "") || true
}

jaeger_link() { printf '%s/trace/%s' "$JAEGER_URL" "$1"; }

# ---------------------------------------------------------------- helpers --
# http_probe <curl args...>: prints "<status> <seconds>" for one request.
http_probe() {
  curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 10 "$@" 2>/dev/null || echo "000 0"
}

# percentile <p> < numbers: prints the p-th percentile of the numbers on stdin.
percentile() {
  sort -n | awk -v p="$1" '{a[NR]=$1} END{ if(NR==0){print ""; exit} i=int(p*NR+0.999999); if(i<1)i=1; print a[i] }'
}

show_status_tally() {
  sort "$1" | uniq -c | while read -r n code; do
    printf '    HTTP %s x %s\n' "$code" "$n"
  done
}

app_pid() {
  local pid
  pid="$(cat "$APP_PID_FILE" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then echo "$pid"; fi
}

require_app() {
  if [ -z "$(app_pid)" ] || [ "$(http_probe "${APP_URL}/" | cut -d' ' -f1)" != "200" ]; then
    bad "spring-petclinic is not running on ${APP_URL}. Start it with ./lab.sh run-petclinic"
    exit 1
  fi
}

# cpu_ticks <pid>: CPU time used so far by a process, in clock ticks (user + system).
cpu_ticks() {
  awk '{print $14 + $15}' "/proc/$1/stat" 2>/dev/null || echo ""
}

# random_trace: a W3C traceparent with a fresh trace id. Prints "<trace_id> <traceparent>".
random_trace() {
  local tid sid
  tid="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  sid="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  echo "${tid} 00-${tid}-${sid}-01"
}

# pretty_logs: shortens PetClinic log lines on stdin to time, level, trace id and message.
pretty_logs() {
  sed -nE 's/^[0-9-]+T([0-9:.]+)[^ ]* +([A-Z]+) .*\[trace_id=([0-9a-f]*) span_id=([0-9a-f]*)\] +[^:]+: (.*)$/  \1  \2  trace_id=\3  span_id=\4\n      \5/p' \
    | cut -c1-220
}

log_lines() { wc -l < "$APP_LOG" 2>/dev/null || echo 0; }

# ================================================================ commands ==

cmd_check() {
  title "CHECK: is the lab up and is telemetry flowing?"
  learn <<'EOF'
Observability uses three signals, and each one travels a different path:
  metrics -> OTel Collector -> (Prometheus exporter :8889) <- scraped by Prometheus
  traces  -> OTel Collector -> Jaeger                      (one request across components)
  logs    -> workspace/petclinic.log (+ OTLP -> Collector -> OpenSearch)
A running process does NOT mean telemetry is arriving. Check each path separately.
EOF

  step "1. Endpoints"
  local name url code
  while read -r name url; do
    code="$(http_probe "$url" | cut -d' ' -f1)"
    if [ "$code" = "200" ]; then ok "$name ($url) -> HTTP $code"; else bad "$name ($url) -> HTTP $code"; fi
  done <<EOF
PetClinic ${APP_URL}/
Prometheus ${PROM_URL}/-/ready
Grafana ${GRAFANA_URL}/api/health
Jaeger ${JAEGER_URL}/
EOF
  code="$(curl -sk -o /dev/null -w '%{http_code}' "${OPENSEARCH_URL}" 2>/dev/null || true)"
  case "$code" in
    200|401) ok "OpenSearch (${OPENSEARCH_URL}) -> HTTP ${code}$([ "$code" = 401 ] && echo ' (up, login required)')" ;;
    *)       bad "OpenSearch (${OPENSEARCH_URL}) -> HTTP ${code:-000}" ;;
  esac

  step "2. Are metrics from ${SVC} reaching Prometheus?"
  local total any
  total="$(prom_value "$Q_TOTAL")"
  query "$Q_TOTAL"
  if is_num "$total"; then
    ok "Prometheus has HTTP metrics from ${SVC} (${total%.*} requests counted so far)"
  else
    any="$(prom_value 'count(http_server_request_duration_seconds_count)')"
    if is_num "$any"; then
      warn "HTTP metrics exist, but not with job=\"${SVC}\"."
      warn "Add 'honor_labels: true' to the otel-collector job in configs/prometheus.yml.starter,"
      warn "so Prometheus keeps the job label the Collector sets. Then: ./lab.sh reload-prometheus"
    else
      bad "No HTTP metrics in Prometheus yet. Two hands-on tasks feed them:"
      printf '      a) Collector: a prometheus exporter on 0.0.0.0:8889 in the metrics pipeline (./lab.sh reload-otel-collector)\n'
      printf '      b) Prometheus: a scrape job for localhost:8889 with honor_labels: true (./lab.sh reload-prometheus)\n'
      printf '     Prometheus targets page: %s/targets\n' "$PROM_URL"
    fi
  fi

  step "3. Are traces from ${SVC} reaching Jaeger?"
  local services
  services="$(curl -sf "${JAEGER_URL}/api/v3/services" 2>/dev/null | jq -r '.services[]?' 2>/dev/null || true)"
  if echo "$services" | grep -qx "$SVC"; then
    ok "Jaeger knows the service ${SVC}"
  else
    bad "Jaeger has no traces from ${SVC}. Hands-on task: an OTLP exporter to Jaeger (localhost:14317,"
    printf '     tls insecure) in the Collector traces pipeline, then ./lab.sh reload-otel-collector\n'
  fi

  step "4. Do log lines carry trace ids?"
  if grep -qE 'trace_id=[0-9a-f]{32}' "$APP_LOG" 2>/dev/null; then
    ok "${APP_LOG} has log lines with trace_id=..."
  else
    warn "No log line with a trace id yet. Run './student-lab.sh log' (a normal page load writes no log line)."
  fi

  step "5. Some metric names you can query (from ${SVC})"
  curl -sf --get "${PROM_URL}/api/v1/label/__name__/values" --data-urlencode "match[]={job=\"${SVC}\"}" 2>/dev/null \
    | jq -r '.data[]' 2>/dev/null | grep -E '^(http_|jvm_(cpu|memory_used|thread))' | head -n 12 | sed 's/^/    /' || true

  printf '\n  Grafana dashboard: %s   (set it up with ./lab.sh setup-grafana)\n' "$DASHBOARD_URL"
  think <<'EOF'
Which prefix tells you a metric came from the HTTP server, and which from the JVM?
Prometheus PULLS from the Collector, but the app PUSHES to the Collector. Where would you look first if metrics stop?
If every process is running but step 2 fails, which config file would you open first?
EOF
}

cmd_log() {
  title "LOG: one failing request, its log lines, and its trace"
  require_app
  learn <<'EOF'
The OTel Java agent puts the current trace_id and span_id into the logging context,
and the lab prints them in every log line of workspace/petclinic.log.
That is what lets you jump from a log line to its trace, and back again.
We send ONE request to /oups (a PetClinic page that always throws an exception) with
our own trace id in a W3C 'traceparent' header, so we know exactly which lines are ours.
(A normal page load writes no log line at all. Only failures do.)
EOF

  local tid tp result lines tries=0 before
  read -r tid tp < <(random_trace)
  before="$(log_lines)"

  step "Sending: GET ${APP_URL}/oups   traceparent: ${tp}"
  result="$(http_probe -H "traceparent: ${tp}" "${APP_URL}/oups")"
  printf '  Response: HTTP %s in %s\n' "${result%% *}" "$(fmt_ms "${result#* }")"

  lines=""
  while [ -z "$lines" ] && [ "$tries" -lt 10 ]; do
    sleep 0.5
    lines="$(tail -n +"$((before + 1))" "$APP_LOG" | grep -F "trace_id=${tid}" || true)"
    tries=$((tries + 1))
  done
  if [ -z "$lines" ]; then
    bad "No log lines with trace_id=${tid}. Was PetClinic started with ./lab.sh run-petclinic (it adds the trace ids)?"
    return 1
  fi

  step "Raw log line"
  echo "$lines" | head -n 1 | cut -c1-300 | sed 's/^/  /'

  step "All log lines for this request (readable)"
  echo "$lines" | pretty_logs

  step "The same request in Jaeger (it can take ~10s to appear)"
  printf '  %s\n' "$(jaeger_link "$tid")"
  printf '  Find its logs again with: ./student-lab.sh trace-logs %s\n' "$tid"
  printf '\n  In OpenSearch (if your Collector exports logs there):\n'
  printf "    curl -sk -u admin:'<password>' '%s/_search?q=%%22%s%%22&size=5'\n" "$OPENSEARCH_URL" "$tid"

  think <<'EOF'
We chose the trace id ourselves, in the traceparent header. What does that tell you about how traces cross service boundaries?
The log line shows a span_id too. Find that span in Jaeger: which operation is it?
Which HTTP status did the client get, and which span status does Jaeger show? Who decided it is an error?
EOF
}

cmd_baseline() {
  title "BASELINE: what does 'normal' look like?"
  require_app
  learn <<EOF
You cannot spot "abnormal" without knowing "normal". We measure the RED signals:
  Rate      how many requests per second
  Errors    what fraction of them fail
  Duration  how long they take (we use p95: 95% of requests are faster than this)
We send steady, healthy traffic for ${BASELINE_SECONDS}s: home page, owner search, one owner and
the vets list, one round every 0.5s.
EOF

  local tmp start end now n=0 r before i
  LAB_TMP="$(mktemp -d)"; tmp="$LAB_TMP"
  before="$(prom_value "$Q_TOTAL")"
  start="$(date +%s)"; end=$((start + BASELINE_SECONDS))

  step "Sending baseline traffic for ${BASELINE_SECONDS}s"
  now="$start"
  while [ "$now" -lt "$end" ]; do
    i=$(( (n % 10) + 1 ))
    for path in "/" "/owners?lastName=" "/owners/${i}" "/vets.html"; do
      r="$(http_probe "${APP_URL}${path}")"
      echo "${r%% *}" >> "$tmp/codes"; echo "${r#* }" >> "$tmp/times"
    done
    n=$((n + 1))
    now="$(date +%s)"
    printf '\r  %3ss / %ss   requests sent: %d' "$((now - start))" "$BASELINE_SECONDS" "$((n * 4))"
    sleep 0.5
  done
  printf '\n'

  step "What the CLIENT saw (measured by this script with curl)"
  show_status_tally "$tmp/codes"
  printf '    p95 latency (client side): %s\n' "$(fmt_ms "$(percentile 0.95 < "$tmp/times")")"

  step "What the SERVER reported (Prometheus)"
  wait_for_requests "$before" "$((n * 4))"
  collect_red
  rm -f "$BASELINE_FILE"
  print_red show
  if [ -n "$R_RATE" ]; then
    save_baseline
    ok "Baseline saved to ${BASELINE_FILE}. 'errors', 'cpu' and 'red' will compare against it."
    if gt "$R_ERR" 0; then
      warn "The baseline has some errors although this run sent none. They are older requests that are"
      warn "still inside the ${WINDOW} window. Re-run in a minute for a clean baseline."
    fi
  fi

  printf '\n  Watch it in Grafana: %s\n' "$DASHBOARD_URL"
  think <<'EOF'
Client-side p95 (curl) and server-side p95 (Prometheus) differ. What is included in one but not the other?
Server p95 is calculated from histogram buckets. Why is it an estimate and not an exact value?
Write down Rate, Error ratio and p95. In the next exercises, which change would worry you most?
EOF
}

cmd_errors() {
  title "ERRORS: a burst of failing requests"
  require_app
  local per=$(( ERROR_REQUESTS / 4 ))
  if [ "$per" -lt 1 ]; then per=1; fi
  learn <<EOF
We send ${ERROR_REQUESTS} failing requests of four kinds, plus ${OK_REQUESTS} normal page loads:
  /oups            HTTP 500  the code throws an exception        (server error)
  /owners/99999    HTTP 500  "owner not found" is not handled    (server error, a real bug)
  /owners/abc      HTTP 400  the owner id is not a number        (client error)
  /does-not-exist  HTTP 404  no such page                        (client error)
Then we see how each signal records them:
  HTTP metrics  counted by status code: 4xx vs 5xx
  traces        only server errors (5xx) mark the span status=ERROR
  logs          an ERROR line with the stack trace and the trace_id
A common alert rule is "error ratio above 5% for N minutes". We check whether it would fire.
EOF

  step "Before the burst"
  collect_red; print_red

  local tmp i r path before start log_before sent=0
  LAB_TMP="$(mktemp -d)"; tmp="$LAB_TMP"
  before="$(prom_value "$Q_TOTAL")"
  start="$(date -u +%Y-%m-%dT%H:%M:%S.%3NZ)"   # millisecond precision for the Jaeger search
  log_before="$(log_lines)"

  step "Sending $((per * 4)) failing requests and ${OK_REQUESTS} normal page loads"
  for i in $(seq 1 "$per"); do
    for path in "/oups" "/owners/99999" "/owners/abc" "/does-not-exist"; do
      r="$(http_probe "${APP_URL}${path}")"
      echo "${r%% *}" >> "$tmp/codes"
      sent=$((sent + 1))
    done
    printf '\r  failing requests sent: %d/%d' "$sent" "$((per * 4))"
    sleep 0.1
  done
  printf '\n'
  for i in $(seq 1 "$OK_REQUESTS"); do
    r="$(http_probe "${APP_URL}/vets.html")"
    echo "${r%% *}" >> "$tmp/codes"
    sent=$((sent + 1))
    sleep 0.1
  done

  step "What the CLIENT saw"
  show_status_tally "$tmp/codes"

  step "What the SERVER reported (Prometheus)"
  wait_for_requests "$before" "$sent"
  collect_red; print_red show

  step "Would a '>5% error ratio' alert fire?"
  query "${Q_ERR} > 0.05"
  if gt "$R_ERR" 0.05; then
    printf '  %sYES%s: 4xx+5xx error ratio is %s, above the 5%% threshold.\n' "$RED" "$RST" "$(fmt_pct "$R_ERR")"
  else
    printf '  %sNO%s: 4xx+5xx error ratio is %s.\n' "$GRN" "$RST" "$(fmt_pct "$R_ERR")"
  fi
  if gt "$R_5XX" 0.05; then
    printf '  A 5xx-only alert %sWOULD%s fire (%s).\n' "$RED" "$RST" "$(fmt_pct "$R_5XX")"
  else
    printf '  A 5xx-only alert would %sNOT%s fire (%s).\n' "$GRN" "$RST" "$(fmt_pct "$R_5XX")"
  fi
  printf '  %sNo alert rule exists yet. Writing one with the PromQL above is a good exercise.%s\n' "$DIM" "$RST"

  step "The same burst in Jaeger (traces)"
  sleep 5
  jaeger_spans "$start"
  if [ -n "$J_SERVER" ]; then
    printf '  Server spans since the burst started: %s, of which status=ERROR: %s\n' "$J_SERVER" "$J_ERRORS"
    printf '  We sent %s server errors (5xx) and %s client errors (4xx).\n' "$((per * 2))" "$((per * 2))"
    if [ "$J_EXAMPLE" != "-" ]; then printf '  One failed request in Jaeger: %s\n' "$(jaeger_link "$J_EXAMPLE")"; fi
  else
    warn "Could not read traces from Jaeger (${JAEGER_URL}). Is the traces pipeline exporting to Jaeger?"
  fi

  step "The same burst in the logs (${APP_LOG})"
  local errors
  errors="$(tail -n +"$((log_before + 1))" "$APP_LOG" | grep -E '^[0-9-]+T[0-9:.+-]+ +ERROR' || true)"
  printf '  ERROR log lines written during the burst: %s\n' "$(printf '%s' "$errors" | grep -c . || true)"
  if [ -n "$errors" ]; then echo "$errors" | head -n 2 | pretty_logs; fi

  printf '\n  Watch it in Grafana: %s\n' "$DASHBOARD_URL"
  think <<'EOF'
The 4xx+5xx ratio is higher than the 5xx-only ratio. Should a user typing a wrong URL page an on-call engineer at 3am?
Jaeger marked only the 5xx requests as errors, not the 400/404. Why does OpenTelemetry treat them differently on a server?
/owners/99999 returns 500 for "owner not found". Is that a server error, or should the app return 404? What would change in your alerts?
How many ERROR log lines did each failing request write? What does that mean for log volume during an incident?
EOF
}

cmd_cpu() {
  title "CPU: a traffic spike (load test) on the app"
  require_app
  local pid ncpu clk
  pid="$(app_pid)"
  ncpu="$(nproc 2>/dev/null || echo '?')"
  clk="$(getconf CLK_TCK 2>/dev/null || echo 100)"
  learn <<EOF
USE method for resources: Utilization (how busy), Saturation (work waiting), Errors.
We start ${CPU_WORKERS} concurrent clients for ${CPU_SECONDS}s. Each one requests the heaviest pages
(owner list, vets list, owner details) as fast as it can. This is a traffic spike: the JVM
(pid ${pid}) does more work, so its CPU rises.  Host CPUs: ${ncpu}
Watch two things: does CPU utilization rise, and does request LATENCY (what users feel) rise too?
EOF

  step "Before the spike"
  collect_red; print_red

  local i start now el t0 t1 c0 c1 live pc rps lat sent before
  LAB_TMP="$(mktemp -d)"
  before="$(prom_value "$Q_TOTAL")"
  start="$(date +%s)"
  for i in $(seq 1 "$CPU_WORKERS"); do
    (
      end=$(( $(date +%s) + CPU_SECONDS ))
      n=0
      while [ "$(date +%s)" -lt "$end" ]; do
        curl -s -o /dev/null --max-time 10 "${APP_URL}/owners?lastName=" || true
        curl -s -o /dev/null --max-time 10 "${APP_URL}/vets.html" || true
        curl -s -o /dev/null --max-time 10 "${APP_URL}/owners/$(( (n % 10) + 1 ))" || true
        n=$((n + 3))
        echo "$n" > "${LAB_TMP}/worker-${i}"
      done
    ) &
    LOAD_PIDS+=("$!")
  done
  ok "${CPU_WORKERS} load workers started"

  step "Watching every 10s"
  printf '  "JVM CPU now" is measured live from /proc. Prometheus averages over the last %s\n' "$WINDOW"
  printf '  and the app pushes metrics every 15s, so its numbers rise later and stay high for a while.\n'
  printf '  %-8s %-14s %-20s %-16s %-14s\n' "elapsed" "JVM CPU now" "Prometheus (cores)" "Prometheus RPS" "home latency"
  t0="$(date +%s.%N)"; c0="$(cpu_ticks "$pid")"
  while :; do
    sleep 10
    now="$(date +%s)"; el=$((now - start))
    t1="$(date +%s.%N)"; c1="$(cpu_ticks "$pid")"
    live="$(awk -v a="$c0" -v b="$c1" -v t0="$t0" -v t1="$t1" -v hz="$clk" 'BEGIN{ if (a=="" || b=="") {print "n/a"; exit} printf "%.2f cores", (b-a)/hz/(t1-t0) }')"
    t0="$t1"; c0="$c1"
    pc="$(fmt_num "$(prom_value "$Q_CPU")")"
    rps="$(fmt_num "$(prom_value "$Q_RATE")")"
    lat="$(http_probe "${APP_URL}/")"; lat="$(fmt_ms "${lat#* }")"
    printf '  %-8s %-14s %-20s %-16s %-14s\n' "${el}s" "$live" "$pc" "$rps" "$lat"
    if [ "$el" -ge "$CPU_SECONDS" ]; then break; fi
  done
  for i in "${LOAD_PIDS[@]}"; do kill "$i" 2>/dev/null || true; done
  wait 2>/dev/null || true
  LOAD_PIDS=()
  sent="$(cat "${LAB_TMP}"/worker-* 2>/dev/null | awk '{s+=$1} END{print s+0}')"
  ok "Load stopped. Requests sent during the spike: ${sent}"

  step "After the spike (Prometheus)"
  wait_for_requests "$before" "$sent"
  collect_red; print_red show

  printf '\n  Watch it in Grafana: %s  (panels: Request rate, p95 latency, JVM CPU)\n' "$DASHBOARD_URL"
  think <<EOF
CPU went up. Did p95 latency go up too? This host has ${ncpu} CPUs. What does headroom mean here?
Run it again with CPU_WORKERS=$(( ncpu == 0 ? 16 : ncpu * 2 )) ./student-lab.sh cpu. What happens to latency and to the error ratio now?
Rate went up together with CPU. Is high CPU a problem by itself, or only when latency or errors follow?
Should you alert on high CPU utilization, or on the latency users feel? When is each useful?
EOF
}

cmd_trace_logs() {
  local tid="${1:-}"
  title "TRACE-LOGS: from a trace to its log lines"
  if [ -z "$tid" ]; then
    learn <<'EOF'
Usage: ./student-lab.sh trace-logs <trace_id>
Copy a trace_id from Jaeger (the long hex ID on a trace page) or from a log line.
Here are recent trace_ids from ERROR lines in the app log that you can try:
EOF
    grep -E ' ERROR .*trace_id=[0-9a-f]{32}' "$APP_LOG" 2>/dev/null \
      | sed -nE 's/^[0-9-]+T([0-9:]+).*trace_id=([0-9a-f]{32}).*\] +[^:]+: (.{0,60}).*/    \2  \1  \3/p' \
      | tac | awk '!seen[$1]++' | head -n 5 || true
    return 0
  fi
  if ! [[ "$tid" =~ ^[0-9a-fA-F]{32}$ ]]; then
    warn "'${tid}' does not look like a trace_id (expected 32 hex characters). Searching anyway."
  fi
  tid="$(echo "$tid" | tr 'A-F' 'a-f')"

  local lines count
  lines="$(grep -F "trace_id=${tid}" "$APP_LOG" 2>/dev/null || true)"
  count="$(printf '%s' "$lines" | grep -c . || true)"
  step "Log lines in ${APP_LOG} with trace_id=${tid}: ${count}"
  if [ -n "$lines" ]; then
    echo "$lines" | pretty_logs
  else
    learn <<EOF
No matches. Common reasons:
  - The request wrote no logs. A normal page load logs nothing; only failures do.
  - PetClinic was restarted since then (./lab.sh run-petclinic starts a new log file).
EOF
  fi
  printf '\n  Trace in Jaeger: %s\n' "$(jaeger_link "$tid")"
  think <<'EOF'
Compare the log timestamps with the span timings in Jaeger. Do they line up?
During an incident, would you start from a log line or from a trace? Why?
EOF
}

cmd_red() {
  title "RED snapshot for ${SVC}"
  if [ -f "$BASELINE_FILE" ]; then
    # shellcheck disable=SC1090
    . "$BASELINE_FILE"
    printf '  Baseline recorded at %s\n\n' "${BASE_TIME:-?}"
  else
    printf '  No baseline saved yet. Run ./student-lab.sh baseline first.\n\n'
  fi
  collect_red; print_red show
  printf '\n  Grafana dashboard: %s\n  Or paste any query into Grafana > Explore: %s/explore\n' "$DASHBOARD_URL" "$GRAFANA_URL"
}

cmd_help() {
  cat <<EOF
${B}Usage:${RST} ./student-lab.sh <command> [args]

${B}Suggested order:${RST}
  1. check                 Is the lab up? Are metrics, traces and logs flowing?
  2. log                   One failing request: its log lines, trace_id and Jaeger link
  3. baseline              ${BASELINE_SECONDS}s of healthy traffic; records your RED baseline
  4. errors                Burst of 500/400/404 errors; compares metrics, traces and logs
  5. cpu                   Traffic spike (${CPU_WORKERS} concurrent clients); watch CPU vs latency
  6. trace-logs <trace_id> All log lines for one trace (no id = list recent ones)
     red                   Current Rate / Errors / Duration / CPU vs baseline, with PromQL

${B}Settings${RST} (environment variables):
  BASELINE_SECONDS=${BASELINE_SECONDS}  ERROR_REQUESTS=${ERROR_REQUESTS}  OK_REQUESTS=${OK_REQUESTS}
  CPU_SECONDS=${CPU_SECONDS}  CPU_WORKERS=${CPU_WORKERS}  METRIC_WAIT=${METRIC_WAIT}  WINDOW=${WINDOW}
  Example: CPU_WORKERS=16 CPU_SECONDS=90 ./student-lab.sh cpu

${B}Where to look${RST} (ports from workspace/.lab_state):
  PetClinic  ${APP_URL}/
  Grafana    ${DASHBOARD_URL}   (Explore: ${GRAFANA_URL}/explore)
  Jaeger     ${JAEGER_URL}/
  Prometheus ${PROM_URL}/
EOF
}

# ------------------------------------------------------------------- main --
case "${CMD}" in
  help|-h|--help) cmd_help; exit 0 ;;
esac
need curl jq awk od

case "${CMD}" in
  check)      cmd_check ;;
  log)        cmd_log ;;
  baseline)   cmd_baseline ;;
  errors)     cmd_errors ;;
  cpu)        cmd_cpu ;;
  trace-logs) cmd_trace_logs "${2:-}" ;;
  red)        cmd_red ;;
  *)          echo "Unknown command: ${CMD}"; echo; cmd_help; exit 1 ;;
esac
