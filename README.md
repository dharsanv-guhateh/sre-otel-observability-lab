# SRE OpenTelemetry Observability - Hands-on Lab

Instrument a real Java application with OpenTelemetry and wire up its observability stack yourself.
Everything runs in Docker, so every student gets the same versions on Ubuntu or Windows. You connect
the OpenTelemetry Collector to Prometheus, Jaeger and OpenSearch and add the Prometheus scrape job.
Then you create errors and traffic spikes and investigate them with metrics, traces and logs.

You run the real `docker compose` commands yourself, tool by tool:
[Exercise 01](exercises/01-install-and-configs.md) walks you through them. Two scripts help:

- **`student-lab.sh`** runs the exercises: baseline traffic, an error burst, a traffic spike, and
  following one request from its log line to its trace.
- **`lab.sh`** (optional) is a shortcut for the same `docker compose` commands, with port checks,
  config validation and readiness checks. Use it once you know what it does.

```
 petclinic                        otel-collector                         Backends
 Spring PetClinic                 receivers -> processors -> exporters
 + OTel Java agent  --OTLP/HTTP-->            |-- traces  --> jaeger:4317          (UI localhost:16686)
 (localhost:8081)   :4318                     |-- metrics --> :8889 <--scrape-- prometheus (localhost:9090) --> grafana (localhost:3000)
                                              '-- logs    --> opensearch:9200      (localhost:9200)
```
Inside Docker the services reach each other by name (`otel-collector`, `jaeger`, `opensearch`...).
On your laptop you open them on `localhost` ports. The starter Collector config only has a `debug`
exporter: adding the Prometheus, Jaeger and OpenSearch exporters is your hands-on task.

## What you will learn

- Zero-code instrumentation of a Spring Boot app with the OpenTelemetry Java agent
- OTel Collector pipelines: receivers, processors, exporters, one pipeline per signal
- Prometheus scrape configs, `honor_labels`, and PromQL for **R**ate, **E**rrors and **D**uration
- Reading a RED dashboard in Grafana during an error burst and a traffic spike
- Following one request from a log line to its trace and to its log record in OpenSearch
- Client errors (4xx) vs server errors (5xx) in metrics, traces and alerts

## Prerequisites

