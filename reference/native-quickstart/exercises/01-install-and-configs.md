# Exercise 01 - Install the stack and wire up the configs by hand

**Time:** about 45 minutes (plus download and build time)
**You will:** install Prometheus, Grafana, Jaeger, OpenSearch and the OpenTelemetry Collector, write
the Collector pipelines and the Prometheus scrape job yourself, and start Spring PetClinic with the
OpenTelemetry Java agent.

```
 Spring PetClinic                 OTel Collector                          Backends
 + OTel Java agent  --OTLP/HTTP-->  receivers -> processors -> exporters
 (:8081)            :4318                                    |-- traces  --> Jaeger (OTLP :14317, UI :16686)
                                                             |-- metrics --> :8889 <--scrape-- Prometheus :9090 --> Grafana :3000
                                                             '-- logs    --> OpenSearch :9200 (HTTPS)
```

The ports are the defaults. If one is busy, the lab moves it: `./lab.sh status` always shows the
ports in use.

> Run every command from the lab folder, `reference/native-quickstart`. After each command
> `lab.sh` prints **NEXT STEP**: follow it.

---

## Part 1 - Install the tools

Prerequisites: Ubuntu or Debian with `sudo`, and `git curl tar jq openjdk-17-jdk` installed. See
[SETUP-GUIDE.md](../SETUP-GUIDE.md) steps 1 and 2 to install them and clone the lab.

OpenSearch needs an admin password: at least 8 characters with an upper-case letter, a lower-case
letter, a digit and a special character. Avoid quotes and backslashes: you will write it into a
YAML file in Part 2.

```bash
export OPENSEARCH_INITIAL_ADMIN_PASSWORD='<your-strong-password>'

./lab.sh clone-app                  # clone and build PetClinic, download the OTel Java agent
./lab.sh install-prometheus         # Prometheus, started with the starter config
./lab.sh install-grafana            # Grafana, plus the Prometheus data source and the lab dashboard
./lab.sh install-jaeger-opensearch  # Jaeger (traces in memory) and OpenSearch (HTTPS + login)
./lab.sh install-otel-collector     # the Collector, with the starter config
./lab.sh status
```

`./lab.sh install-all` runs the same five commands in one go.

Everything the lab downloads lands in `workspace/` (ignored by git). Look around:

```bash
ls workspace/bin             # prometheus, promtool, jaeger, opentelemetry-javaagent.jar
cat workspace/.lab_state     # the ports in use and what the lab installed
```

**Question 1.1** - Prometheus and Jaeger run from `workspace/bin/`, but Grafana, OpenSearch and the
Collector are installed as system packages. Which ones start again by themselves after a reboot? Why?

---

## Part 2 - OTel Collector: add the exporters

Open **`configs/otel-collector-config.yaml.starter`**. It has an `otlp` receiver, a `batch`
processor, and one exporter: `debug`, which only prints what it receives. Every pipeline sends to
`debug`, so nothing reaches Prometheus, Jaeger or OpenSearch yet.

At the `HANDS-ON TASK` comment, add three exporters, and add each one to its pipeline. Keep `debug`.

| Pipeline | Exporter to add | Settings |
|---|---|---|
| `metrics` | `prometheus` | listen on `0.0.0.0:8889`, for Prometheus to scrape |
| `traces` | `otlp/jaeger` | send to `localhost:14317`, without TLS (`tls: insecure: true`) |
| `logs` | `opensearch` | send to `https://localhost:9200`, log in as `admin`, skip TLS verification (the certificate is self-signed) |

The `opensearch` exporter logs in through an **extension**: declare `basicauth/opensearch` under
`extensions:` with the user and password, point the exporter's `auth.authenticator` at it, and list
it under `service.extensions`.

Always write the **default** ports. If the lab moved a port, it rewrites it for you in the copy it
deploys.

Declaring a component does **not** run it. Only components listed in a pipeline under
`service.pipelines` (and extensions listed under `service.extensions`) are started.

<details>
<summary>Stuck? Show the solution</summary>

```yaml
extensions:
  basicauth/opensearch:
    client_auth:
      username: admin
      password: "<your-strong-password>"

receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318

processors:
  batch:

exporters:
  debug:
    verbosity: detailed
  prometheus:
    endpoint: 0.0.0.0:8889
  otlp/jaeger:
    endpoint: localhost:14317
    tls:
      insecure: true
  opensearch:
    http:
      endpoint: https://localhost:9200
      auth:
        authenticator: basicauth/opensearch
      tls:
        insecure_skip_verify: true

service:
  extensions: [basicauth/opensearch]
  pipelines:
    traces:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug, otlp/jaeger]
    metrics:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug, prometheus]
    logs:
      receivers: [otlp]
      processors: [batch]
      exporters: [debug, opensearch]
```
</details>

