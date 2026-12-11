#!/usr/bin/env bash
# student-lab.sh - guided exercises for the SRE / OpenTelemetry observability lab.
#
# Every command explains what it is about to do and why, does it, measures
# the result in Prometheus, then asks questions to think about.
# Run with no arguments for the suggested order.
set -euo pipefail

# ---------------------------------------------------------------- settings --
LOGIN_URL="${LOGIN_URL:-http://localhost:8085/login}"
STORE_URL="${STORE_URL:-http://localhost:8080/}"
PROM_URL="${PROM_URL:-http://localhost:9090}"
GRAFANA_URL="${GRAFANA_URL:-http://localhost:8080/grafana}"
JAEGER_URL="${JAEGER_URL:-http://localhost:8080/jaeger/ui}"
# Container name, OTel service.name and Prometheus job label are all the same.
SVC="${SVC:-guhatec-login-service}"

BASELINE_SECONDS="${BASELINE_SECONDS:-90}"  # how long baseline traffic runs
ERROR_REQUESTS="${ERROR_REQUESTS:-25}"      # failed logins sent by 'errors'
OK_REQUESTS="${OK_REQUESTS:-10}"            # normal page loads sent by 'errors'
CPU_SECONDS="${CPU_SECONDS:-60}"            # how long the CPU fault lasts
CPU_WORKERS="${CPU_WORKERS:-1}"             # busy loops (each one uses ~1 core)
METRIC_WAIT="${METRIC_WAIT:-120}"           # max seconds to wait for metrics (0 = don't wait)
WINDOW="${WINDOW:-2m}"                      # PromQL range window for rate()
STATE_DIR="${STATE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/student-lab}"
BASELINE_FILE="${STATE_DIR}/baseline"

CMD="${1:-help}"
LAB_TMP=""        # scratch dir for one command, removed on exit
CPU_ACTIVE=""     # set while the CPU fault is running, so Ctrl-C stops it

