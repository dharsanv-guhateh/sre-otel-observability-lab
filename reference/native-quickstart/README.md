# SRE OpenTelemetry Observability - Hands-on Lab

Instrument a real Java application with OpenTelemetry and build its observability stack **by hand**,
without Docker. You install Prometheus, Grafana, Jaeger, OpenSearch and the OpenTelemetry Collector,
wire up the Collector pipelines and the Prometheus scrape job yourself, then create errors and
traffic spikes and investigate them with metrics, traces and logs.

Two scripts do the plumbing:

- **`lab.sh`** installs, starts, stops and uninstalls the tools. After every command it prints the
  **NEXT STEP**, so you always know what to do next.
- **`student-lab.sh`** runs the exercises: baseline traffic, an error burst, a traffic spike, and
  following one request from its log line to its trace.

```
 Spring PetClinic                 OTel Collector                          Backends
 + OTel Java agent  --OTLP/HTTP-->  receivers -> processors -> exporters
 (:8081)            :4318                                    |-- traces  --> Jaeger (OTLP :14317, UI :16686)
                                                             |-- metrics --> :8889 <--scrape-- Prometheus :9090 --> Grafana :3000
                                                             '-- logs    --> OpenSearch :9200 (HTTPS)

 App log with trace ids: workspace/petclinic.log
```
The starter Collector config only has a `debug` exporter. Adding the Prometheus, Jaeger and
OpenSearch exporters is your hands-on task. The ports shown are the defaults: if one is busy,
the lab moves it (see [Ports](#ports)).

## What you will learn

- Zero-code instrumentation of a Spring Boot app with the OpenTelemetry Java agent
- OTel Collector pipelines: receivers, processors, exporters, one pipeline per signal
- Prometheus scrape configs, `honor_labels`, and PromQL for **R**ate, **E**rrors and **D**uration
- Reading a RED dashboard in Grafana during an error burst and a traffic spike
- Following one request from a log line to its trace (trace/log correlation)
- Client errors (4xx) vs server errors (5xx) in metrics, traces and alerts

## Prerequisites

| Need | Notes |
|---|---|
| Linux with `apt` and `systemd` (Ubuntu/Debian) | Tested on Ubuntu 24.04, amd64. arm64 downloads are supported but untested. On Windows, use WSL2 with systemd enabled |
| `sudo` rights | Grafana, OpenSearch and the Collector are installed as system packages |
| Java 17 or newer (JDK) | `java -version`. PetClinic is built from source |
| `curl`, `tar`, `git`, `jq` | `jq` is used by `student-lab.sh` |
| Internet access | GitHub releases, GitHub (PetClinic clone), Maven Central, apt.grafana.com, artifacts.opensearch.org |
| About 4.5 GB free disk | ~1 GB in `workspace/`, ~250 MB Maven cache in `~/.m2`, ~3 GB for the Grafana, OpenSearch and Collector packages |
| At least 4 GB free RAM | OpenSearch alone reserves 1 GB of heap |

## Quick start

Every command from a fresh machine to a running lab, configs included, is in
**[SETUP-GUIDE.md](SETUP-GUIDE.md)**.

Install everything in one go:

```bash
./lab.sh install-all                # all of the install commands below, one after the other
```

or one tool at a time:

```bash
./lab.sh clone-app                  # build PetClinic + download the OTel Java agent
./lab.sh install-prometheus         # Prometheus (default :9090)
./lab.sh install-grafana            # Grafana (default :3000) + Prometheus data source + lab dashboard
./lab.sh install-jaeger-opensearch  # Jaeger UI (default :16686), OpenSearch (default :9200)
./lab.sh install-otel-collector     # Collector (default OTLP :4317 / :4318)
```

Then:

```bash
#   Hands-on: edit the two starter configs (see "Hands-on tasks" below), then:
./lab.sh reload-otel-collector
./lab.sh reload-prometheus

./lab.sh run-petclinic              # the app with the OTel agent (default :8081)
./lab.sh status                     # every component, its URL and port

./student-lab.sh check              # is telemetry flowing? tells you what is missing
./student-lab.sh baseline           # then: errors, cpu, log - watch them in Grafana
```

When you are done: `./lab.sh stop` to stop everything, `./lab.sh uninstall <tool>` to remove one
tool, or `./lab.sh uninstall all` to remove everything.

## Step by step

### 1. Install the tools

`./lab.sh install-all` runs steps 1 to 5 in order and stops at the first error. To install one
tool at a time, run the commands yourself:

| # | Command | Check it worked |
|---|---|---|
| 1 | `./lab.sh clone-app` | `workspace/spring-petclinic/target/*.jar` and `workspace/bin/opentelemetry-javaagent.jar` exist |
| 2 | `./lab.sh install-prometheus` | Prints `Prometheus is ready on http://localhost:<port>` |
| 3 | `./lab.sh install-grafana` | Prints the Grafana URL and the dashboard URL. First login: `admin` / `admin` |
| 4 | `./lab.sh install-jaeger-opensearch` | Prints the Jaeger UI URL and `OpenSearch is ready on https://localhost:<port>`. It asks for an OpenSearch admin password (see below) |
| 5 | `./lab.sh install-otel-collector` | Prints `The Collector is running (service): OTLP gRPC :4317, OTLP HTTP :4318` |

`install-jaeger-opensearch` is the same as running `./lab.sh install-jaeger` and
`./lab.sh install-opensearch` one after the other.

**OpenSearch password:** OpenSearch needs an admin password of at least 8 characters with an
upper-case letter, a lower-case letter, a digit and a special character. The script asks for it
twice and does not store it. To skip the question, export it first:
`export OPENSEARCH_INITIAL_ADMIN_PASSWORD='<your-password>'`. OpenSearch applies its own, stricter
strength check, so a password that passes the script's check can still be rejected during install.
OpenSearch then answers on **HTTPS** with a self-signed certificate and asks for a login:
`curl -sk -u admin:'<your-password>' https://localhost:9200`.

### 2. Hands-on tasks: wire up the pipelines

Edit the files in `configs/` and always write the **default** ports. If the lab moved a port,
it rewrites it for you in the running copy under `workspace/`.

**a) Collector: `configs/otel-collector-config.yaml.starter`.** At the `HANDS-ON TASK` comment, add:

| Signal | Exporter to add | Where it sends |
|---|---|---|
| metrics | `prometheus` | listens on `0.0.0.0:8889` for Prometheus to scrape |
| traces | `otlp` to Jaeger | `localhost:14317`, without TLS (`tls: insecure: true`) |
| logs | `opensearch` | `https://localhost:9200`, with basic auth and TLS verification skipped (self-signed certificate) |

Add each exporter to its pipeline, keep `debug`, then validate and deploy:

```bash
./lab.sh reload-otel-collector   # validates the config; nothing is deployed if it is invalid
```

**b) Prometheus: `configs/prometheus.yml.starter`.** Prometheus *pulls* metrics, so it must scrape
the Collector's exporter. Add a job named `otel-collector` with target `localhost:8889` and
`honor_labels: true`, so Prometheus keeps the `job="spring-petclinic"` label that the Collector sets.