Validate and deploy:

```bash
./lab.sh reload-otel-collector   # validates first; nothing is deployed if the config is invalid
```

If it says the config is invalid, read the error line: it names the key and the line. The old
config keeps running until yours is valid.

**Question 2.1** - One receiver feeds three pipelines. How does the Collector know which data goes where?

**Question 2.2** - The password is now in plain text in the config. Where else could it come from
in production?

---

## Part 3 - Prometheus: add the scrape job

Open **`configs/prometheus.yml.starter`**. It only scrapes Prometheus itself.

PetClinic does not serve `/metrics`. The Java agent **pushes** metrics to the Collector, and the
Collector's `prometheus` exporter **publishes** them on `localhost:8889` for Prometheus to **pull**.

Add one job under `scrape_configs:` that:

1. is named `otel-collector`
2. scrapes the static target `localhost:8889`
3. sets `honor_labels: true`

Why `honor_labels: true`? The Collector already labels every series with `job="spring-petclinic"`
(from the service name). Without `honor_labels`, Prometheus overwrites it with its own job name
(`otel-collector`) and moves the original to `exported_job`. Every query in this lab and the
Grafana dashboard filter on `job="spring-petclinic"`.

<details>
<summary>Stuck? Show the solution</summary>

```yaml
scrape_configs:
  - job_name: "prometheus"
    static_configs:
      - targets: ["localhost:9090"]
  - job_name: "otel-collector"
    honor_labels: true
    static_configs:
      - targets: ["localhost:8889"]
```
Indentation matters: `- job_name` sits two spaces under `scrape_configs:`.
</details>

```bash
./lab.sh reload-prometheus       # checks with promtool, then restarts Prometheus
```

Check: `http://localhost:9090/targets` shows the `otel-collector` job as **UP**.

---

## Part 4 - Start PetClinic with the Java agent

```bash
./lab.sh run-petclinic
```

Open `lab.sh` and find `step_run_petclinic`. Answer from what you read there:

| Question | Where to look |
|---|---|
| Which service name appears in Jaeger and as `job` in Prometheus? | `OTEL_SERVICE_NAME` |
| Where does the agent send telemetry, and over which protocol? | `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_PROTOCOL` |
| How often are metrics pushed? | `OTEL_METRIC_EXPORT_INTERVAL` (ms) |
| How does the agent get into the app without changing PetClinic's code? | `-javaagent` |
| Why does every line of `workspace/petclinic.log` show a `trace_id`? | `logging.pattern.correlation` |

[configs/petclinic-otel.env.example](../configs/petclinic-otel.env.example) explains each agent
setting.

**Question 4.1** - If you changed the endpoint to port `4317` but kept `http/protobuf`, what would
break? Why?

---

## Part 5 - Check that telemetry flows

```bash
./lab.sh status            # every component: UP/DOWN, URL and port
./student-lab.sh check     # metrics, traces and logs; says which hands-on task is missing
```

Click around PetClinic for a minute, then confirm:

- [ ] PetClinic loads at `http://localhost:8081/`
- [ ] Prometheus **Status > Targets** shows `otel-collector` as **UP**
- [ ] Jaeger lists the service **spring-petclinic**
- [ ] The Grafana dashboard `http://localhost:3000/d/petclinic-red` (folder **SRE Lab**) shows
      request rate and JVM panels. First login: `admin` / `admin`
- [ ] OpenSearch has PetClinic's logs:
      `curl -sk -u admin:"$OPENSEARCH_INITIAL_ADMIN_PASSWORD" 'https://localhost:9200/_cat/indices?v'`

| Symptom | Fix |
|---|---|
| `check`: no HTTP metrics | The `prometheus` exporter must be in the metrics pipeline (Part 2), and the `otel-collector` job in Prometheus (Part 3) |
| `check`: metrics exist, but not with `job="spring-petclinic"` | Add `honor_labels: true` (Part 3), then `./lab.sh reload-prometheus` |
| `check`: no traces in Jaeger | The traces pipeline needs `otlp/jaeger` to `localhost:14317` with `tls: insecure: true` |
| No index in OpenSearch | The logs pipeline needs the `opensearch` exporter with the right password. Collector log: `sudo journalctl -u otelcol-contrib -n 50` |
| Grafana dashboard is empty | Prometheus needs data first (`./student-lab.sh check`). If Prometheus moved to another port: `./lab.sh setup-grafana` |
| PetClinic does not start | Read `workspace/petclinic.log`. The build needs a JDK 17+ and access to Maven Central |

**Next:** [Exercise 02 - RED metrics, traces, logs and alerts](02-red-traces-logs-alerts.md)
