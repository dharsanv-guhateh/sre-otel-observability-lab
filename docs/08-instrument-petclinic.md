# Module 08 - Connect PetClinic: one request, every tool

**Time:** about 40 minutes
**You will:** add the OpenTelemetry Java agent to the PetClinic service (no code change), produce
some traffic and some errors, and follow them through Prometheus, Grafana, Jaeger and OpenSearch.
At the end, the PetClinic dashboard is provisioned in Grafana from a file.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. The Java agent

The agent is one jar. Loaded with `-javaagent`, it instruments Spring MVC, Tomcat, JDBC, the HTTP
clients and the logging library **while the classes load**: traces, metrics and logs without any
change to the code.

<!-- run: machine -->
```bash
mkdir -p ~/sre-lab-downloads && cd ~/sre-lab-downloads
BASE="https://github.com/open-telemetry/opentelemetry-java-instrumentation/releases/download/v${OTEL_JAVA_AGENT_VERSION}"
curl -fsSL -o "opentelemetry-javaagent-${OTEL_JAVA_AGENT_VERSION}.jar" "${BASE}/opentelemetry-javaagent.jar"
curl -fsSL -o "opentelemetry-javaagent-${OTEL_JAVA_AGENT_VERSION}.checksums.txt" "${BASE}/checksums.txt"
# The checksum file names the jar "opentelemetry-javaagent.jar": compare the hash only.
EXPECTED="$(awk '$2 == "opentelemetry-javaagent.jar" {print $1}' "opentelemetry-javaagent-${OTEL_JAVA_AGENT_VERSION}.checksums.txt")"
echo "${EXPECTED}  opentelemetry-javaagent-${OTEL_JAVA_AGENT_VERSION}.jar" | sha256sum --check
sudo install -m 644 "opentelemetry-javaagent-${OTEL_JAVA_AGENT_VERSION}.jar" /opt/petclinic/opentelemetry-javaagent.jar
ls -l /opt/petclinic/
```

## 2. Tell the app where to send

All agent settings are environment variables in `/etc/petclinic/petclinic.env`. Render the new
version and compare it with the one from Module 02:

<!-- run: machine -->
```bash
render configs/petclinic/petclinic-otel.env > /tmp/petclinic-otel.env
diff /etc/petclinic/petclinic.env /tmp/petclinic-otel.env || true
sudo install -m 644 /tmp/petclinic-otel.env /etc/petclinic/petclinic.env && rm -f /tmp/petclinic-otel.env
```

The important lines:

- `-javaagent:/opt/petclinic/opentelemetry-javaagent.jar` loads the agent.
- `OTEL_SERVICE_NAME=spring-petclinic`: the name in Jaeger, and the `job` label in Prometheus.
- `OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318` (your `OTEL_HTTP_PORT`): the local Collector.
  The app knows nothing about Prometheus, Jaeger or OpenSearch.

## 3. Restart the app

<!-- run: machine -->
```bash
sudo systemctl restart petclinic
wait_http "http://localhost:${APP_PORT}/" 180
sudo journalctl -u petclinic --no-pager -n 300 | grep 'opentelemetry-javaagent - version' | tail -n 1 | cut -c1-200
ps -o rss=,args= -C java | grep petclinic | awk '{printf "PetClinic memory now: %d MB\n", $1/1024}'
echo "PetClinic: http://localhost:${APP_PORT}"
```

The agent prints its version at start. Startup takes a few seconds longer, and the process uses
more memory: that is the price of the instrumentation.

## 4. Traffic, and a few errors

Click around in the browser, or let `curl` do it: normal pages, a search, and `/oups`, which fails
on purpose.

<!-- run: machine -->
```bash
for i in $(seq 1 30); do
  for path in / /owners/find "/owners?lastName=" /owners/1 /vets.html /oups; do
    curl -s -o /dev/null "http://localhost:${APP_PORT}${path}"
  done
done
echo "sent 180 requests, 30 of them to /oups"
sleep 40   # the agent exports every 15 s, Prometheus scrapes every 15 s
```

## 5. Metrics in Prometheus

