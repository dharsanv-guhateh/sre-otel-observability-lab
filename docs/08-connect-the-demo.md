# Module 08 - Connect the shop: agent to gateway

**Time:** about 30 minutes
**You will:** configure the demo's own Collector (the **agent**) to send everything to the Collector
you installed (the **gateway**), then find the shop's traces in Jaeger, its metrics in Prometheus
and its logs in OpenSearch.

```
  Docker                                         this machine (systemd)
  shop services --OTLP--> demo's Collector  ---->  your Collector  --> Prometheus, Jaeger, OpenSearch
                          (agent)    host.docker.internal:4318   (gateway)
```

This is how companies run it: an agent next to the applications, a gateway in front of the
storage. The shop's code and the tools stay untouched: only the agent's export settings change.

<!-- run: machine -->
```bash
source "$LAB_DIR/bin/lab-env.sh"
cd "$LAB_DIR"
```

## 1. The road between them

Both ends are ready already. The gateway listens on the docker0 bridge address (Module 07), and the
demo's Collector knows that address as `host.docker.internal` (the lab's compose file, Module 02):

<!-- run: machine -->
```bash
sudo ss -ltn "sport = :${OTEL_HTTP_PORT}"               # 127.0.0.1 and the docker0 address
sudo docker inspect otel-collector --format 'extra hosts of the demo Collector: {{.HostConfig.ExtraHosts}}'
# Can a container reach the gateway? (curlimages/curl is a tiny image with only curl in it)
sudo docker run --rm --add-host host.docker.internal:host-gateway curlimages/curl:8.11.1 \
  -s -o /dev/null -w 'container -> gateway: HTTP %{http_code} (405 = it answers, GET is just not allowed)\n' \
  "http://host.docker.internal:${OTEL_HTTP_PORT}/v1/traces"
```

## 2. Hands-on task: the agent's exporter

The demo loads `src/otel-collector/otelcol-config-extras.yml` **last**, on top of its own config:
the place for your changes. Start from the lab's starter file, read the task in it, and fill in the
two `TODO`s with an editor:

<!-- run: skip-test (students edit the file; the harness installs the solution in the next block) -->
```bash
cp configs/otel-demo/otelcol-config-extras.starter.yml ~/opentelemetry-demo/src/otel-collector/otelcol-config-extras.yml
echo "Your OTEL_HTTP_PORT is ${OTEL_HTTP_PORT}"
nano ~/opentelemetry-demo/src/otel-collector/otelcol-config-extras.yml
```

<details>
<summary>Stuck? The solution, and the command that installs it</summary>

`configs/otel-demo/otelcol-config-extras.yml` in the lab:

```yaml
exporters:
  otlp_http/laptop:
    endpoint: http://host.docker.internal:4318
    tls:
      insecure: true
    sending_queue:
      batch:

service:
  pipelines:
    traces:
      exporters: [debug, span_metrics, otlp_http/laptop]
    metrics:
      exporters: [debug, otlp_http/laptop]
    logs:
      exporters: [debug, otlp_http/laptop]
```

Why `span_metrics` in the traces pipeline? It is a **connector**: it turns every span into request,
error and duration metrics (`traces_span_metrics_*`), which come out in the metrics pipeline. Your
dashboards and alerts in Modules 09-10 are built on them.

</details>

To compare your file with the solution (no output = the same), or to install the solution:

<!-- run: machine -->
```bash
diff <(render configs/otel-demo/otelcol-config-extras.yml | grep -v '^#') \
     <(grep -v '^#' ~/opentelemetry-demo/src/otel-collector/otelcol-config-extras.yml) || true
render configs/otel-demo/otelcol-config-extras.yml > ~/opentelemetry-demo/src/otel-collector/otelcol-config-extras.yml
```

## 3. Restart the agent

The file is mounted into the container: restart the demo's Collector so it reads it, and check its
log for errors:

<!-- run: machine -->
```bash
demo_compose restart otel-collector
sleep 20
demo_compose ps otel-collector --format '{{.Service}}: {{.Status}}'
demo_compose logs --since 30s otel-collector | grep -iE 'everything is ready|laptop|invalid|unmarshal' | cut -c1-220 || true
```

`Everything is ready`, and no line about `otlp_http/laptop`: the agent exports to your gateway. A
typo in the file makes the Collector exit at once, with the reason in that log
(`demo_compose logs otel-collector`). The demo's Collector also logs some `error` lines of its own
(for example from its `postgresql` receiver): they were there before your change.

## 4. Is data arriving at the gateway?

The gateway counts everything it receives, per receiver. Look at `otlp/demo`:

<!-- run: machine -->
```bash
sleep 30
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- spans, metric points and log records received from the demo:"
q 'sum by (receiver) (otelcol_receiver_accepted_spans_total{receiver="otlp/demo"})'
q 'sum by (receiver) (otelcol_receiver_accepted_metric_points_total{receiver="otlp/demo"})'
q 'sum by (receiver) (otelcol_receiver_accepted_log_records_total{receiver="otlp/demo"})'
echo "--- and nothing failed to export:"
q 'sum by (exporter) (otelcol_exporter_send_failed_spans_total) + sum by (exporter) (otelcol_exporter_send_failed_log_records_total)' || true
```

## 5. The shop in every tool

The **span metrics** (requests, errors and duration per service, made from the traces) come last:
the demo's `span_metrics` connector adds the spans up and sends the totals only **once a minute**,
and Prometheus scrapes the gateway every 15 seconds. Right after a restart of the demo's Collector
they can take up to 2 minutes; the first lines of the block wait for them.

<!-- run: machine -->
```bash
echo "waiting for the first span metrics (sent once a minute)..."
for i in $(seq 1 24); do
  [ -n "$(curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode 'query=count(traces_span_metrics_calls_total)' | jq -r '.data.result[]?.value[1]')" ] && break
  sleep 10
done
sleep 30   # a rate needs at least two scrapes
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- Jaeger: services that sent traces"
curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq -r '.services | join(", ")'
echo "--- Prometheus: requests per second per service (from the span metrics)"
q 'sort_desc(sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}[2m])))'
echo "--- OpenSearch: log records per service"
os_curl '/ss4o_logs-*/_search?size=0' -H 'Content-Type: application/json' \
  -d '{"aggs": {"svc": {"terms": {"field": "resource.service.name.keyword", "size": 20}}}}' \
  | jq -r '.aggregations.svc.buckets[] | "\(.key)  \(.doc_count)"'
```

Now open them in the browser:

- **Jaeger** (`lab_urls` shows the address): choose the service `frontend-proxy` and *Find Traces*.
  Open one trace: one click in the shop passes through many services, in different languages.
  *System Architecture* draws the services and who calls whom.
- **Prometheus**: query `traces_span_metrics_calls_total`, and look at the labels
  (`service_name`, `span_name`, `status_code`).
- **Grafana > Explore**: the data source **OpenSearch logs (SRE lab)**, query type *Logs*: the
  shop's log lines, as the read-only `grafana` user sees them. Click a line: it has a `traceId`.

**Question 8.1** - Stop the gateway (`sudo systemctl stop otelcol-contrib`) for a minute and watch
`demo_compose logs -f otel-collector`. What does the agent do with the data it cannot send? What do
you see in Jaeger for that minute? Start the gateway again.

**Question 8.2** - The demo's Collector also collects metrics the apps do not send themselves:
look for `container_*`, `redis_*` and `postgresql_*` in Prometheus. Which receivers in the demo's
`src/otel-collector/otelcol-config.yml` produce them?

## 6. Check your work

<!-- run: machine -->
```bash
"$LAB_DIR"/verify/verify-08-demo-telemetry.sh
```

**Next:** [Module 09 - Dashboards in Grafana](09-grafana-dashboards.md)
