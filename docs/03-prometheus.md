# Module 03 - Prometheus

**Time:** about 30 minutes
**You will:** install Prometheus from its release files (checksum checked), run it under its own
user as a systemd service on 127.0.0.1, check it like an operator, and reload its configuration
without a restart.

Prometheus is the **metrics database**: it pulls ("scrapes") numbers from targets every 15 seconds
and keeps them as time series. In this module it scrapes only itself; Module 07 adds the
OpenTelemetry Collector, which brings PetClinic's and the machine's metrics.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Choose the port

<!-- run: machine -->
```bash
choose_port PROM_PORT 9090
```

## 2. Download and check

Prometheus is one Go binary, published on GitHub with a list of **SHA-256 checksums**. Always check
a download before you run it as a service: a broken or changed file shows up here, not in production.

<!-- run: machine -->
```bash
ARCH="$(dpkg --print-architecture)"       # amd64, or arm64
mkdir -p ~/sre-lab-downloads && cd ~/sre-lab-downloads
BASE="https://github.com/prometheus/prometheus/releases/download/v${PROM_VERSION}"
curl -fsSLO "${BASE}/prometheus-${PROM_VERSION}.linux-${ARCH}.tar.gz"
curl -fsSL -o "prometheus-${PROM_VERSION}.sha256sums.txt" "${BASE}/sha256sums.txt"
sha256sum --check --ignore-missing "prometheus-${PROM_VERSION}.sha256sums.txt"
tar -xzf "prometheus-${PROM_VERSION}.linux-${ARCH}.tar.gz"
ls "prometheus-${PROM_VERSION}.linux-${ARCH}"
```

`sha256sum` must print `OK`. If it prints `FAILED`, stop: delete the file and download it again.

## 3. Install: user, binaries, directories

<!-- run: machine -->
```bash
cd ~/sre-lab-downloads/"prometheus-${PROM_VERSION}.linux-$(dpkg --print-architecture)"

# A system user without login, like every service
id prometheus 2>/dev/null || sudo useradd --system --no-create-home --home-dir /var/lib/prometheus --shell /usr/sbin/nologin prometheus

# Binaries: owned by root, so the service cannot change them
sudo install -m 755 prometheus promtool /usr/local/bin/

# Config (root, read-only for the service) and data (only the service)
sudo install -d -m 755 /etc/prometheus /etc/prometheus/scrape.d
sudo install -d -m 750 -o prometheus -g prometheus /var/lib/prometheus

prometheus --version | sed -n 1p
```

## 4. The configuration

<!-- run: machine -->
```bash
render configs/prometheus/prometheus.yml | sudo install -m 644 /dev/stdin /etc/prometheus/prometheus.yml
cat /etc/prometheus/prometheus.yml
promtool check config /etc/prometheus/prometheus.yml
```

`promtool check config` is the habit to learn: check **every** config change before the service
reads it. A typo then fails here, not at 3 am.

**Question 3.1** - The config reads extra scrape jobs from `/etc/prometheus/scrape.d/*.yml`. Why is
that easier to automate (Ansible, a package of another team) than editing one big file?

## 5. Run it as a service

Read `configs/prometheus/prometheus.service` first: the options keep the data for 7 days or 1 GB,
whichever comes first, and listen on 127.0.0.1 only.

<!-- run: machine -->
```bash
systemctl is-active -q prometheus || port_free "$PROM_PORT" || { echo "port ${PROM_PORT} is in use by $(port_owner "$PROM_PORT")"; false; }
render configs/prometheus/prometheus.service | sudo install -m 644 /dev/stdin /etc/systemd/system/prometheus.service
sudo systemd-analyze verify /etc/systemd/system/prometheus.service
sudo systemctl daemon-reload
sudo systemctl enable --now prometheus
wait_http "http://localhost:${PROM_PORT}/-/ready"
systemctl status prometheus --no-pager --lines=0
echo ""
echo "Prometheus is running: http://localhost:${PROM_PORT}"
```

## 6. Check it like an operator

<!-- run: machine -->
```bash
curl -s "http://localhost:${PROM_PORT}/-/ready"; echo
sudo ss -ltnp "sport = :${PROM_PORT}"                         # 127.0.0.1 only
# Which targets does it scrape, and are they up?
curl -s "http://localhost:${PROM_PORT}/api/v1/targets" | jq -r '.data.activeTargets[] | "\(.labels.job)  \(.scrapeUrl)  \(.health)"'
# A query through the API: the "up" metric, 1 = the last scrape worked
sleep 15
curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode 'query=up' | jq -r '.data.result[] | "\(.metric.job) up=\(.value[1])"'
sudo journalctl -u prometheus --no-pager -n 5
```

Open **http://localhost:9090** (your `PROM_PORT`) in the browser:

- *Status > Target health*: one target, `prometheus`, **UP**.
- *Query*: run `up`, then `prometheus_tsdb_head_series` (how many series it holds), then
  `rate(prometheus_http_requests_total[1m])` as a **Graph**.

## 7. Change the configuration without a restart

A restart loses nothing here, but on a busy server it means a gap in the data. Prometheus re-reads
its configuration on `SIGHUP`, which `systemctl reload` sends (`ExecReload` in the unit).

First see what a mistake looks like. Check a broken copy:

<!-- run: machine -->
```bash
sed 's/scrape_interval: 15s/scrape_interval: 15 seconds/' /etc/prometheus/prometheus.yml > /tmp/prometheus-broken.yml
promtool check config /tmp/prometheus-broken.yml || echo "promtool refused it: good"
rm -f /tmp/prometheus-broken.yml
```

Then a real change: add the label `lab="sre"` to everything this Prometheus scrapes.

<!-- run: machine -->
```bash
grep -q 'external_labels' /etc/prometheus/prometheus.yml \
  || sudo sed -i 's/^  evaluation_interval: 15s.*/&\n  external_labels:\n    lab: sre/' /etc/prometheus/prometheus.yml
grep -A2 'evaluation_interval' /etc/prometheus/prometheus.yml
promtool check config /etc/prometheus/prometheus.yml
sudo systemctl reload prometheus
sleep 2
sudo journalctl -u prometheus --no-pager -n 3 | grep -i 'configuration' || true
curl -s "http://localhost:${PROM_PORT}/api/v1/status/config" | jq -r .data.yaml | grep -A1 external_labels
```

`Completed loading of configuration file` in the journal, and the new label in the running config:
done, without a restart.

**Question 3.2** - Prometheus also has an HTTP endpoint for reloading (`/-/reload`, with the flag
`--web.enable-lifecycle`). This lab does not turn it on. Why could that endpoint be a risk?

## 8. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-03-prometheus.sh
```

**Next:** [Module 04 - Grafana](04-grafana.md)