cleanup() {
  if [ -n "$CPU_ACTIVE" ]; then cpu_stop; fi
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
# learn: a short concept explanation. Reads text from stdin.
learn()  { printf '\n%s[LEARN]%s\n' "$YEL" "$RST"; sed 's/^/  /'; }
# think: questions for the student. Reads text from stdin.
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
SPAN_CALLS="traces_span_metrics_calls_total{service_name=\"${SVC}\",span_kind=\"SPAN_KIND_SERVER\""
Q_RATE="sum(rate(${HTTP_COUNT}}[${WINDOW}]))"
Q_ERR="(sum(rate(${HTTP_COUNT},http_response_status_code=~\"4..|5..\"}[${WINDOW}])) or vector(0)) / ${Q_RATE}"
Q_5XX="(sum(rate(${HTTP_COUNT},http_response_status_code=~\"5..\"}[${WINDOW}])) or vector(0)) / ${Q_RATE}"
Q_TERR="(sum(rate(${SPAN_CALLS},status_code=\"STATUS_CODE_ERROR\"}[${WINDOW}])) or vector(0)) / sum(rate(${SPAN_CALLS}}[${WINDOW}]))"
Q_P95="histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job=\"${SVC}\"}[${WINDOW}])))"
Q_CPU="sum(rate(container_cpu_usage_nanoseconds_total{container_name=\"${SVC}\"}[1m])) / 1e9"
Q_HTTP_TS="max(timestamp(${HTTP_COUNT}}))"
Q_SPAN_TS="max(timestamp(${SPAN_CALLS}}))"

# collect_red: fills R_RATE R_ERR R_5XX R_TERR R_P95 from Prometheus.
collect_red() {
  R_RATE="$(prom_value "$Q_RATE")"
  R_ERR="$(prom_value "$Q_ERR")"
  R_5XX="$(prom_value "$Q_5XX")"
  R_TERR="$(prom_value "$Q_TERR")"
  R_P95="$(prom_value "$Q_P95")"
}

# print_red [show-queries]: prints the RED snapshot, next to the saved baseline if there is one.
print_red() {
  local show="${1:-}" b_rate="" b_err="" b_5xx="" b_terr="" b_p95=""
  if [ -f "$BASELINE_FILE" ]; then
    # shellcheck disable=SC1090
    . "$BASELINE_FILE"
    b_rate="${BASE_RATE:-}"; b_err="${BASE_ERR:-}"; b_5xx="${BASE_5XX:-}"; b_terr="${BASE_TERR:-}"; b_p95="${BASE_P95:-}"
  fi
  local fmt='  %-34s %14s %14s\n'
  printf "$fmt" "${SVC} (last ${WINDOW})" "NOW" "BASELINE"
  printf "$fmt" "R  Rate (requests/second)"        "$(fmt_num "$R_RATE")" "$(fmt_num "$b_rate")"
  [ -n "$show" ] && query "$Q_RATE"
  printf "$fmt" "E  Error ratio (HTTP 4xx+5xx)"    "$(fmt_pct "$R_ERR")"  "$(fmt_pct "$b_err")"
  [ -n "$show" ] && query "$Q_ERR"
  printf "$fmt" "E  Error ratio (HTTP 5xx only)"   "$(fmt_pct "$R_5XX")"  "$(fmt_pct "$b_5xx")"
  [ -n "$show" ] && query "$Q_5XX"
  printf "$fmt" "E  Error ratio (trace spans)"     "$(fmt_pct "$R_TERR")" "$(fmt_pct "$b_terr")"
  [ -n "$show" ] && query "$Q_TERR"
  printf "$fmt" "D  Duration (p95 latency)"        "$(fmt_ms "$R_P95")"   "$(fmt_ms "$b_p95")"
  [ -n "$show" ] && query "$Q_P95"
  if [ -z "$R_RATE" ]; then
    warn "No data yet. Send some traffic (./student-lab.sh baseline) and wait about a minute."
  fi
  return 0
}

# wait_for_export <epoch>: waits until the login service has pushed metrics
# (HTTP and span metrics) newer than <epoch>, so they include our traffic.
wait_for_export() {
  local since="$1" waited=0 http_ts span_ts
  [ "$METRIC_WAIT" -le 0 ] && { warn "METRIC_WAIT=0: not waiting, so the numbers may not include this run yet."; return 0; }
  printf '  Waiting for fresh metrics (the Java agent pushes them every 60s, so this can take up to a minute)...\n'
  while :; do
    http_ts="$(prom_value "$Q_HTTP_TS")"
    span_ts="$(prom_value "$Q_SPAN_TS")"
    if gt "$http_ts" "$since" && gt "$span_ts" "$since"; then
      printf '\r  Fresh metrics arrived after %ss.                    \n' "$waited"
      return 0
    fi
    if [ "$waited" -ge "$METRIC_WAIT" ]; then
      printf '\n'
      warn "No fresh metrics after ${METRIC_WAIT}s. Showing what Prometheus has now. Run './student-lab.sh red' in a minute."
      return 0
    fi
    printf '\r  ...%3ss' "$waited"
    sleep 5
    waited=$((waited + 5))
  done
}

save_baseline() {
  mkdir -p "$STATE_DIR"
  {
    echo "BASE_TIME='$(date '+%Y-%m-%d %H:%M:%S')'"
    echo "BASE_RATE='${R_RATE}'"
    echo "BASE_ERR='${R_ERR}'"
    echo "BASE_5XX='${R_5XX}'"
    echo "BASE_TERR='${R_TERR}'"
    echo "BASE_P95='${R_P95}'"
  } > "$BASELINE_FILE"
}

# ---------------------------------------------------------------- helpers --
# http_probe <curl args...>: prints "<status> <seconds>" for one request.
http_probe() {
  curl -s -o /dev/null -w '%{http_code} %{time_total}' --max-time 10 "$@" 2>/dev/null || echo "000 0"
}

# percentile <p> < numbers: prints the p-th percentile of the numbers on stdin.
percentile() {
  sort -n | awk -v p="$1" '{a[NR]=$1} END{ if(NR==0){print ""; exit} i=int(p*NR+0.999999); if(i<1)i=1; print a[i] }'
}

# show_status_tally <file of status codes>
show_status_tally() {
  sort "$1" | uniq -c | while read -r n code; do
    printf '    HTTP %s x %s\n' "$code" "$n"
  done
}

container_running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || echo false)" = "true" ]
}

