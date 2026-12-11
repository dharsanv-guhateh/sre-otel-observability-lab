# SRE OpenTelemetry Observability - Hands-on Lab

Instrument a real Java application with OpenTelemetry and build its observability stack **by hand**:
no Docker, no pre-made configs. You download the binaries, write the Prometheus and OTel Collector
configs yourself, then use RED metrics, traces and logs to detect and investigate an incident.

A guided runner, `lab.sh`, does the plumbing (downloads, starting/stopping processes, checks) and
prints the **NEXT STEP** after every command, so you always know what to do next.

```
 Spring PetClinic                OTel Collector                       Backends
 + OTel Java agent   --OTLP-->   receivers -> processors -> exporters
 (port APP_PORT)     :4318                                  |-- traces  --> Jaeger      :16686 (UI)
                                                            |-- metrics --> :8889  <--scrape-- Prometheus :9090*
                                                            '-- logs    --> workspace/logs/otel-logs.json
```
\* Prometheus takes the first free port starting at 9090; `./lab.sh status` shows which one.

## What you will learn

- Zero-code instrumentation of a Spring Boot app with the OpenTelemetry Java agent
- OTel Collector pipelines: receivers, processors, exporters, one pipeline per signal
- Prometheus scrape configs, `honor_labels`, and PromQL for **R**ate, **E**rrors and **D**uration
- Following one request across a trace and its log lines (trace/log correlation)
- Writing alert rules, and running an incident drill from alert to root cause

## Prerequisites

| Need | Notes |
|---|---|
| Linux or macOS (amd64 or arm64) | On Windows, use WSL2 |
| Java 17 or newer (JDK) | `java -version`. PetClinic is built from source |
| `curl`, `tar`, `git` | `jq` is optional (used in exercise 02) |
| Internet access | GitHub releases, GitHub (PetClinic clone) and Maven Central |
| ~1.2 GB free disk | ~900 MB in `workspace/`, ~250 MB Maven cache in `~/.m2` |
| Free ports | 4317, 4318, 8888, 8889, 14317, 16685, 16686, plus one for the app and one for Prometheus |

## Quick start

```bash
./lab.sh setup        # prerequisites + choose the app port
./lab.sh install      # download binaries + build PetClinic (a few minutes the first time)
./lab.sh configs      # copy the starter configs into workspace/configs/
#   -> now edit the configs by hand: exercises/01-install-and-configs.md
./lab.sh check        # validate your configs
./lab.sh start        # start Jaeger, Collector, Prometheus, PetClinic
./lab.sh traffic      # generate traffic
./lab.sh verify       # check metrics, traces and logs
#   -> write alert rules: exercises/02-red-traces-logs-alerts.md (Part 4), then ./lab.sh reload
./lab.sh incident     # incident drill - watch the alert fire
./lab.sh stop
```

Follow the two exercises in order:

1. [exercises/01-install-and-configs.md](exercises/01-install-and-configs.md) - install, edit `prometheus.yml` and the Collector pipelines, start the stack
2. [exercises/02-red-traces-logs-alerts.md](exercises/02-red-traces-logs-alerts.md) - RED metrics, traces, logs, alert rules, incident drill, debrief

## Commands

| Command | What it does |
|---|---|
| `./lab.sh setup` | Checks Java 17+, curl, tar, git and ports; asks for `APP_PORT`; creates `workspace/` |
| `./lab.sh install` | Downloads Prometheus, otelcol-contrib, Jaeger, the Java agent; clones and builds PetClinic |
| `./lab.sh configs [--force]` | Copies the starters into `workspace/configs/` (`--force` overwrites your edits) |
| `./lab.sh check` | `promtool check config`, `otelcol-contrib validate`, and lab-specific checks |
| `./lab.sh start` | Starts all four processes in the background and waits until each one answers |
| `./lab.sh traffic [seconds]` | Normal browsing traffic, default 60s |
| `./lab.sh verify` | Checks RED metrics in Prometheus, traces in Jaeger, trace-linked logs in the log file |
| `./lab.sh incident [seconds]` | Error-heavy traffic, default 180s, printing alert states every 15s |
| `./lab.sh reload` | Re-validates configs, reloads Prometheus, restarts the Collector |
| `./lab.sh status` | Finished steps, running processes, URLs |
| `./lab.sh logs <app\|otelcol\|prometheus\|jaeger>` | Follows a process log |
| `./lab.sh stop` | Stops all lab processes |
| `./lab.sh reset [--all]` | Clears configs, logs, data and progress (keeps downloads); `--all` deletes `workspace/` |

