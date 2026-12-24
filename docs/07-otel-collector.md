# Module 07 - The OpenTelemetry Collector

**Time:** about 45 minutes
**You will:** install the OpenTelemetry Collector (contrib distribution) from its `.deb` package
(checksum checked), give it its own OpenSearch user, write its configuration (receivers,
processors, exporters, pipelines), add it to Prometheus, and test every pipeline **before** the
application is connected.

This Collector is the **gateway** of the machine: the only door into the monitoring tools. The
shop's own Collector (the **agent**, in Docker) will send it traces, metrics and logs over OTLP
(Module 08). The gateway also reads this machine's metrics (CPU, memory, disk, network) with
`hostmetrics`, and sends each signal to its store:

```
demo's Collector --OTLP--> [otlp/demo receiver] --traces---> [otlp/jaeger exporter] ---> Jaeger
(agent, in Docker)                              --metrics--> [prometheus exporter]  <--- Prometheus scrapes
this host -------------->  [hostmetrics]        --metrics--^
                                                --logs-----> [opensearch exporter]  ---> OpenSearch
```

Why a gateway, and not the demo's Collector straight to the tools? The tools' addresses, logins and
passwords stay in **one** place, on this machine. Applications only need to know the gateway.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Choose the ports

| Variable | Default | What |
|---|---|---|
| `OTEL_GRPC_PORT` | 4317 | OTLP over gRPC: apps send here |
| `OTEL_HTTP_PORT` | 4318 | OTLP over HTTP: on 127.0.0.1 for local programs, and on the docker0 bridge address for the demo's Collector |
| `OTEL_PROM_PORT` | 8889 | The metrics page Prometheus scrapes |
| `OTEL_METRICS_PORT` | 8888 | The Collector's own metrics (is it healthy, does it drop data?) |
| `OTEL_HEALTH_PORT` | 13133 | Health check: 200 while it runs |

Choose them **before** installing: the package starts the Collector at once, with an example
config that uses some of these default ports.

<!-- run: machine -->
```bash
choose_port OTEL_GRPC_PORT 4317
choose_port OTEL_HTTP_PORT 4318
choose_port OTEL_PROM_PORT 8889
choose_port OTEL_METRICS_PORT 8888
choose_port OTEL_HEALTH_PORT 13133
# The docker0 bridge address: the demo's containers reach this machine there
save_var DOCKER_BRIDGE_IP "$(ip -4 -o addr show docker0 | awk '{print $4}' | cut -d/ -f1)"
echo "docker0 bridge address: ${DOCKER_BRIDGE_IP:?Docker is not running - Module 02}"
```

## 2. Download, check, install

<!-- run: machine -->
```bash
ARCH="$(dpkg --print-architecture)"
mkdir -p ~/sre-lab-downloads && cd ~/sre-lab-downloads
BASE="https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/v${OTELCOL_VERSION}"
DEB="otelcol-contrib_${OTELCOL_VERSION}_linux_${ARCH}.deb"
curl -fsSLO "${BASE}/${DEB}"
curl -fsSL -o "otelcol-contrib_${OTELCOL_VERSION}_checksums.txt" "${BASE}/opentelemetry-collector-releases_otelcol-contrib_checksums.txt"
sha256sum --check --ignore-missing "otelcol-contrib_${OTELCOL_VERSION}_checksums.txt"
sudo dpkg -i "$DEB"
sudo apt-mark hold otelcol-contrib
otelcol-contrib --version
```

See what the package installed:

<!-- run: machine -->
```bash
dpkg -L otelcol-contrib
systemctl cat otelcol-contrib | grep -E '^(User|EnvironmentFile|ExecStart)='
sudo cat /etc/otelcol-contrib/otelcol-contrib.conf
systemctl is-active otelcol-contrib || true
```

The unit runs `otelcol-contrib $OTELCOL_OPTIONS` as user `otelcol-contrib`, with options and other
variables from `/etc/otelcol-contrib/otelcol-contrib.conf`. It is already running, with the
package's **example** config (`/etc/otelcol-contrib/config.yaml`), which you replace now.

## 3. An OpenSearch user for the Collector

Like Grafana, the Collector gets its own OpenSearch user, with exactly the rights it needs: create
the `ss4o_logs-*` indices and write documents into them. Nothing else.

