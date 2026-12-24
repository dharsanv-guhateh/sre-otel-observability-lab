# Module 06 - Jaeger

**Time:** about 20 minutes
**You will:** install Jaeger v2 from its release files (checksum checked), configure it with one
YAML file, and run it as a hardened systemd service with a memory limit.

Jaeger stores and shows **traces**: the path of one request through the application, step by step,
with the time of each step. From Module 08 on, every request in the shop becomes a trace, across
all the services it passes through.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Choose the ports

| Variable | Default | What |
|---|---|---|
| `JAEGER_UI_PORT` | 16686 | Web UI and its HTTP API: for you and Grafana links |
| `JAEGER_OTLP_PORT` | 14317 | OTLP (gRPC) receiver: only the Collector sends here |
| `JAEGER_QUERY_GRPC_PORT` | 16685 | Query API over gRPC: for other programs |

Jaeger's usual OTLP port is 4317, but on this machine 4317 belongs to the OpenTelemetry Collector
(Module 07): the app sends to the Collector, the Collector sends to Jaeger.

<!-- run: machine -->
```bash
choose_port JAEGER_UI_PORT 16686
choose_port JAEGER_OTLP_PORT 14317
choose_port JAEGER_QUERY_GRPC_PORT 16685
```

## 2. Download and check

<!-- run: machine -->
```bash
ARCH="$(dpkg --print-architecture)"
mkdir -p ~/sre-lab-downloads && cd ~/sre-lab-downloads
BASE="https://github.com/jaegertracing/jaeger/releases/download/v${JAEGER_VERSION}"
curl -fsSLO "${BASE}/jaeger-${JAEGER_VERSION}-linux-${ARCH}.tar.gz"
curl -fsSLO "${BASE}/jaeger-${JAEGER_VERSION}.sha256sum.txt"
sha256sum --check --ignore-missing "jaeger-${JAEGER_VERSION}.sha256sum.txt"
tar -xzf "jaeger-${JAEGER_VERSION}-linux-${ARCH}.tar.gz"
ls "jaeger-${JAEGER_VERSION}-linux-${ARCH}"
```

## 3. Install and configure

<!-- run: machine -->
```bash
id jaeger 2>/dev/null || sudo useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin jaeger
sudo install -m 755 ~/sre-lab-downloads/"jaeger-${JAEGER_VERSION}-linux-$(dpkg --print-architecture)"/jaeger /usr/local/bin/jaeger
/usr/local/bin/jaeger version 2>/dev/null | jq -r '"jaeger " + .gitVersion'

sudo install -d -m 755 /etc/jaeger
render configs/jaeger/config.yaml | sudo install -m 644 /dev/stdin /etc/jaeger/config.yaml
grep -n 'endpoint' /etc/jaeger/config.yaml
sudo install -m 644 configs/jaeger/jaeger.service /etc/systemd/system/jaeger.service
sudo systemd-analyze verify /etc/systemd/system/jaeger.service
```

Read `/etc/jaeger/config.yaml`: Jaeger v2 is built on the OpenTelemetry Collector, so its config has
the same parts (receivers, processors, exporters, pipelines) you will write for the Collector in
Module 07. The storage is **memory**, at most 10,000 traces: light, but empty after a restart.

**Question 6.1** - For production, which storage would you choose instead, and what would that
change in this file? (Hint: you installed one of the options in Module 05.)

## 4. Start it

<!-- run: machine -->
```bash
systemctl is-active -q jaeger || for p in "$JAEGER_UI_PORT" "$JAEGER_OTLP_PORT" "$JAEGER_QUERY_GRPC_PORT"; do port_free "$p" || { echo "port $p is in use by $(port_owner "$p")"; false; }; done
sudo systemctl daemon-reload
sudo systemctl enable --now jaeger
wait_http "http://localhost:${JAEGER_UI_PORT}/"
systemctl status jaeger --no-pager --lines=0
echo ""
echo "Jaeger is running: http://localhost:${JAEGER_UI_PORT}"
```

## 5. Check it like an operator

<!-- run: machine -->
```bash
sudo ss -ltnp | grep -E ":(${JAEGER_UI_PORT}|${JAEGER_OTLP_PORT}|${JAEGER_QUERY_GRPC_PORT}) "
# The API the UI uses (Jaeger v2: /api/v3). No services yet: nothing sends traces.
curl -s "http://localhost:${JAEGER_UI_PORT}/api/v3/services" | jq .
systemctl show jaeger -p MemoryMax -p MemoryCurrent
sudo journalctl -u jaeger --no-pager -n 5 | cut -c1-200
```

Open **http://localhost:16686** (your `JAEGER_UI_PORT`): the search page, with no service to
choose yet.

**About Grafana and Jaeger:** Grafana's Jaeger data source uses Jaeger's older API, which Jaeger v2
in this setup does not serve. The shop dashboard (Module 09) therefore **links** to the Jaeger
UI instead of showing traces inside Grafana.

## 6. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-06-jaeger.sh
```

**Next:** [Module 07 - The OpenTelemetry Collector](07-otel-collector.md)