```bash
./lab.sh reload-prometheus       # validates with promtool, then restarts Prometheus
```

Check: `http://localhost:9090/targets` shows the `otel-collector` job as UP.

### 3. Run the app

```bash
./lab.sh run-petclinic
```

The app sends traces, metrics and logs over OTLP to the Collector, and pushes metrics every 15s.
Its own log, `workspace/petclinic.log`, prints `trace_id` and `span_id` on every line.

### 4. Exercises: create errors and spikes, watch them in Grafana

Open the dashboard first: `http://localhost:3000/d/petclinic-red` (folder **SRE Lab**). It shows
request rate, error ratio, p95 latency, requests by status code and route, and JVM CPU, heap and
threads. It refreshes every 10s.

| Command | What it does | Watch |
|---|---|---|
| `./student-lab.sh check` | Checks every endpoint, metrics in Prometheus, traces in Jaeger and trace ids in the app log, and says which hands-on task is missing | Terminal |
| `./student-lab.sh log` | One failing request (`/oups`) with a trace id chosen by the script: its log lines, its Jaeger link, and an OpenSearch query | Log line -> Jaeger trace |
| `./student-lab.sh baseline` | 60s of healthy traffic; saves Rate, Errors, p95 and CPU as your baseline | Dashboard |
| `./student-lab.sh errors` | A burst of HTTP 500, 400 and 404 errors plus normal requests. Compares HTTP metrics, Jaeger error spans and ERROR log lines, and checks whether a ">5% error ratio" alert would fire | *Error ratio*, *Request rate by status code*, Jaeger, the log |
| `./student-lab.sh cpu` | A traffic spike: 8 concurrent clients for 60s on the heaviest pages. Shows live JVM CPU next to Prometheus | *JVM CPU*, *Request rate*, *p95 latency* |
| `./student-lab.sh trace-logs <trace_id>` | All log lines for one trace. Without an id, lists recent ones | Terminal |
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

## Ports

Every command checks its ports before it starts anything. If a default port is busy, it shows
what is using it and proposes the next free one:

```
[ports] Prometheus: port 9090 is already in use by another program (...).
[ports] I'm going to use port 9091 for Prometheus instead.
Continue with port 9091? (yes/no): no
[ports] I'm going to use port 9092 for Prometheus instead.
Continue with port 9092? (yes/no): yes
```

