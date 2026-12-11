# Exercise 01 - Install the stack and wire up the configs by hand

**Time:** about 45 minutes (plus download/build time)
**You will:** install an observability stack from plain binaries, write the Prometheus scrape config
and the OpenTelemetry Collector pipelines yourself, and start Spring PetClinic with the OTel Java agent.

```
 Spring PetClinic                OTel Collector                       Backends
 + OTel Java agent   --OTLP-->   receivers -> processors -> exporters
 (port APP_PORT)     :4318                                  |-- traces  --> Jaeger      :16686 (UI)
                                                            |-- metrics --> :8889  <--scrape-- Prometheus :9090*
                                                            '-- logs    --> workspace/logs/otel-logs.json
```
\* Prometheus uses the first free port from 9090, 9091, ... - `./lab.sh status` shows the real one.

> Run every command from the lab folder. After each command `lab.sh` prints **NEXT STEP** - follow it.

---

## Part 1 - Setup and install

```bash
./lab.sh setup      # checks Java 17+, curl, tar, git; asks which port PetClinic should use
./lab.sh install    # downloads Prometheus, otelcol-contrib, Jaeger, the OTel Java agent; clones + builds PetClinic
```

- If port 8080 is taken (Jenkins, another app...), accept the suggested port or type your own.
  To skip the question: `APP_PORT=8081 ./lab.sh setup`.
- Everything lands in `workspace/` (ignored by git). Look around:

```bash
ls workspace/bin                         # prometheus, promtool, otelcol-contrib, jaeger, opentelemetry-javaagent.jar
cat workspace/.lab_state                 # your chosen ports and finished steps
```

**Question 1.1** - The Java agent is a single `.jar`. How does it get into the app without changing
PetClinic's code? (Hint: look for `-javaagent` in `lab.sh`.)

---

## Part 2 - Prometheus: add the scrape job

```bash
./lab.sh configs    # copies the starter files into workspace/configs/
```

Open **`workspace/configs/prometheus.yml`**. It has a `global` section and a `rule_files` entry,
but `scrape_configs` is empty, so Prometheus would collect nothing.

PetClinic does not serve `/metrics` itself. The Java agent **pushes** metrics to the Collector,
and the Collector's `prometheus` exporter **publishes** them at `http://localhost:8889/metrics`
for Prometheus to **pull**.

Add one job under `scrape_configs:` that:

1. is named `otel-collector`
2. scrapes the static target `localhost:8889`
3. sets `honor_labels: true`

Why `honor_labels: true`? The Collector already labels every series with `job="petclinic"`
(taken from `OTEL_SERVICE_NAME`). Without `honor_labels`, Prometheus overwrites it with its own
job name (`otel-collector`) and moves the original to `exported_job`. Every query in this lab
filters on `job="petclinic"`.

<details>
<summary>Stuck? Show the solution</summary>

```yaml
scrape_configs:
  - job_name: "otel-collector"
    honor_labels: true
    static_configs:
      - targets: ["localhost:8889"]
```
Indentation matters: `- job_name` sits two spaces under `scrape_configs:`.
</details>

---

## Part 3 - OTel Collector: wire up the pipelines

Open **`workspace/configs/otel-collector-config.yaml`**. It declares:

| Section | Component | What it does |
|---|---|---|
| receivers | `otlp` | Listens for OTLP on 127.0.0.1:4317 (gRPC) and :4318 (HTTP) |
| processors | `memory_limiter` | Refuses data before the Collector runs out of memory |
| exporters | `otlp_grpc/jaeger` | Sends traces to Jaeger on 127.0.0.1:14317, batched by its `sending_queue` |
| exporters | `prometheus` | Serves metrics on 127.0.0.1:8889 for Prometheus to scrape |
| exporters | `file/logs` | Writes logs as JSON lines to `workspace/logs/otel-logs.json` |
| exporters | `debug` | Prints a summary of each batch into `workspace/logs/otelcol.log` |

Declaring a component does **not** run it. Only components used in a pipeline under
`service.pipelines` are started. Add three pipelines:

| Pipeline | receivers | processors | exporters |
|---|---|---|---|
| `traces` | `otlp` | `memory_limiter` | `otlp_grpc/jaeger`, `debug` |
| `metrics` | `otlp` | `memory_limiter` | `prometheus` |
| `logs` | `otlp` | `memory_limiter` | `file/logs` |

The names in a pipeline must match the declared names exactly, including the part after `/`.

<details>
<summary>Stuck? Show the solution</summary>

```yaml
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter]
      exporters: [otlp_grpc/jaeger, debug]
    metrics:
      receivers: [otlp]
      processors: [memory_limiter]
      exporters: [prometheus]
    logs:
      receivers: [otlp]
      processors: [memory_limiter]
      exporters: [file/logs]
```
</details>

**Question 3.1** - One receiver feeds three pipelines. How does the Collector know which data goes where?

**Question 3.2** - What would you add to the `metrics` pipeline to also see metric batches in `otelcol.log`?

---

## Part 4 - Review the Java agent settings

Open **`workspace/configs/petclinic-otel.env`** (no edits required). Find the answers:

| Question | Variable |
|---|---|
| Which port will PetClinic use? | `APP_PORT` (filled in from `./lab.sh setup`) |
| What service name appears in Jaeger and as `job` in Prometheus? | `OTEL_SERVICE_NAME` |
| Where does the agent send telemetry, and over which protocol? | `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_PROTOCOL` |
| How often are metrics pushed? | `OTEL_METRIC_EXPORT_INTERVAL` (ms) |

**Question 4.1** - If you changed the endpoint to port `4317` but kept `http/protobuf`, what would break? Why?

---

## Part 5 - Validate and start

```bash
./lab.sh check      # promtool check config + otelcol-contrib validate + a few lab-specific checks
./lab.sh start      # starts Jaeger, the Collector, Prometheus, then PetClinic (with the agent)
```

`check` must be all `[ok]` before `start` will run. Common errors:

| Message | Cause | Fix |
|---|---|---|
| `service must have at least one pipeline` | No pipelines yet | Part 3 |
| `references exporter "otlp/jaeger" which is not configured` | Name typo in a pipeline | Use the exact declared name, e.g. `otlp_grpc/jaeger` |
| `yaml: line N: did not find expected key` | Indentation | Use spaces, keep siblings aligned |
| `no scrape target for the Collector at localhost:8889` | Missing job | Part 2 |
| `set honor_labels: true` | Missing flag | Part 2 |
| `Port NNNN ... already in use` | Another program owns the port | Stop it (`ss -ltnp 'sport = :NNNN'` shows the owner) |

When `start` finishes, open the three UIs it prints and confirm:

- [ ] PetClinic loads at `http://localhost:<APP_PORT>/`
- [ ] Prometheus **Status > Target health** shows `otel-collector` as **UP**
- [ ] Jaeger lists the service **petclinic** (click around PetClinic first)

Something wrong? `./lab.sh logs otelcol` (or `app`, `prometheus`, `jaeger`) shows the live log.
After editing a config, apply it with `./lab.sh reload`.

**Next:** [Exercise 02 - RED metrics, traces, logs and alerts](02-red-traces-logs-alerts.md)
