# SRE OpenTelemetry Observability - Hands-on Lab

Instrument a real Java application with OpenTelemetry and wire up its observability stack yourself.
Everything runs in Docker, so every student gets the same versions on Ubuntu or Windows. You connect
the OpenTelemetry Collector to Prometheus, Jaeger and OpenSearch and add the Prometheus scrape job.
Then you create errors and traffic spikes and investigate them with metrics, traces and logs.

Two scripts do the plumbing:

- **`lab.sh`** starts, stops and uninstalls the stack (a wrapper around `docker compose`). It checks
  free ports and validates your configs before every (re)start, and it prints the **NEXT STEP**
  after every command.
- **`student-lab.sh`** runs the exercises: baseline traffic, an error burst, a traffic spike, and
  following one request from its log line to its trace.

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

```bash
git clone -b sre-otel-observability-hands-on https://github.com/dharsanv-guhateh/sre-otel-observability-lab.git
cd sre-otel-observability-lab

./lab.sh up                     # first time: downloads images and builds PetClinic (5-10 minutes)
./lab.sh status                 # every tool, its state and URL
```

Then do the hands-on tasks (next section), and:

```bash
./lab.sh reload-otel-collector  # after editing configs/otel-collector-config.yaml.starter
./lab.sh reload-prometheus      # after editing configs/prometheus.yml.starter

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

If a port was busy, the lab moved it: `./lab.sh status` shows the real URLs.

When you are done: `./lab.sh stop` (keeps everything), or `./lab.sh uninstall all` (removes everything).

## Hands-on tasks: wire up the pipelines

Your configs live in `configs/` and are mounted into the containers, so you edit them on your
laptop with any editor. `lab.sh` validates them with the real tools (`otelcol-contrib validate`,
`promtool`) before it restarts anything. If a config is invalid, it shows the error and the old
config keeps running.

**a) Collector: `configs/otel-collector-config.yaml.starter`.** At the `HANDS-ON TASK` comment, add:

| Signal | Exporter to add | Where it sends |
|---|---|---|
| metrics | `prometheus` | listens on `0.0.0.0:8889` for Prometheus to scrape |
| traces | `otlp` to Jaeger | `jaeger:4317`, without TLS (`tls: insecure: true`) |
| logs | `opensearch` | `http://opensearch:9200` (no login in this lab) |

Add each exporter to its pipeline, keep `debug`, then:

```bash
./lab.sh reload-otel-collector
```

**b) Prometheus: `configs/prometheus.yml.starter`.** Prometheus *pulls* metrics, so it must scrape
the Collector's exporter. Add a job named `otel-collector` with target `otel-collector:8889` and
`honor_labels: true`, so Prometheus keeps the `job="spring-petclinic"` label that the Collector sets.

```bash
./lab.sh reload-prometheus
```

Check: http://localhost:9090/targets shows the `otel-collector` job as UP, and
`./student-lab.sh check` reports metrics, traces and logs as OK.

Tip: the Collector prints every record it receives (the `debug` exporter):
`./lab.sh logs otel-collector`.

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

| Command | What it does |
|---|---|
| `./lab.sh up` | Starts the whole lab (alias: `install-all`). Checks Docker, free ports and both configs first, then waits until every tool answers |
| `./lab.sh up <tool>...` | Starts only some tools, plus what they need (Grafana starts Prometheus, PetClinic starts the Collector) |
| `./lab.sh stop [tool...]` | Stops everything, or some tools. Containers and stored data are kept |
| `./lab.sh restart <tool>...` | Restarts tools |
| `./lab.sh reload-otel-collector` | Validates `configs/otel-collector-config.yaml.starter`, then restarts the Collector and checks that it stays up |
| `./lab.sh reload-prometheus` | Validates `configs/prometheus.yml.starter` with promtool, then reloads Prometheus |
| `./lab.sh status` | Every tool: container state, HTTP check, URL, and memory used |
| `./lab.sh logs <tool>` | Follows a tool's logs (Ctrl-C to quit) |
| `./lab.sh uninstall <tool>... [--yes]` | Removes tools: container, stored data and image (asks first) |
| `./lab.sh uninstall all [--yes]` | Removes the whole lab from Docker, plus `.env` (asks first) |

Tools: `petclinic` (or `app`), `otel-collector` (or `collector`), `prometheus`, `grafana`, `jaeger`,
`opensearch`, and the optional `opensearch-dashboards` (or `dashboards`): a full UI for the logs on
http://localhost:5601. It needs about 260 MB more memory, so `./lab.sh up` leaves it out; start it
with `./lab.sh up dashboards`.

You can use plain `docker compose` too (`docker compose ps`, `docker compose logs petclinic`...).
`lab.sh` adds the port checks, config validation and readiness checks.

## Ports

Ports on your laptop are set in `.env`, which `lab.sh` creates from `.env.example` on first use.
Before starting a tool, `lab.sh` checks its port. If it is busy, it shows what is using it and
proposes the next free one:

```
[ports] Prometheus: port 9090 is already in use by prometheus (pid 1234).
[ports] I'm going to use port 9091 for Prometheus instead.
Continue with port 9091? (yes/no): no
[ports] I'm going to use port 9092 for Prometheus instead.
Continue with port 9092? (yes/no): yes
[ports] Prometheus will use port 9092 (saved in .env).
```