<!-- run: machine -->
```bash
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- requests per page and status code, since the start:"
q 'sum by (http_route, http_response_status_code) (http_server_request_duration_seconds_count{job="spring-petclinic"})'
echo "--- JVM heap used, MB:"
q 'sum(jvm_memory_used_bytes{job="spring-petclinic", jvm_memory_type="heap"}) / 1e6'
```

The `job` label is `spring-petclinic`, from `OTEL_SERVICE_NAME` (thanks to `honor_labels`). Try
these in the Prometheus or Grafana Explore UI, the **R**ate, **E**rrors and **D**uration of the
service:

```promql
sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[1m]))
sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic", http_response_status_code=~"5.."}[1m]))
histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job="spring-petclinic"}[5m])))
```

## 6. Traces in Jaeger, logs in OpenSearch: one error, both sides

Find an error log of `/oups` in OpenSearch (severity 17 and above = ERROR; Tomcat logs it as
`SEVERE`), take its trace ID, and open the same request in Jaeger:

<!-- run: machine -->
```bash
curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq -c .
os_curl '/ss4o_logs-*/_count' | jq -c '{all_log_records: .count}'
HIT="$(os_curl '/ss4o_logs-*/_search?q=severity.number:>=17&size=1&sort=@timestamp:desc' | jq -c '.hits.hits[0]._source')"
echo "$HIT" | jq '{"@timestamp", severity: .severity.text, traceId, body: (.body | tostring | .[0:150])}'
TID="$(echo "$HIT" | jq -r .traceId)"
echo "--- the same trace in Jaeger (spans: name, duration in ms):"
curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/traces/${TID}" \
  | jq -r '.result.resourceSpans[].scopeSpans[].spans[] | "\(.name)  \(((.endTimeUnixNano|tonumber) - (.startTimeUnixNano|tonumber)) / 1e6)"'
echo ""
echo "Open it: http://localhost:${JAEGER_UI_PORT}/trace/${TID}"
```

In the Jaeger UI, the trace shows the request `GET /oups`, marked as an error, with the exception
in its events. The log record in OpenSearch has the same trace ID: from a log line you go straight
to the request that wrote it, and back.

## 7. The PetClinic dashboard, provisioned

The dashboard is a JSON file in the lab (`grafana/dashboards/petclinic-red.json`). Install it into
the folder Grafana watches (Module 04); its links point to your Jaeger:

<!-- run: machine -->
```bash
sed "s|__JAEGER_URL__|http://localhost:${JAEGER_UI_PORT}|g" grafana/dashboards/petclinic-red.json \
  | sudo install -m 644 /dev/stdin /var/lib/grafana/dashboards/sre-lab/petclinic-red.json
sleep 35   # Grafana looks for new dashboard files every 30 s
grafana_curl '/api/search?type=dash-db' | jq -r '.[] | "\(.folderTitle) / \(.title)  ->  http://localhost:'"${GRAFANA_PORT}"'\(.url)"'
grafana_curl /api/datasources/uid/lab-opensearch/health | jq -r '"OpenSearch data source: " + .status + ": " + .message'
```

Open the dashboard link it printed. Rate, errors and latency of PetClinic; the error panel shows
the `/oups` requests. In *Explore*, choose **OpenSearch logs (SRE lab)**, query type *Logs*: the
application's log lines, as the `grafana` user sees them.

## 8. Everything in one place

<!-- run: machine -->
```bash
lab_urls
```

Every line must answer (`200`, or `401`/`302` where a login is needed). That is the complete lab:

| Tool | What you see there |
|---|---|
| PetClinic | the application |
| Prometheus | metrics: app (`job="spring-petclinic"`), machine (`system_*`), Collector (`otelcol_*`) |
| Grafana | the PetClinic dashboard, Explore for metrics and logs |
| Jaeger | every request as a trace |
| OpenSearch | every log line, with its trace ID (API; Grafana shows them) |

**Question 8.1** - Stop the Collector (`sudo systemctl stop otelcol-contrib`) and use PetClinic.
Does the app notice? What do you see in its journal, and in Prometheus after a minute? Start the
Collector again.

**Question 8.2** - The agent added traces, metrics and logs to an app whose code you never
touched. What can it **not** know, that a developer would have to add by hand?

## 9. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-08-telemetry.sh
```

**Next:** SRE exercises (Module 09, coming next): SLOs, alerts, incident drills.