| Need | Ubuntu | Windows 10/11 |
|---|---|---|
| Docker with Compose v2 | Docker Engine and the compose plugin ([docs.docker.com/engine/install/ubuntu](https://docs.docker.com/engine/install/ubuntu/)). Then `sudo usermod -aG docker $USER`, log out and in again | Docker Desktop with the WSL 2 backend, and an Ubuntu distribution in WSL (`wsl --install -d Ubuntu`) |
| Where to run the commands | Any terminal | The **Ubuntu (WSL)** terminal. Clone the repository inside WSL (for example in `~/`), not under `/mnt/c`: the scripts need Linux line endings, and they run much faster there |
| `git`, `curl`, `jq` | `sudo apt install -y git curl jq` | The same, in the Ubuntu (WSL) terminal |
| Free memory | About 2 GB for the lab (measured: 1.7 GB with every tool running) | The same. Docker Desktop gets half of the laptop's RAM by default, which is enough on an 8 GB laptop |
| Free disk | About 8 GB (images, plus the PetClinic build cache) | The same |
| Internet | Docker Hub, GitHub (PetClinic source and the OTel Java agent), Maven Central, grafana.com (OpenSearch plugin for Grafana) | The same |

Check: `docker compose version` prints v2 or newer, and `docker run --rm hello-world` works without `sudo`.

## Quick start

Follow [Exercise 01](exercises/01-install-and-configs.md) for the full walkthrough, with checks and
questions at every step. In short:

```bash
git clone -b sre-otel-observability-hands-on https://github.com/dharsanv-guhateh/sre-otel-observability-lab.git
cd sre-otel-observability-lab
cp .env.example .env                       # laptop ports and versions

# Backends, one by one
docker compose up -d opensearch
docker compose up -d jaeger
docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter
docker compose up -d prometheus
docker compose up -d grafana

# Collector and the app
docker compose run --rm --no-deps otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter
docker compose up -d otel-collector
docker compose build petclinic             # first time: 5-10 minutes
docker compose up -d petclinic

docker compose ps                          # every container should be "Up"
```

Then do the hands-on tasks (next section), and check every signal:

```bash
./student-lab.sh check          # is telemetry flowing? tells you what is missing
./student-lab.sh baseline       # then: log, errors, cpu - watch them in Grafana
```

| Open | URL | Login |
|---|---|---|
| PetClinic | http://localhost:8081 | - |
| Grafana dashboard | http://localhost:3000/d/petclinic-red | `admin` / `admin` (Grafana asks you to change it) |
| Prometheus | http://localhost:9090 (targets: `/targets`) | - |
| Jaeger | http://localhost:16686 | - |
| OpenSearch | http://localhost:9200 | - |

When you are done: `docker compose --profile dashboards stop` (keeps everything), or
`docker compose --profile dashboards down --volumes --rmi all` (removes everything).

## Hands-on tasks: wire up the pipelines

Your configs live in `configs/` and are mounted into the containers, so you edit them on your
laptop with any editor. Always validate a config with the real tool (`otelcol-contrib validate`,
`promtool`) before you restart: a Collector with an invalid config exits and keeps restarting.

**a) Collector: `configs/otel-collector-config.yaml.starter`.** At the `HANDS-ON TASK` comment, add:

| Signal | Exporter to add | Where it sends |
|---|---|---|
| metrics | `prometheus` | listens on `0.0.0.0:8889` for Prometheus to scrape |
| traces | `otlp` to Jaeger | `jaeger:4317`, without TLS (`tls: insecure: true`) |
| logs | `opensearch` | `http://opensearch:9200` (no login in this lab) |

Add each exporter to its pipeline, keep `debug`, then validate and restart the Collector:

```bash
docker compose run --rm --no-deps otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter
docker compose restart otel-collector
docker compose ps otel-collector        # must stay "Up", not "Restarting"
```

**b) Prometheus: `configs/prometheus.yml.starter`.** Prometheus *pulls* metrics, so it must scrape
the Collector's exporter. Add a job named `otel-collector` with target `otel-collector:8889` and
`honor_labels: true`, so Prometheus keeps the `job="spring-petclinic"` label that the Collector sets.

```bash
docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter
curl -X POST http://localhost:9090/-/reload
```

Check: http://localhost:9090/targets shows the `otel-collector` job as UP, and
`./student-lab.sh check` reports metrics, traces and logs as OK.

Tip: the Collector prints every record it receives (the `debug` exporter):
`docker compose logs -f otel-collector`.

## Exercises: create errors and spikes, watch them in Grafana

Open the dashboard first: http://localhost:3000/d/petclinic-red (folder **SRE Lab**). It shows
request rate, error ratio, p95 latency, requests by status code and route, and JVM CPU, heap and
threads. It refreshes every 10s. Grafana also has an **OpenSearch logs (SRE lab)** data source:
open **Explore** and pick it.

| Command | What it does | Watch |
|---|---|---|
| `./student-lab.sh check` | Checks every endpoint and the Collector, then metrics in Prometheus, traces in Jaeger, logs in OpenSearch and trace ids in the app log. Says which hands-on task is missing | Terminal |
| `./student-lab.sh log` | One failing request (`/oups`) with a trace id chosen by the script: its log lines, its Jaeger link and its record in OpenSearch | Log line -> Jaeger trace -> OpenSearch |
| `./student-lab.sh baseline` | 60s of healthy traffic; saves Rate, Errors, p95 and CPU as your baseline | Dashboard |
| `./student-lab.sh errors` | A burst of HTTP 500, 400 and 404 errors plus normal requests. Compares HTTP metrics, Jaeger error spans and ERROR logs, and checks whether a ">5% error ratio" alert would fire | *Error ratio*, *Request rate by status code*, Jaeger, OpenSearch |
| `./student-lab.sh cpu` | A traffic spike: 8 concurrent clients for 60s on the heaviest pages. Shows the container's live CPU next to Prometheus | *JVM CPU*, *Request rate*, *p95 latency* |
| `./student-lab.sh trace-logs <trace_id>` | All log lines for one trace, in the container log and in OpenSearch. Without an id, lists recent ones | Terminal |
| `./student-lab.sh red` | Current Rate / Errors / Duration / CPU next to your baseline, with the PromQL | Terminal |