require_service() {
  container_running "$SVC" || { bad "Container ${SVC} is not running. Start the lab with ./start-lab.sh"; exit 1; }
}

# pretty_logs: turns JSON log lines on stdin into short readable lines.
pretty_logs() {
  jq -rR 'fromjson? // {message: .}
          | "  \(.["@timestamp"] // "-" | .[11:23])  \(.level // "-" | .[0:5])  trace_id=\(.trace_id // "-")  span_id=\(.span_id // "-")\n      \(.message)"'
}

jaeger_link() { printf '%s/trace/%s' "$JAEGER_URL" "$1"; }

# ================================================================ commands ==

cmd_check() {
  title "CHECK: is the lab up and is telemetry flowing? (L1.2 / L1.3)"
  learn <<'EOF'
Observability uses three signals, and each one travels a different path:
  metrics -> OTel Collector -> Prometheus  (numbers over time: "how much, how fast")
  traces  -> OTel Collector -> Jaeger      (one request across services: "where did the time go")
  logs    -> container stdout (+ OTLP)     (detailed events: "what exactly happened")
A green container does NOT mean telemetry is arriving. Check each path separately.
EOF

  step "1. Containers"
  local c
  for c in "$SVC" frontend-proxy otel-collector prometheus grafana jaeger opensearch; do
    if container_running "$c"; then ok "$c is running"; else bad "$c is not running"; fi
  done

  step "2. Endpoints"
  local name url code
  while read -r name url; do
    code="$(http_probe "$url" | cut -d' ' -f1)"
    if [ "$code" = "200" ]; then ok "$name ($url) -> HTTP $code"; else bad "$name ($url) -> HTTP $code"; fi
  done <<EOF
Login-app ${LOGIN_URL}
Web-store ${STORE_URL}
Grafana ${GRAFANA_URL}/
Jaeger ${JAEGER_URL}/
Prometheus ${PROM_URL}/-/ready
EOF

  step "3. Are metrics from ${SVC} reaching Prometheus?"
  local ts now age
  ts="$(prom_value "$Q_HTTP_TS")"
  now="$(date +%s)"
  if is_num "$ts"; then
    age="$(awk -v n="$now" -v t="$ts" 'BEGIN{printf "%d", n-t}')"
    if [ "$age" -le 120 ]; then ok "Last metric export from ${SVC} was ${age}s ago"
    else warn "Last metric export from ${SVC} was ${age}s ago (expected under 60s). Is the collector healthy?"; fi
  else
    warn "No HTTP metrics from ${SVC} yet. Open ${LOGIN_URL} once and wait about a minute."
  fi
  query "$Q_HTTP_TS"

  step "4. Some metric names you can query (from ${SVC})"
  curl -sf --get "${PROM_URL}/api/v1/label/__name__/values" --data-urlencode "match[]={job=\"${SVC}\"}" 2>/dev/null \
    | jq -r '.data[]' | grep -E '^(http_|jvm_(cpu|memory_used|thread)|process_)' | head -n 15 | sed 's/^/    /' || true

  think <<'EOF'
Which prefix tells you a metric came from the HTTP server, and which from the JVM?
If the containers are all running but step 3 fails, which component would you check next?
EOF
}

