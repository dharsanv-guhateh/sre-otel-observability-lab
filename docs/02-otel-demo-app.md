# Module 02 - The application: the OpenTelemetry Demo shop

**Time:** about 30 minutes (the first start downloads about 2-3 GB of container images)
**You will:** install Docker Engine from Docker's apt repository, get the OpenTelemetry Demo (an
online shop of about 15 microservices in different languages), check its ports, start it **without**
any monitoring tool, and open it in your browser.

The shop is the application you monitor in the rest of the course. It is already instrumented with
OpenTelemetry and has its own small Collector (the **agent**), but right now that Collector sends
everything nowhere: there is no monitoring yet. Modules 03-07 install the tools on this machine,
Module 08 connects the shop to them.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Docker Engine

The shop's services run in containers. Install **Docker Engine** from Docker's own apt repository,
with its signing key (the same pattern as Grafana and OpenSearch later):

<!-- run: machine -->
```bash
if command -v docker >/dev/null; then
  echo "Docker is already installed: $(docker --version)"
else
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}") stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list
  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
sudo systemctl enable --now docker
sudo docker info --format 'Docker {{.ServerVersion}} on {{.OperatingSystem}}'
sudo docker compose version
ip -4 -o addr show docker0 | awk '{print "docker0 bridge address: " $4}'
```

**On Windows (WSL 2):** install Docker Engine like this, *inside* Ubuntu. If the line above says
`Docker Desktop`, the containers run in Docker Desktop's own VM and cannot reach the tools you
install in Ubuntu later: turn off Docker Desktop's WSL integration for this Ubuntu, and install
Docker Engine here.

The lab runs every Docker command with `sudo`. You could add yourself to the `docker` group instead,
but that group is as powerful as root: anyone in it can start a container that mounts `/`.

## 2. Get the demo

A fixed release (`OTEL_DEMO_VERSION` in `versions.env`), so every student runs the same images:

<!-- run: machine -->
```bash
if [ -d ~/opentelemetry-demo/.git ]; then
  echo "The demo is already here"
else
  git clone --depth 1 --branch "${OTEL_DEMO_VERSION}" https://github.com/open-telemetry/opentelemetry-demo.git ~/opentelemetry-demo
fi
git -C ~/opentelemetry-demo describe --tags
ls ~/opentelemetry-demo
```

What matters for this lab:

| File | What |
|---|---|
| `compose.yaml` | The shop's services, its Collector, a load generator and the feature flags |
| `compose.full.yaml` | Adds Kafka and two more services (more memory) |
| `compose.observability.yaml` | The demo's own Prometheus, Grafana, Jaeger and OpenSearch: **you do not use it**, you install your own |
| `.env` | Versions, ports, addresses: **do not edit** |
| `.env.override` | Your changes to `.env` |
| `src/otel-collector/otelcol-config-extras.yml` | Your changes to the demo's Collector (Module 08) |

## 3. Size and ports

**Minimal** mode needs about 3 GB of RAM, **full** mode about 6 GB, and the monitoring tools need
about 2 GB more. With 16 GB of RAM or more you can choose full:

<!-- run: machine -->
```bash
free -g | awk '/^Mem:/ {print "RAM: " $2 " GB"}'
[ -n "${DEMO_MODE:-}" ] || save_var DEMO_MODE minimal       # or: save_var DEMO_MODE full
echo "Demo mode: ${DEMO_MODE}"
```