Every command explains what it is about to do, measures the result and ends with questions to
think about. Settings are environment variables, for example:

```bash
CPU_WORKERS=16 CPU_SECONDS=90 ./student-lab.sh cpu     # a bigger spike
ERROR_REQUESTS=100 ./student-lab.sh errors             # a bigger error burst
```

| Variable | Default | Meaning |
|---|---|---|
| `BASELINE_SECONDS` | 60 | How long `baseline` sends traffic |
| `ERROR_REQUESTS` / `OK_REQUESTS` | 40 / 20 | Failing / normal requests sent by `errors` |
| `CPU_WORKERS` / `CPU_SECONDS` | 8 / 60 | Concurrent clients and duration of the `cpu` spike |
| `METRIC_WAIT` | 60 | Max seconds to wait for Prometheus to count the requests (0 = don't wait) |
| `WINDOW` | 1m | PromQL range for `rate()` |

PetClinic pages the exercises use: `/oups` always throws an exception (500), `/owners/99999` is an
unknown owner (500), `/owners/abc` is an invalid id (400), and any unknown page gives 404.

## Commands

### Docker Compose (what you run in the exercises)

| Task | Command |
|---|---|
| Start one tool | `docker compose up -d <service>` (Grafana also starts Prometheus, PetClinic also starts the Collector) |
| Build the app image | `docker compose build petclinic` |
| What runs, and the ports | `docker compose ps` |
| A tool's log | `docker compose logs -f <service>` |
| Memory and CPU | `docker stats --no-stream` |
| Validate the Collector config | `docker compose run --rm --no-deps otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter` |
| Validate the Prometheus config | `docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter` |
| Apply a Collector config change | `docker compose restart otel-collector` |
| Apply a Prometheus config change | `curl -X POST http://localhost:9090/-/reload` |
| Restart one tool | `docker compose restart <service>` |
| Stop everything, keep containers and data | `docker compose --profile dashboards stop` |
| Start it all again | `docker compose start` |
| Optional OpenSearch Dashboards | `docker compose up -d opensearch-dashboards` (http://localhost:5601, about 260 MB more memory) |
| Remove one tool | `docker compose rm -s -f <service>`, then `docker volume rm sre-otel-lab_<service>-data` (Prometheus, Grafana, OpenSearch only) and `docker image rm <image>` (`docker compose images` lists them) |
| Remove everything | `docker compose --profile dashboards down --volumes --rmi all` |

Services: `petclinic`, `otel-collector`, `prometheus`, `grafana`, `jaeger`, `opensearch`, and the
optional `opensearch-dashboards`. The `--profile dashboards` flag is needed in `stop` and `down`
because that service is in an optional profile: without the flag, Compose leaves it alone.

### `lab.sh` (optional shortcut)

| Command | What it does |
|---|---|
| `./lab.sh up [tool...]` | Checks Docker, free ports (proposes a free one and saves it in `.env`) and the configs, runs `docker compose up -d`, then waits until each tool answers |
| `./lab.sh stop [tool...]` | `docker compose stop` |
| `./lab.sh restart <tool>...` | `docker compose restart`, then waits until the tools answer |
| `./lab.sh reload-otel-collector` | Validates the Collector config, restarts the Collector and checks that it stays up |
| `./lab.sh reload-prometheus` | Validates the Prometheus config and reloads it |
| `./lab.sh status` | Every tool: container state, HTTP check, URL, and memory used |
| `./lab.sh logs <tool>` | `docker compose logs -f` |
| `./lab.sh uninstall <tool>... [--yes]` | Removes tools: container, stored data and image (lists them and asks first) |
| `./lab.sh uninstall all [--yes]` | Removes the whole lab from Docker, plus `.env` (asks first) |

Tool names for `lab.sh` are the service names; `app`, `collector` and `dashboards` work too.

## Ports

Ports on your laptop are set in `.env` (a copy of `.env.example`). Docker Compose reads it by
itself. If a port is busy, `docker compose up` fails with `port is already allocated` or
`address already in use`. Find what uses it with `ss -ltnp | grep :9090`, then either stop that
program or change the port in `.env` (for example `PROM_PORT=9091`) and run the command again.

`./lab.sh up` does this for you: it checks each port first and proposes the next free one:

```
[ports] Prometheus: port 9090 is already in use by prometheus (pid 1234).
[ports] I'm going to use port 9091 for Prometheus instead.
Continue with port 9091? (yes/no): no
[ports] I'm going to use port 9092 for Prometheus instead.
Continue with port 9092? (yes/no): yes
[ports] Prometheus will use port 9092 (saved in .env).
```

- The choice is saved in `.env` and used by every later command, by `docker compose` and by `student-lab.sh`.
- `LAB_AUTO_YES=1 ./lab.sh up` accepts the proposed ports without asking.
- Only the laptop side moves. Inside Docker the ports stay the same, so your configs never change.

| Tool | Default laptop port (`.env`) | Inside Docker |
|---|---|---|
| PetClinic | 8081 (`APP_PORT`) | `petclinic:8080` |
| Prometheus | 9090 (`PROM_PORT`) | `prometheus:9090` |
| Grafana | 3000 (`GRAFANA_PORT`) | `grafana:3000` |
| Jaeger UI | 16686 (`JAEGER_UI_PORT`) | `jaeger:16686`; OTLP `jaeger:4317` / `jaeger:4318` |
| OpenSearch | 9200 (`OPENSEARCH_PORT`) | `opensearch:9200` |
| Collector Prometheus exporter | 8889 (`COLLECTOR_METRICS_PORT`) | `otel-collector:8889`; OTLP `otel-collector:4317` / `otel-collector:4318` |
| OpenSearch Dashboards (optional) | 5601 (`DASHBOARDS_PORT`) | `opensearch-dashboards:5601` |

All laptop ports listen on `127.0.0.1` only (`LAB_BIND` in `.env`), because PetClinic, Prometheus,
Jaeger and OpenSearch have no login.

## Stopping and uninstalling

```bash
docker compose --profile dashboards stop          # stop everything, keep containers and data
docker compose start                              # start again; your data is still there

docker compose rm -s -f grafana                   # remove one tool's container
docker volume rm sre-otel-lab_grafana-data        # ...and its stored data
docker image rm grafana/grafana:13.4.0            # ...and its image

docker compose --profile dashboards down --volumes --rmi all   # remove everything
```

With `lab.sh`: `./lab.sh stop`, `./lab.sh uninstall grafana`, `./lab.sh uninstall all`. It lists
exactly what it will remove and asks you to type `yes` (`--yes` skips the question). Nothing
removes your files in `configs/`.

| Tool | Stored data removed with it |
|---|---|
| `prometheus` | Volume `prometheus-data`: all stored metrics (kept for 1 day anyway) |
| `grafana` | Volume `grafana-data`: your password and anything you created in the UI. The lab dashboard and data sources come back on the next start |
| `opensearch` | Volume `opensearch-data`: all stored logs |
| `jaeger` | Nothing: traces are kept in memory only (up to 10,000), so they are gone when Jaeger stops |
| `petclinic`, `otel-collector`, `opensearch-dashboards` | Nothing stored |
| everything (`down --volumes --rmi all`) | Every container, volume and image of the lab, and the network. `./lab.sh uninstall all` also deletes `.env` |

Removing everything keeps Docker's build cache (the Maven downloads), so a rebuild is faster;
`docker builder prune` frees it.

**After a reboot**, or when Docker Desktop starts again, the containers that were running start
again by themselves (`restart: unless-stopped`). Containers you stopped with `docker compose stop` stay
stopped until `docker compose start`.

## Repository layout

```
.
├── README.md
├── lab.sh                                  # Starts, stops, uninstalls the stack; checks ports and configs
├── student-lab.sh                          # Exercises: check, log, baseline, errors, cpu, trace-logs, red
├── docker-compose.yml                      # The stack: versions, memory limits, ports, volumes
├── .env.example                            # Laptop ports and versions (copied to .env, git-ignored)
├── app/
│   └── Dockerfile                          # Builds Spring PetClinic from source and adds the OTel Java agent
├── configs/
│   ├── otel-collector-config.yaml.starter  # Collector config you edit (add the exporters)
│   ├── prometheus.yml.starter              # Prometheus config you edit (add the Collector scrape job)
│   └── jaeger-config.yaml                  # Jaeger: in-memory storage, OTLP in, UI on 16686
├── grafana/
│   ├── provisioning/                       # Data sources (Prometheus, OpenSearch) and the dashboard folder
│   └── dashboards/petclinic-red.json       # RED + JVM dashboard
└── exercises/
    ├── 01-install-and-configs.md           # Start the stack tool by tool, wire up the configs
    └── 02-red-traces-logs-alerts.md        # RED metrics, traces, logs, alerts
```

Versions (pinned in `.env.example`): Spring PetClinic `main` with OpenTelemetry Java agent 2.34.0,
OpenTelemetry Collector Contrib 0.140.0, Prometheus 2.55.1, Grafana 13.4.0, Jaeger 2.23.0,
OpenSearch 2.19.4.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `Cannot reach Docker` | Ubuntu: `sudo systemctl start docker`, and check that you are in the `docker` group (`groups`). Windows: start Docker Desktop, and turn on your Ubuntu distribution in Settings > Resources > WSL integration |
| `docker compose up failed` while downloading | A network hiccup. Run the same command again: finished downloads are kept |
| `$'\r': command not found` | The repository was cloned on Windows, with Windows line endings. Clone it again in the Ubuntu (WSL) terminal |
| `port is already allocated` / `address already in use` | `ss -ltnp \| grep :<port>` shows what uses it. Stop it, or change the port in `.env` and run the command again (see [Ports](#ports)) |
| `reload-otel-collector` says the config is invalid | Read the error line: it names the key and line. Nothing was restarted, so the old config keeps running |
| `student-lab.sh check`: no HTTP metrics | The Collector needs the `prometheus` exporter in the metrics pipeline, and Prometheus needs the `otel-collector` scrape job. Check http://localhost:9090/targets |
| `check`: metrics exist, but not with `job="spring-petclinic"` | Add `honor_labels: true` to the `otel-collector` scrape job, then validate and `curl -X POST http://localhost:9090/-/reload` |
| `check`: no traces in Jaeger | The traces pipeline needs an `otlp` exporter to `jaeger:4317` with `tls: insecure: true` |
| `check`: no logs in OpenSearch | The logs pipeline needs an `opensearch` exporter with `http: endpoint: http://opensearch:9200`. Logs go to the index `ss4o_logs-default-namespace` |
| Grafana dashboard is empty | Prometheus must have data first: run `./student-lab.sh check` |
| OpenSearch keeps restarting | `docker compose logs opensearch`. If it mentions `vm.max_map_count`: `sudo sysctl -w vm.max_map_count=262144` (on Windows, in the WSL terminal) |
| A container keeps restarting | `docker compose ps` shows "Restarting"; `docker compose logs <service>` shows why. For the Collector it is usually an invalid config: validate it |
| The laptop is slow | `docker stats --no-stream` shows the memory each container uses. Stop what you don't need, for example `docker compose stop opensearch-dashboards` |

## Notes for instructors

- There are no solution config files. Exercise 01 has the solutions in collapsed "Stuck?" blocks,
  and `student-lab.sh check` tells students which piece is missing.
- The lab turns off OpenSearch's security plugin, and PetClinic, Prometheus and Jaeger have no
  login. All ports listen on `127.0.0.1` by default. Set `LAB_BIND=0.0.0.0` in `.env` only on a
  trusted network.
- Memory: each container has a limit, and the JVMs have small heaps (OpenSearch 512 MB, PetClinic
  256 MB). Grafana's unused bundled data sources are turned off. Measured on Ubuntu with every tool
  running: about 1.7 GB (OpenSearch 850 MB, PetClinic 350 MB, Grafana 270 MB, the rest under 100 MB each).
- The PetClinic image is built on each laptop the first time (`app/Dockerfile`). To save classroom
  bandwidth, build it once and share it: `docker save sre-otel-lab/petclinic:local | gzip > petclinic.tar.gz`,
  then students run `docker load < petclinic.tar.gz` instead of `docker compose build petclinic`.
- PetClinic has a fixed `service.instance.id`, so after a restart Prometheus sees a counter reset
  on the same series instead of a new set of series.
- `student-lab.sh errors` first sends one request of each error kind and waits until Prometheus has
  them. `rate()` ignores the first value of a new series, so without this warm-up the first burst
  in a fresh lab is undercounted. The script explains this to the students.
- `exercises/02-red-traces-logs-alerts.md` was written for the earlier native install and may still mention old commands.