cmd_log() {
  title "LOG: one request, its log lines, and its trace (L3.1)"
  require_service
  learn <<'EOF'
The OTel Java agent puts the current trace_id and span_id into every log line.
That is what lets you jump from a log line to its trace, and back again.
We send one failed login with a unique username, so we can find exactly our
request's log lines, however busy the service is.
(Note: opening the login page (GET) writes no log lines at all. Only a login attempt (POST) does.)
EOF

  local run_id since lines tries=0 result
  run_id="student-log-$(date +%H%M%S)-${RANDOM}"
  since="$(date -u -d '-5 seconds' +%Y-%m-%dT%H:%M:%SZ)"

  step "Sending: POST ${LOGIN_URL}  username=${run_id}  password=wrong"
  result="$(http_probe -X POST --data-urlencode "username=${run_id}" --data-urlencode "password=wrong" "$LOGIN_URL")"
  printf '  Response: HTTP %s in %s\n' "${result%% *}" "$(fmt_ms "${result#* }")"

  lines=""
  while [ -z "$lines" ] && [ "$tries" -lt 10 ]; do
    sleep 0.5
    lines="$(docker logs --since "$since" "$SVC" 2>&1 | grep -F "user=${run_id}" || true)"
    tries=$((tries + 1))
  done
  if [ -z "$lines" ]; then
    bad "No log lines found for ${run_id}. Check: docker logs ${SVC} --tail 20"
    return 1
  fi

  step "Raw log line (structured JSON, written by logstash-logback-encoder)"
  echo "$lines" | head -n 1 | sed 's/^/  /'

  step "All log lines for this request (readable)"
  echo "$lines" | pretty_logs

  local tid
  tid="$(echo "$lines" | head -n 1 | jq -r '.trace_id // empty' 2>/dev/null || true)"
  if [ -n "$tid" ]; then
    step "Open this request's trace in Jaeger (it can take ~10s to appear)"
    printf '  %s\n' "$(jaeger_link "$tid")"
    printf '  Then find its logs again with: ./student-lab.sh trace-logs %s\n' "$tid"
  else
    warn "These log lines have no trace_id. Is the OTel Java agent attached (-javaagent)?"
  fi

  think <<'EOF'
Both log lines share the same trace_id AND span_id. Why? (Hint: which span was active when each was written?)
In Jaeger you will see a child span 'verify-credentials' with its own span_id. Why does no log line carry that span_id?
The ERROR line says the login failed. Which HTTP status did the client get, and which span status in Jaeger?
EOF
}

cmd_baseline() {
  title "BASELINE: what does 'normal' look like? (L4.1)"
  require_service
  learn <<EOF
You cannot spot "abnormal" without knowing "normal". We measure the RED signals:
  Rate      how many requests per second
  Errors    what fraction of them fail
  Duration  how long they take (we use p95: 95% of requests are faster than this)
We send steady, healthy traffic for ${BASELINE_SECONDS}s (one login page + one store page every 0.5s).
It runs this long because the Java agent pushes metrics only every 60s.
Shorter runs barely show up in Prometheus.
EOF

  local tmp start end now n=0 r
  LAB_TMP="$(mktemp -d)"; tmp="$LAB_TMP"
  start="$(date +%s)"; end=$((start + BASELINE_SECONDS))

  step "Sending baseline traffic for ${BASELINE_SECONDS}s"
  now="$start"
  while [ "$now" -lt "$end" ]; do
    r="$(http_probe "$LOGIN_URL")"
    echo "${r%% *}" >> "$tmp/codes"; echo "${r#* }" >> "$tmp/times"
    http_probe "$STORE_URL" >/dev/null
    n=$((n + 1))
    now="$(date +%s)"
    printf '\r  %3ss / %ss   login requests sent: %d' "$((now - start))" "$BASELINE_SECONDS" "$n"
    sleep 0.5
  done
  printf '\n'

  step "What the CLIENT saw (measured by this script with curl)"
  show_status_tally "$tmp/codes"
  printf '    p95 latency (client side): %s\n' "$(fmt_ms "$(percentile 0.95 < "$tmp/times")")"

  step "What the SERVER reported (Prometheus)"
  wait_for_export "$(date +%s)"
  collect_red
  rm -f "$BASELINE_FILE"
  print_red show
  if [ -n "$R_RATE" ]; then
    save_baseline
    ok "Baseline saved to ${BASELINE_FILE}. 'errors', 'cpu' and 'red' will compare against it."
    if gt "$R_ERR" 0; then
      warn "The baseline has some errors although this run sent none. They are older failed logins"
      warn "(for example from 'log') that are still inside the ${WINDOW} window. Re-run later for a clean baseline."
    fi
  fi

  printf '\n  Try these queries yourself in Grafana > Explore (%s/explore), data source Prometheus.\n' "$GRAFANA_URL"
  think <<'EOF'
Client-side p95 (curl) and server-side p95 (Prometheus) differ. What is included in one but not the other?
Server p95 is calculated from histogram buckets. Why is it an estimate and not an exact value?
Write down Rate, Error ratio and p95. In the next exercises, which change would worry you most?
EOF
}

cmd_errors() {
  title "ERRORS: a burst of failed logins (L1.4 / L4.2 / L5.1)"
  require_service
  learn <<EOF
We send ${ERROR_REQUESTS} failed logins plus ${OK_REQUESTS} normal page loads, then see how
each signal records the failure:
  HTTP metrics  the app returns 401 Unauthorized, counted as a 4xx error
  traces        the span is marked status=ERROR with the exception attached
  logs          an ERROR-level line with the same trace_id
A common alert rule is "error ratio above 5% for N minutes". We will check if that would fire.
EOF

  step "Before the burst"
  collect_red; print_red

  local tmp run_id since i r tid
  LAB_TMP="$(mktemp -d)"; tmp="$LAB_TMP"
  run_id="student-err-$(date +%H%M%S)-${RANDOM}"
  since="$(date -u -d '-5 seconds' +%Y-%m-%dT%H:%M:%SZ)"

  step "Sending ${ERROR_REQUESTS} failed logins (username=${run_id}-N) and ${OK_REQUESTS} page loads"
  for i in $(seq 1 "$ERROR_REQUESTS"); do
    r="$(http_probe -X POST --data-urlencode "username=${run_id}-${i}" --data-urlencode "password=wrong" "$LOGIN_URL")"
    echo "${r%% *}" >> "$tmp/codes"
    printf '\r  failed logins sent: %d/%d' "$i" "$ERROR_REQUESTS"
    sleep 0.2
  done
  printf '\n'
  for i in $(seq 1 "$OK_REQUESTS"); do
    r="$(http_probe "$LOGIN_URL")"
    echo "${r%% *}" >> "$tmp/codes"
    sleep 0.2
  done

  step "What the CLIENT saw"
  show_status_tally "$tmp/codes"
  if grep -qx 200 "$tmp/codes" && ! grep -qvx 200 "$tmp/codes"; then
    warn "Every request returned 200: the app is not reporting failed logins as HTTP errors."
    warn "HTTP-based error metrics and alerts will NOT see this burst. Only traces and logs will."
  fi

  step "What the SERVER reported (Prometheus)"
  wait_for_export "$(date +%s)"
  collect_red; print_red show

  step "Would a '>5% error ratio' alert fire?"
  query "${Q_ERR} > 0.05"
  if gt "$R_ERR" 0.05; then
    printf '  %sYES%s: error ratio is %s, above the 5%% threshold.\n' "$RED" "$RST" "$(fmt_pct "$R_ERR")"
  else
    printf '  %sNO%s: error ratio is %s.\n' "$GRN" "$RST" "$(fmt_pct "$R_ERR")"
  fi
  if gt "$R_5XX" 0.05; then
    printf '  A 5xx-only alert %sWOULD%s fire (%s).\n' "$RED" "$RST" "$(fmt_pct "$R_5XX")"
  else
    printf '  A 5xx-only alert would %sNOT%s fire (%s): no server-side failures.\n' "$GRN" "$RST" "$(fmt_pct "$R_5XX")"
  fi
  local firing
  firing="$(curl -sf "${PROM_URL}/api/v1/alerts" 2>/dev/null | jq -r '[.data.alerts[] | select(.state=="firing")] | length' 2>/dev/null || echo 0)"
  printf '  Alerts currently firing in Prometheus: %s. Also check Grafana > Alerting (%s/alerting/list).\n' "$firing" "$GRAFANA_URL"
  printf '  %sNo alert rule exists for %s yet. Writing one with the PromQL above is a good exercise.%s\n' "$DIM" "$SVC" "$RST"

  step "The same failures in the logs"
  local loglines count
  loglines="$(docker logs --since "$since" "$SVC" 2>&1 | grep -F "user=${run_id}-" | grep -F '"level":"ERROR"' || true)"
  count="$(printf '%s' "$loglines" | grep -c . || true)"
  printf '  ERROR log lines from this burst: %s (expected %s)\n' "$count" "$ERROR_REQUESTS"
  if [ -n "$loglines" ]; then
    echo "$loglines" | head -n 1 | pretty_logs
    tid="$(echo "$loglines" | head -n 1 | jq -r '.trace_id // empty' 2>/dev/null || true)"
    [ -n "$tid" ] && printf '  One failed request in Jaeger: %s\n' "$(jaeger_link "$tid")"
  fi

  think <<'EOF'
The 4xx+5xx ratio jumped but the 5xx-only ratio did not. A user typing a wrong password: should that page an on-call engineer at 3am?
Which error ratio would you use in an SLO for this login service, and why?
A sudden spike of 401s from one IP could be an attack (credential stuffing). Which signal would you alert on for that?
The trace error ratio counts spans with status=ERROR. Who decided these spans are errors: the agent, or the app code? (Look at LoginController.java.)
EOF
}

cpu_stop() {
  docker exec "$SVC" pkill -f 'while :; do :; done' >/dev/null 2>&1 || true
}

cmd_cpu() {
  title "CPU: a noisy process inside the container (L4.2)"
  require_service
  local ncpu limit
  ncpu="$(docker info --format '{{.NCPU}}' 2>/dev/null || echo '?')"
  limit="$(docker inspect -f '{{.HostConfig.NanoCpus}}' "$SVC" 2>/dev/null || echo 0)"
  if is_num "$limit" && [ "$limit" -gt 0 ]; then
    limit="$(awk -v n="$limit" 'BEGIN{printf "%.1f cores", n/1e9}')"
  else
    limit="none (it may use all ${ncpu} host CPUs)"
  fi
  learn <<EOF
USE method for resources: Utilization (how busy), Saturation (work waiting), Errors.
We start ${CPU_WORKERS} busy loop(s) inside ${SVC} for ${CPU_SECONDS}s. Each loop uses about 1 CPU core.
  Host CPUs: ${ncpu}    Container CPU limit: ${limit}
Watch two things: does CPU utilization rise, and does request LATENCY (what users feel) rise too?
EOF

  local base_cpu
  base_cpu="$(prom_value "$Q_CPU")"
  step "Before: container CPU = $(fmt_num "$base_cpu") cores"
  query "$Q_CPU"

  local i
  CPU_ACTIVE=1
  for i in $(seq 1 "$CPU_WORKERS"); do
    docker exec -d "$SVC" timeout "$CPU_SECONDS" sh -c 'while :; do :; done'
  done
  sleep 1
  local running
  running="$(docker exec "$SVC" pgrep -c -f '^sh -c while :; do :; done' 2>/dev/null || echo 0)"
  if [ "$running" -lt 1 ]; then
    bad "The CPU load did not start. Nothing to observe."
    return 1
  fi
  ok "${running} busy loop process(es) running inside ${SVC}"

  step "Watching every 10s"
  printf '  docker stats is live. Prometheus averages over the last 1m (rate(...[1m])),\n'
  printf '  so its number climbs slowly and stays high for a while after the fault ends.\n'
  printf '  %-8s %-18s %-22s %-18s\n' "elapsed" "docker stats CPU" "Prometheus (cores)" "login latency"
  local start now el ds pc lat
  start="$(date +%s)"
  while :; do
    now="$(date +%s)"; el=$((now - start))
    ds="$(docker stats --no-stream --format '{{.CPUPerc}}' "$SVC" 2>/dev/null || echo '?')"
    pc="$(fmt_num "$(prom_value "$Q_CPU")")"
    lat="$(http_probe "$LOGIN_URL")"; lat="$(fmt_ms "${lat#* }")"
    printf '  %-8s %-18s %-22s %-18s\n' "${el}s" "$ds" "$pc" "$lat"
    [ "$el" -ge "$CPU_SECONDS" ] && break
    sleep 8
  done
  cpu_stop
  CPU_ACTIVE=""
  ok "CPU fault stopped."

  think <<EOF
CPU went up by about ${CPU_WORKERS} core(s). Did login latency change? This host has ${ncpu} CPUs. What does headroom mean here?
Run it again with CPU_WORKERS=${ncpu} ./student-lab.sh cpu to saturate the host. What happens to latency now, and to the other demo services?
The busy loop is a separate process, not the JVM. Would jvm_cpu_recent_utilization_ratio show it? Which metric did?
Should you alert on high CPU utilization, or on the latency users feel? When is each useful?
EOF
}

cmd_trace_logs() {
  local tid="${1:-}"
  title "TRACE-LOGS: from a trace to its log lines (L4.3)"
  require_service
  if [ -z "$tid" ]; then
    learn <<'EOF'
Usage: ./student-lab.sh trace-logs <trace_id>
Copy a trace_id from Jaeger (the long hex ID shown on a trace page) or from a log line.
Here are some recent trace_ids from this service's logs that you can try:
EOF
    docker logs --tail 200 "$SVC" 2>&1 | jq -rR 'fromjson? | select(.trace_id) | "\(.trace_id)  \(.message[0:70])"' 2>/dev/null \
      | tac | awk '!seen[$1]++' | head -n 5 | sed 's/^/    /'
    return 0
  fi
  if ! [[ "$tid" =~ ^[0-9a-fA-F]{32}$ ]]; then
    warn "'${tid}' does not look like a trace_id (expected 32 hex characters). Searching anyway."
  fi
  tid="$(echo "$tid" | tr 'A-F' 'a-f')"

  local lines count
  lines="$(docker logs "$SVC" 2>&1 | grep -F "$tid" || true)"
  count="$(printf '%s' "$lines" | grep -c . || true)"
  step "Log lines in ${SVC} with trace_id=${tid}: ${count}"
  if [ -n "$lines" ]; then
    echo "$lines" | pretty_logs
  else
    learn <<EOF
No matches. Common reasons:
  - The trace is from another service (for example the web store). Only ${SVC} is searched.
  - The request wrote no logs. A plain page load (GET /login) logs nothing.
  - The container was recreated since then. 'docker logs' only covers the current container.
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
  printf '\n  Paste any query into Grafana > Explore: %s/explore\n' "$GRAFANA_URL"
}

cmd_help() {
  cat <<EOF
${B}Usage:${RST} ./student-lab.sh <command> [args]

${B}Suggested order:${RST}
  1. check                 Is the lab up? Are metrics, traces and logs flowing?       (L1.2 / L1.3)
  2. log                   One request: its JSON log lines, trace_id and Jaeger link (L3.1)
  3. baseline              ${BASELINE_SECONDS}s of healthy traffic; records your RED baseline     (L4.1)
  4. errors                Failed-login burst; compares HTTP, trace and log views    (L1.4 / L4.2 / L5.1)
  5. cpu                   Busy loop in the container; watch CPU vs latency          (L4.2)
  6. trace-logs <trace_id> All log lines for one trace (no id = list recent ones)    (L4.3)
     red                   Current Rate / Errors / Duration vs baseline, with PromQL

${B}Settings${RST} (environment variables):
  BASELINE_SECONDS=${BASELINE_SECONDS}  ERROR_REQUESTS=${ERROR_REQUESTS}  OK_REQUESTS=${OK_REQUESTS}
  CPU_SECONDS=${CPU_SECONDS}  CPU_WORKERS=${CPU_WORKERS}  METRIC_WAIT=${METRIC_WAIT}  WINDOW=${WINDOW}
  Example: CPU_WORKERS=4 CPU_SECONDS=90 ./student-lab.sh cpu

${B}Where to look:${RST}
  Grafana  ${GRAFANA_URL}/     (Explore: ${GRAFANA_URL}/explore)
  Jaeger   ${JAEGER_URL}/
  Prometheus ${PROM_URL}/
EOF
}

# ------------------------------------------------------------------- main --
case "${CMD}" in
  help|-h|--help) cmd_help; exit 0 ;;
esac
need docker curl jq awk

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