The shop's entry point (Envoy, `frontend-proxy`) listens on port **8080** (the shop) and **10000**
(Envoy's admin page). Check them, and write your choice into the demo's `.env.override`, together
with the **image version**: the demo's `.env` says `DEMO_VERSION=latest`, which would give every
student whatever was published last.

<!-- run: machine -->
```bash
choose_port SHOP_PORT 8080
choose_port SHOP_ADMIN_PORT 10000
cd ~/opentelemetry-demo
sed -i '/^ENVOY_PORT=/d; /^ENVOY_ADMIN_PORT=/d; /^DEMO_VERSION=/d' .env.override
printf 'ENVOY_PORT=%s\nENVOY_ADMIN_PORT=%s\nDEMO_VERSION=%s\n' "$SHOP_PORT" "$SHOP_ADMIN_PORT" "$OTEL_DEMO_VERSION" >> .env.override
grep -E '^(ENVOY|DEMO_VERSION)' .env.override
```

The other services also publish ports, but Docker gives them random free ones: no clash possible.

## 4. The lab's changes to the demo

One small compose file with the lab's changes, used together with the demo's own files:

<!-- run: machine -->
```bash
cat configs/otel-demo/compose.sre-lab.yaml
cp configs/otel-demo/compose.sre-lab.yaml ~/opentelemetry-demo/compose.sre-lab.yaml
```

- The shop listens on **127.0.0.1** only, like every tool in this lab (the demo publishes it on all
  addresses).
- The demo's Collector gets the name `host.docker.internal` for this machine: Module 08 uses it.

`demo_compose` (from `lab-env.sh`) runs `sudo docker compose` in `~/opentelemetry-demo` with the
right files for your mode. See the full command it runs, and check the merged configuration:

<!-- run: machine -->
```bash
type demo_compose | sed -n '3,9p'
demo_compose config --quiet && echo "the compose files are valid"
demo_compose config --services | sort | tr '\n' ' '; echo
```

## 5. Start the shop

<!-- run: machine -->
```bash
demo_compose pull --quiet
demo_compose up --detach --force-recreate --remove-orphans
wait_http "http://localhost:${SHOP_PORT}/" 300
demo_compose ps --format 'table {{.Service}}\t{{.Status}}'
echo ""
echo "Shop:            http://localhost:${SHOP_PORT}/"
echo "Load generator:  http://localhost:${SHOP_PORT}/loadgen/"
echo "Feature flags:   http://localhost:${SHOP_PORT}/feature/"
```

The first `pull` takes a while. All services must be `Up` (some show `(healthy)`).

Open **http://localhost:8080/** (your `SHOP_PORT`) in your browser. On WSL, use the Windows browser:
Windows forwards `localhost` to WSL. Browse the shop, put something in the cart, check out.

- **Load generator** (`/loadgen/`): Locust, already running 5 simulated users. That is your traffic
  from now on: it never stops.
- **Feature flags** (`/feature/`): switches that break the shop on purpose (failing payments, slow
  images, memory leaks...). Module 10 uses them. Leave them all `off` for now.

## 6. Check it like an operator

<!-- run: machine -->
```bash
sudo ss -ltnp "( sport = :${SHOP_PORT} or sport = :${SHOP_ADMIN_PORT} )"     # 127.0.0.1 only
curl -s -o /dev/null -w 'shop:          HTTP %{http_code}\n' "http://localhost:${SHOP_PORT}/"
curl -s -o /dev/null -w 'product API:   HTTP %{http_code}\n' "http://localhost:${SHOP_PORT}/api/products"
sudo docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}' | sort -k2 -h | tail -n 8
```

And where does the shop's telemetry go now? The demo's Collector receives it, but its only exporter
is `debug`: it writes a summary into its own log, and nothing is stored.

<!-- run: machine -->
```bash
demo_compose logs --tail 200 otel-collector | grep -E 'Traces|Metrics|Logs' | tail -n 5 | cut -c1-200 || true
```

**Question 2.1** - The containers restart by themselves after a reboot (`restart: unless-stopped`
in `compose.yaml`), because Docker itself is a systemd service. Find which one: `systemctl status docker`.

**Question 2.2** - `docker stats` shows the memory of each service. Which ones use the most, and in
which languages are they written? (Look at `src/` in the demo.)

## 7. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-02-demo.sh
```

To stop the shop: `demo_compose down` (your changes stay). To start it again: `demo_compose up -d`.

**Next:** [Module 03 - Prometheus](03-prometheus.md): the monitoring tools, one by one, installed on
this machine.