Useful environment variables:

| Variable | Default | Use |
|---|---|---|
| `APP_PORT` | asked during setup | `APP_PORT=8081 ./lab.sh setup` skips the question |
| `PROM_PORT` | first free from 9090 | Force a Prometheus port during setup |
| `LAB_BIND` | `127.0.0.1` | `LAB_BIND=0.0.0.0 ./lab.sh start` to open the UIs from another machine (e.g. a VM) |
| `PROM_VERSION`, `OTELCOL_VERSION`, `JAEGER_VERSION`, `OTEL_JAVA_AGENT_VERSION` | 3.17.0, 0.167.0, 2.23.0, 2.34.0 | Pin other versions during install |

## Repository layout

```
.
├── README.md
├── lab.sh                                  # Guided CLI runner printing NEXT STEP after every command
├── configs/
│   ├── prometheus.yml.starter              # Minimal Prometheus config students edit (scrape job)
│   ├── otel-collector-config.yaml.starter  # Collector with receivers/exporters declared, pipelines left to wire up
│   └── petclinic-otel.env.example          # OTel Java agent settings + APP_PORT
├── exercises/
│   ├── 01-install-and-configs.md           # Install, edit prometheus.yml and the Collector pipelines, start
│   └── 02-red-traces-logs-alerts.md        # RED, traces, logs, alert rules, incident drill, debrief
└── workspace/                              # Created at runtime, gitignored
    ├── bin/                                # prometheus, promtool, otelcol-contrib, jaeger, opentelemetry-javaagent.jar
    ├── spring-petclinic/                   # Clone of https://github.com/spring-projects/spring-petclinic
    ├── configs/                            # YOUR edited copies of the starters + alert-rules.yml
    ├── logs/                               # Process logs and otel-logs.json
    ├── data/  run/                         # Prometheus TSDB, pid files
    └── .lab_state                          # Chosen APP_PORT/PROM_PORT and finished steps
```

The files in `configs/` are never edited during the lab. Students edit the copies in
`workspace/configs/`, so `./lab.sh configs --force` or `./lab.sh reset` always gives a clean start.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `Port NNNN is already in use` | Another program (often a Docker lab) owns it. `ss -ltnp 'sport = :NNNN'` shows the owner. Stop it or choose another app port |
| `check` fails | Read the `[XX]` lines. The tables in exercise 01, Part 5 list the common causes |
| `verify`: no requests counted | Run `./lab.sh traffic`, wait 30s. Still nothing: check the `metrics` pipeline and `honor_labels: true` |
| `verify`: service not in Jaeger | Check the `traces` pipeline uses `otlp_grpc/jaeger`; see `./lab.sh logs otelcol` |
| PetClinic build fails | Needs a JDK (not just a JRE) 17+ and access to Maven Central. Re-run `./lab.sh install` |
| `incident`: no alert rules loaded | Write `workspace/configs/alert-rules.yml` (exercise 02, Part 4) and run `./lab.sh reload` |

## Notes for instructors

- Solutions are inside collapsible **Stuck?** blocks in exercise 01; the alert rules are given in exercise 02.
- All services listen on `127.0.0.1` only by default. Use `LAB_BIND=0.0.0.0` only on a trusted network:
  PetClinic, Prometheus and Jaeger have no authentication.
- PetClinic's `/oups` page throws an exception on purpose; the traffic and incident commands use it to create errors.
- The lab was tested on Linux amd64 with Java 21 and the default versions above.