- The choice is saved in `.env` and used by every later command and by `student-lab.sh`.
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
./lab.sh stop                          # stop everything, keep containers and data
./lab.sh up                            # start again; your data is still there
./lab.sh uninstall grafana             # remove one tool
./lab.sh uninstall jaeger opensearch   # remove several tools
./lab.sh uninstall all                 # remove everything
./lab.sh uninstall                     # list the tools you can remove
```

Every uninstall first lists exactly what it will remove (containers, volumes, images), then asks you
to type `yes`. Add `--yes` to skip the question. Your files in `configs/` are never removed.

| Tool | Stored data removed with it |
|---|---|
| `prometheus` | Volume `prometheus-data`: all stored metrics (kept for 1 day anyway) |
| `grafana` | Volume `grafana-data`: your password and anything you created in the UI. The lab dashboard and data sources come back on the next start |
| `opensearch` | Volume `opensearch-data`: all stored logs |
| `jaeger` | Nothing: traces are kept in memory only (up to 10,000), so they are gone when Jaeger stops |
| `petclinic`, `otel-collector`, `opensearch-dashboards` | Nothing stored |
| `all` | Every container, volume and image of the lab, the network, and `.env` |

`uninstall all` keeps Docker's build cache (the Maven downloads), so a rebuild is faster;
`docker builder prune` frees it.

**After a reboot**, or when Docker Desktop starts again, the containers that were running start
again by themselves (`restart: unless-stopped`). Containers you stopped with `./lab.sh stop` stay
stopped until `./lab.sh up`.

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
└── exercises/                              # Written exercises
```

Versions (pinned in `.env.example`): Spring PetClinic `main` with OpenTelemetry Java agent 2.34.0,
OpenTelemetry Collector Contrib 0.140.0, Prometheus 2.55.1, Grafana 13.4.0, Jaeger 2.23.0,
OpenSearch 2.19.4.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `Cannot reach Docker` | Ubuntu: `sudo systemctl start docker`, and check that you are in the `docker` group (`groups`). Windows: start Docker Desktop, and turn on your Ubuntu distribution in Settings > Resources > WSL integration |
| `docker compose up failed` while downloading | A network hiccup. Run `./lab.sh up` again: finished downloads are kept |
| `$'\r': command not found` | The repository was cloned on Windows, with Windows line endings. Clone it again in the Ubuntu (WSL) terminal |
| A port is already in use | The lab proposes another one; answer `yes`. `./lab.sh status` shows the ports in use |
| `reload-otel-collector` says the config is invalid | Read the error line: it names the key and line. Nothing was restarted, so the old config keeps running |
| `student-lab.sh check`: no HTTP metrics | The Collector needs the `prometheus` exporter in the metrics pipeline, and Prometheus needs the `otel-collector` scrape job. Check http://localhost:9090/targets |
| `check`: metrics exist, but not with `job="spring-petclinic"` | Add `honor_labels: true` to the `otel-collector` scrape job, then `./lab.sh reload-prometheus` |
| `check`: no traces in Jaeger | The traces pipeline needs an `otlp` exporter to `jaeger:4317` with `tls: insecure: true` |
| `check`: no logs in OpenSearch | The logs pipeline needs an `opensearch` exporter with `http: endpoint: http://opensearch:9200`. Logs go to the index `ss4o_logs-default-namespace` |
| Grafana dashboard is empty | Prometheus must have data first: run `./student-lab.sh check` |
| OpenSearch keeps restarting | `./lab.sh logs opensearch`. If it mentions `vm.max_map_count`: `sudo sysctl -w vm.max_map_count=262144` (on Windows, in the WSL terminal) |
| A container keeps restarting | `./lab.sh logs <tool>` shows why. `./lab.sh status` shows each container's state |
| The laptop is slow | `./lab.sh status` shows the memory each tool uses. Stop what you don't need, for example `./lab.sh stop opensearch-dashboards` |

## Notes for instructors

- This repository has no solution configs. `student-lab.sh check` tells students which piece is
  missing, without giving away the YAML.
- The lab turns off OpenSearch's security plugin, and PetClinic, Prometheus and Jaeger have no
  login. All ports listen on `127.0.0.1` by default. Set `LAB_BIND=0.0.0.0` in `.env` only on a
  trusted network.
- Memory: each container has a limit, and the JVMs have small heaps (OpenSearch 512 MB, PetClinic
  256 MB). Grafana's unused bundled data sources are turned off. Measured on Ubuntu with every tool
  running: about 1.7 GB (OpenSearch 850 MB, PetClinic 350 MB, Grafana 270 MB, the rest under 100 MB each).
- The PetClinic image is built on each laptop the first time (`app/Dockerfile`). To save classroom
  bandwidth, build it once and share it: `docker save sre-otel-lab/petclinic:local | gzip > petclinic.tar.gz`,
  then students run `docker load < petclinic.tar.gz` before `./lab.sh up`.
- PetClinic has a fixed `service.instance.id`, so after a restart Prometheus sees a counter reset
  on the same series instead of a new set of series.
- `student-lab.sh errors` first sends one request of each error kind and waits until Prometheus has
  them. `rate()` ignores the first value of a new series, so without this warm-up the first burst
  in a fresh lab is undercounted. The script explains this to the students.
- The `exercises/` files were written for the earlier native install and may still mention old commands.