<!-- run: machine -->
```bash
cat configs/opensearch/role-logs-writer.json
os_curl /_plugins/_security/api/roles/sre_logs_writer -X PUT \
  -H 'Content-Type: application/json' --data-binary @configs/opensearch/role-logs-writer.json | jq -c .

OTELCOL_OS_PW="$(openssl rand -base64 24 | tr -d '/+=')"
printf '{"password": "%s", "description": "SRE lab: OpenTelemetry Collector, writes logs"}' "$OTELCOL_OS_PW" \
  | os_curl /_plugins/_security/api/internalusers/otelcol -X PUT \
      -H 'Content-Type: application/json' --data-binary @- | jq -c .
os_curl /_plugins/_security/api/rolesmapping/sre_logs_writer -X PUT \
  -H 'Content-Type: application/json' --data-binary '{"users": ["otelcol"]}' | jq -c .

# The password goes into the Collector's environment file only: root:otelcol-contrib, mode 640
ENVF="$(cat configs/otelcol/otelcol-contrib.conf)"
printf '%s\n' "${ENVF//OTELCOL_OS_PASSWORD/$OTELCOL_OS_PW}" \
  | sudo install -m 640 -o root -g otelcol-contrib /dev/stdin /etc/otelcol-contrib/otelcol-contrib.conf
unset OTELCOL_OS_PW ENVF
sudo ls -l /etc/otelcol-contrib/
```

## 4. The configuration

Read `configs/otelcol/config.yaml` first: every part has a comment. Then install and **validate**
it (the `validate` command checks the file without starting anything):

<!-- run: machine -->
```bash
sudo test -f /etc/otelcol-contrib/config.yaml.package-example \
  || sudo cp /etc/otelcol-contrib/config.yaml /etc/otelcol-contrib/config.yaml.package-example
render configs/otelcol/config.yaml | sudo install -m 640 -o root -g otelcol-contrib /dev/stdin /etc/otelcol-contrib/config.yaml
sudo -u otelcol-contrib otelcol-contrib validate --config=/etc/otelcol-contrib/config.yaml && echo "config is valid"
```

Four things to notice in the file:

- **Two receivers, three pipelines.** `otlp` (127.0.0.1) and `otlp/demo` (the docker0 bridge
  address) feed the traces, metrics and logs pipelines: the Collector sorts the data by signal.
  The bridge address is reachable from containers on this machine, but not from the network.
- **`memory_limiter` first** in every pipeline: under overload the Collector refuses data (the app
  retries) instead of being killed for using too much memory.
- **`${env:OPENSEARCH_PASSWORD}`**: the password is not in the config file, which you may share,
  print or commit; only in the environment file.
- **Plain OTLP and gRPC** (`tls: insecure`), because both ends are on this machine. Between
  machines, this would be TLS (see Appendix A).

## 5. Restart and check

The `otlp/demo` receiver needs the docker0 address, which exists only once Docker runs. A systemd
drop-in starts the Collector after Docker (and retries if it fails):

<!-- run: machine -->
```bash
cat configs/otelcol/sre-lab.conf
sudo install -d -m 755 /etc/systemd/system/otelcol-contrib.service.d
sudo install -m 644 configs/otelcol/sre-lab.conf /etc/systemd/system/otelcol-contrib.service.d/sre-lab.conf
sudo systemctl daemon-reload
sudo systemctl restart otelcol-contrib
wait_http "http://localhost:${OTEL_HEALTH_PORT}/"
curl -s "http://localhost:${OTEL_HEALTH_PORT}/" | jq -c .
systemctl status otelcol-contrib --no-pager --lines=0
sudo ss -ltnp | grep -E ":(${OTEL_GRPC_PORT}|${OTEL_HTTP_PORT}|${OTEL_PROM_PORT}|${OTEL_METRICS_PORT}|${OTEL_HEALTH_PORT}) "
sudo journalctl -u otelcol-contrib --no-pager -n 20 | grep -iE 'everything is ready|error' | cut -c1-220 || true
```

`Everything is ready. Begin running and processing data.` and no errors: the Collector runs your
config. Its metrics page already shows the machine's metrics:

<!-- run: machine -->
```bash
sleep 35   # hostmetrics reads every 30 seconds
curl -s "http://localhost:${OTEL_PROM_PORT}/metrics" | grep -E '^system_(cpu_load_average_1m|memory_usage_bytes)' | sed -n 1,5p
```

## 6. Prometheus scrapes the Collector

Add the Collector's two jobs to Prometheus in its own file, check, and reload (no restart):

<!-- run: machine -->
```bash
render configs/prometheus/otel-collector.yml | sudo install -m 644 /dev/stdin /etc/prometheus/scrape.d/otel-collector.yml
cat /etc/prometheus/scrape.d/otel-collector.yml
promtool check config /etc/prometheus/prometheus.yml
sudo systemctl reload prometheus
sleep 20
curl -s "http://localhost:${PROM_PORT}/api/v1/targets" | jq -r '.data.activeTargets[] | "\(.labels.job)  \(.scrapeUrl)  \(.health)"'
```

All three targets are `up`. Query the machine's metrics and the Collector's own:

<!-- run: machine -->
```bash
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- 1-minute load average of this machine:"
q 'max(system_cpu_load_average_1m)'
echo "--- memory used, in GB:"
q 'sum(system_memory_usage_bytes{state="used"}) / 1e9'
echo "--- data points the Collector received, per receiver:"
q 'sum by (receiver) (otelcol_receiver_accepted_metric_points_total)'
```

**Question 7.1** - `honor_labels: true` is set for the `otel-collector` job. The shop's metrics
arrive with `job="opentelemetry-demo/<service>"`. What would their `job` label be without it?
(The comment in the file has the answer; why does it matter for dashboards?)

## 7. Test the pipelines without the app

Before you connect the app, prove that the logs and traces pipelines work: send one log record and
one span **by hand**, with `curl`, in OTLP/JSON (the same protocol the Java agent uses).

<!-- run: machine -->
```bash
NOW="$(date +%s%N)"
TRACE_ID="$(openssl rand -hex 16)"
# One log record
curl -s -o /dev/null -w 'log:  HTTP %{http_code}\n' "http://localhost:${OTEL_HTTP_PORT}/v1/logs" \
  -H 'Content-Type: application/json' -d @- <<EOF
{"resourceLogs":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"curl-test"}}]},
  "scopeLogs":[{"logRecords":[{"timeUnixNano":"${NOW}","severityNumber":9,"severityText":"INFO",
  "traceId":"${TRACE_ID}","body":{"stringValue":"hello from module 07"}}]}]}]}
EOF
# One span of the same trace
curl -s -o /dev/null -w 'span: HTTP %{http_code}\n' "http://localhost:${OTEL_HTTP_PORT}/v1/traces" \
  -H 'Content-Type: application/json' -d @- <<EOF
{"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"curl-test"}}]},
  "scopeSpans":[{"spans":[{"traceId":"${TRACE_ID}","spanId":"$(openssl rand -hex 8)","name":"module-07-test",
  "kind":1,"startTimeUnixNano":"${NOW}","endTimeUnixNano":"$((NOW + 50000000))"}]}]}]}
EOF
echo "trace id: ${TRACE_ID}"
sleep 10

echo "--- the log record, in OpenSearch:"
os_curl "/ss4o_logs-*/_search?q=traceId:${TRACE_ID}" | jq -c '.hits.hits[]._source | {"@timestamp", body, traceId}'
echo "--- the span, in Jaeger:"
curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq -c .
echo "Open it in the browser: http://localhost:${JAEGER_UI_PORT}/trace/${TRACE_ID}"
```

The log record is in OpenSearch (the index `ss4o_logs-default-namespace` was created now, by the
`otelcol` user), Jaeger knows the service `curl-test`, and both carry the **same trace ID**. That
link between a log line and its trace is what makes debugging fast in Modules 08-10.

**Question 7.2** - Stop OpenSearch (`sudo systemctl stop opensearch`), send another log record and
watch `sudo journalctl -u otelcol-contrib -f`. What does the Collector do with the data? Start
OpenSearch again. Which Collector metric would show the problem in Prometheus? (Look for
`otelcol_exporter_send_failed_log_records_total`.)

## 8. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-07-collector.sh
```

**Next:** [Module 08 - Connect the shop](08-connect-the-demo.md)