- The choice is saved in `workspace/.lab_state` and reused by later commands, `status` and `student-lab.sh`.
- `LAB_AUTO_YES=1 ./lab.sh <command>` accepts the proposed ports without asking.
- `./lab.sh status` always shows the ports actually in use.

| Component | Default port(s) | Listens on |
|---|---|---|
| PetClinic | 8081 | all interfaces |
| Prometheus | 9090 | all interfaces |
| Grafana | 3000 | all interfaces (login required) |
| Jaeger | UI 16686; query gRPC 16685; OTLP from the Collector 14317 (gRPC) and 14318 (HTTP) | UI on all interfaces, the rest on 127.0.0.1 |
| OpenSearch | HTTP 9200 (HTTPS + login), transport 9300 | 127.0.0.1 |
| Collector | OTLP 4317 (gRPC) and 4318 (HTTP); Prometheus exporter 8889; own metrics 8888 (fixed) | as written in your Collector config (the starter uses `0.0.0.0`); 8888 on 127.0.0.1 |

## Commands

### `lab.sh`

| Command | What it does |
|---|---|
| `./lab.sh install-all` | Runs every install command below in order: `clone-app`, `install-prometheus`, `install-grafana`, `install-jaeger`, `install-opensearch`, `install-otel-collector` |
| `./lab.sh clone-app` | Clones and builds Spring PetClinic, downloads the OpenTelemetry Java agent |
| `./lab.sh install-prometheus` | Downloads Prometheus 2.55.1 into `workspace/bin/` and starts it with the starter config |
| `./lab.sh reload-prometheus` | Validates `configs/prometheus.yml.starter` with promtool and restarts Prometheus |
| `./lab.sh install-grafana` | Installs Grafana from apt.grafana.com, starts it, and runs `setup-grafana` |
| `./lab.sh setup-grafana` | Adds the "Prometheus (SRE lab)" data source and the lab dashboard to Grafana. Run it again if Prometheus moved to another port |
| `./lab.sh install-jaeger-opensearch` | Runs `install-jaeger` and `install-opensearch` |
| `./lab.sh install-jaeger` | Downloads Jaeger 2.23.0 and starts it with in-memory storage |
| `./lab.sh install-opensearch` | Installs OpenSearch 2.x from artifacts.opensearch.org and starts it |
| `./lab.sh install-otel-collector` | Installs OpenTelemetry Collector Contrib 0.140.0 (Debian package + systemd) and deploys the starter config |
| `./lab.sh reload-otel-collector` | Validates `configs/otel-collector-config.yaml.starter` and redeploys the Collector |
| `./lab.sh run-petclinic` | Starts PetClinic with the OTel Java agent |
| `./lab.sh status` | Every component: UP/DOWN, URL and port |
| `./lab.sh stop` | Stops everything the lab started; keeps everything installed |
| `./lab.sh uninstall <tool>... [--yes]` | Removes one or more tools: `petclinic`, `prometheus`, `grafana`, `jaeger`, `opensearch`, `otel-collector` (asks first) |
| `./lab.sh uninstall all [--yes]` | Removes everything the lab installed, plus the whole `workspace/` folder (asks first) |

### Environment variables for `lab.sh`

| Variable | Use |
|---|---|
| `LAB_AUTO_YES=1` | Accept proposed ports without asking |
| `OPENSEARCH_INITIAL_ADMIN_PASSWORD` | OpenSearch admin password (asked for if not set) |
| `LAB_OTELCOL_MODE=binary` | Run the Collector as a plain process from `workspace/bin/` instead of the Debian package |
| `OTEL_METRIC_EXPORT_INTERVAL` | How often PetClinic pushes metrics, in ms (default 15000) |

## Stopping, restarting and uninstalling

```bash
./lab.sh stop                          # stop everything, keep it installed
./lab.sh uninstall grafana             # remove one tool
./lab.sh uninstall jaeger opensearch   # remove several tools
./lab.sh uninstall all                 # remove everything
./lab.sh uninstall                     # list the tools you can remove
```

Every uninstall first lists exactly what it will stop and delete, then asks you to type `yes`.
Add `--yes` to skip the question.

| Tool | What `uninstall <tool>` removes |
|---|---|
| `petclinic` | The PetClinic clone and build, the OTel Java agent, the app log and the student baseline |
| `prometheus` | Prometheus binaries, its data (all stored metrics) and its running config copy |
| `grafana` | The Grafana package, its apt repository and key, its config, data (including dashboards you created) and logs |
| `jaeger` | The Jaeger binary and its generated config. Traces are kept in memory only, so they are gone once Jaeger stops |
| `opensearch` | The OpenSearch package, its apt repository and key, its config, data (all stored logs) and logs |
| `otel-collector` | The Collector package and `/etc/otelcol-contrib`, or the binary in `workspace/bin/` |
| `all` | All of the above, the whole `workspace/` folder, and the downloaded archives in `/tmp` |

Each tool's saved ports are removed too, so a reinstall checks its ports again. Uninstall never
removes Java, git, curl and the other apt prerequisites, the Maven cache in `~/.m2`, or a Grafana,
OpenSearch or Collector that was installed before the lab. To install a tool again, run its install
command (`./lab.sh clone-app` for `petclinic`).

**After a reboot:** Grafana, OpenSearch and the Collector start again by themselves (systemd).
Prometheus, Jaeger and PetClinic do not. Start them with `./lab.sh reload-prometheus`,
`./lab.sh install-jaeger` and `./lab.sh run-petclinic`.

## Repository layout

```
.
├── README.md
├── SETUP-GUIDE.md                          # Every command from a fresh machine to a running lab (includes the solutions)
├── lab.sh                                  # Installs, starts, stops and uninstalls the tools; prints NEXT STEP
├── student-lab.sh                          # Exercises: check, log, baseline, errors, cpu, trace-logs, red
├── configs/
│   ├── prometheus.yml.starter              # Prometheus config you edit (add the Collector scrape job)
│   ├── otel-collector-config.yaml.starter  # Collector config you edit (add the exporters)
│   └── petclinic-otel.env.example          # Reference: OTel Java agent settings explained
├── grafana/
│   └── dashboards/petclinic-red.json       # RED + JVM dashboard, loaded by ./lab.sh setup-grafana
├── exercises/
│   ├── 01-install-and-configs.md           # Install the tools, write the Collector and Prometheus configs
│   └── 02-red-traces-logs-alerts.md        # RED metrics, traces, logs, alert rules, an incident drill
└── workspace/                              # Created at runtime, gitignored
    ├── bin/                                # prometheus, promtool, jaeger, opentelemetry-javaagent.jar
    ├── spring-petclinic/                   # Clone of https://github.com/spring-projects/spring-petclinic
    ├── prometheus.yml                      # Running copy of the Prometheus starter (ports filled in)
    ├── jaeger-config.yaml                  # Generated Jaeger config
    ├── prom-data/                          # Prometheus data
    ├── *.log, *.pid                        # Process logs (petclinic.log has trace ids) and pid files
    ├── student-baseline                    # Baseline saved by ./student-lab.sh baseline
    └── .lab_state                          # Chosen ports and what the lab installed
```

The Collector's running config is `/etc/otelcol-contrib/config.yaml` (Debian package), or
`workspace/otelcol-config.yaml` with `LAB_OTELCOL_MODE=binary`.

## Troubleshooting

| Symptom | What to do |
|---|---|
| A port is already in use | The lab proposes another one; answer `yes`. `./lab.sh status` shows the ports in use |
| `reload-otel-collector` says the config is invalid | Read the error line: it names the key and line. Nothing was deployed, so the old config keeps running |
| The Collector does not start | Debian package: `sudo journalctl -u otelcol-contrib -n 50`. Binary mode: `workspace/otelcol.log` |
| `student-lab.sh check`: no HTTP metrics | The Collector needs the `prometheus` exporter in the metrics pipeline, and Prometheus needs the `otel-collector` scrape job. Check `http://localhost:9090/targets` |
| `check`: metrics exist, but not with `job="spring-petclinic"` | Add `honor_labels: true` to the `otel-collector` scrape job, then `./lab.sh reload-prometheus` |
| `check`: no traces in Jaeger | The traces pipeline needs an `otlp` exporter to `localhost:14317` with `tls: insecure: true` |
| Grafana dashboard is empty | Prometheus must have data first (`./student-lab.sh check`). If Prometheus moved to another port, run `./lab.sh setup-grafana` |
| `./lab.sh status` shows OpenSearch DOWN | It can take a minute to start. Then: `sudo journalctl -u opensearch -n 50` |
| PetClinic does not start | Read `workspace/petclinic.log`. The build needs a JDK 17+ (not just a JRE) and access to Maven Central |

## Notes for instructors

- The solution configs are in step 6 of [SETUP-GUIDE.md](SETUP-GUIDE.md). Students doing the
  hands-on tasks shouldn't read it first: `student-lab.sh check` tells them which piece is missing,
  without giving away the YAML.
- PetClinic, Prometheus and the Jaeger UI have no authentication and listen on all interfaces, and so
  does the Collector with the starter config. Run the lab on a trusted network or behind a firewall.
- `./lab.sh setup-grafana` only changes a Grafana that the lab installed. For a Grafana you had
  before, it prints how to add the data source and import the dashboard by hand.
- `student-lab.sh` replaces the Docker-based `student-lab.sh` on the `otel-lab-test` branch. Its `cpu`
  command creates a traffic spike on the app, not a busy loop in a container.
