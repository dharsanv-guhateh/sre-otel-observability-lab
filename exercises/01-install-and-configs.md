# Exercise 01 - Start the stack with Docker Compose and wire up the configs

**Time:** about 60 minutes (plus download and build time the first time)
**You will:** start an observability stack tool by tool with real `docker compose` commands, check
each tool yourself, write the Prometheus scrape job and the OpenTelemetry Collector exporters, and
learn to restart, reload, stop and remove containers.

```
 petclinic                        otel-collector                         Backends
 Spring PetClinic                 receivers -> processors -> exporters
 + OTel Java agent  --OTLP/HTTP-->            |-- traces  --> jaeger:4317          (UI localhost:16686)
 (localhost:8081)   :4318                     |-- metrics --> :8889 <--scrape-- prometheus (localhost:9090) --> grafana (localhost:3000)
                                              '-- logs    --> opensearch:9200      (localhost:9200)
```

> Run every command from the lab folder (where `docker-compose.yml` is). On Windows, use the
> Ubuntu (WSL) terminal.

---

## Part 0 - Read the stack before you start it

Everything the lab runs is described in one file: **`docker-compose.yml`**. Open it and find, for the
`opensearch` service: its `image`, its `ports`, its `environment`, its `volumes` and its `mem_limit`.

```bash
cp .env.example .env              # laptop ports and versions; docker compose reads .env by itself
docker compose config --services  # the services in the file
docker compose config | less      # the file with every ${VARIABLE} from .env filled in (q to quit)
```

**Question 0.1** - In `ports: "127.0.0.1:9200:9200"`, which number is the port on your laptop and
which is the port inside the container? Why `127.0.0.1` and not `0.0.0.0`?

**Question 0.2** - `opensearch-dashboards` is in the file, but not in `docker compose config --services`.
Find the line that causes this.

Before you start anything, check that the laptop ports are free (no output = free):

```bash
ss -ltn | grep -E ':(8081|9090|3000|16686|9200|8889) '
```

If a port is busy, change it in `.env` (for example `PROM_PORT=9091`). Only the laptop side
changes: inside Docker the tools still talk to each other on their normal ports.

---

## Part 1 - Start the backends one by one

For each tool: start it, check that its container is running, then check that it answers.

### 1.1 OpenSearch (stores the logs)

```bash
docker compose pull opensearch                  # download the image
docker compose up -d opensearch                 # create and start the container (-d = in the background)
docker compose ps                               # STATUS should be "Up"
docker compose logs -f opensearch               # watch it start; Ctrl-C to stop watching
curl -s 'http://localhost:9200/_cluster/health?pretty'
```

It takes 20 to 60 seconds. Ready when `"status"` is `"green"` (or `"yellow"`).

**Question 1.1** - `docker compose up` created a **volume** too. Find it with `docker volume ls`.
What would you lose if you deleted it?

### 1.2 Jaeger (stores the traces)

```bash
docker compose up -d jaeger
docker compose ps jaeger
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:16686/     # 200
```

Open http://localhost:16686. Jaeger has no services yet: nothing sends it traces.

**Question 1.2** - Jaeger's config is `configs/jaeger-config.yaml`, mounted into the container.
Find the mount in `docker-compose.yml`. Where does Jaeger keep traces, and what happens to them
when the container restarts?

### 1.3 Prometheus (stores the metrics)

Validate the config **before** you start Prometheus. `promtool` comes with the Prometheus image:

```bash
docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter
docker compose up -d prometheus
curl -s http://localhost:9090/-/ready                                   # "Prometheus Server is Ready."
```

Open http://localhost:9090/targets: only Prometheus scrapes itself so far.

**Question 1.3** - `docker compose run --rm` started a second, temporary container from the same
image. What does `--rm` do, and why `--no-deps`?

### 1.4 Grafana (dashboards)

```bash
docker compose up -d grafana
curl -s http://localhost:3000/api/health                               # "database": "ok"
```

Open http://localhost:3000 (login `admin` / `admin`). The data sources and the **SRE Lab**
dashboard folder are already there: they come from `grafana/provisioning/`. The dashboard is
empty for now.

**Question 1.4** - You started only Grafana, but `docker compose ps` shows Prometheus running too.
Find the reason in `docker-compose.yml`.

---

## Part 2 - The OpenTelemetry Collector

### 2.1 Start it with the starter config

```bash
docker compose run --rm --no-deps otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter
docker compose up -d otel-collector
docker compose logs otel-collector | tail -n 5          # "Everything is ready. Begin running and processing data."
```

### 2.2 Build and start PetClinic

PetClinic is built from source by `app/Dockerfile`, which also adds the OpenTelemetry Java agent.
Read the Dockerfile first, then:

```bash
docker compose build petclinic          # 5-10 minutes the first time; cached afterwards
docker compose up -d petclinic
docker compose logs -f petclinic        # wait for "Started PetClinicApplication"; Ctrl-C
```

Open http://localhost:8081 and click around (Find owners, Veterinarians).

**Question 2.1** - Find the `OTEL_*` variables of the `petclinic` service in `docker-compose.yml`.
Where does the agent send its data, and why is the address `otel-collector` and not `localhost`?

**Question 2.2** - The starter Collector only has the `debug` exporter. Run
`docker compose logs --tail 30 otel-collector`. What do you see, and where else does this data go?
(Answer: nowhere yet.)

### 2.3 Hands-on: add the exporters

Open **`configs/otel-collector-config.yaml.starter`** on your laptop. At the `HANDS-ON TASK`
comment, add three exporters and add each one to its pipeline (keep `debug`):

| Signal | Exporter | Settings |
|---|---|---|
| metrics | `prometheus` | `endpoint: 0.0.0.0:8889` (Prometheus will scrape it) |
| traces | `otlp/jaeger` | `endpoint: jaeger:4317`, `tls: insecure: true` |
| logs | `opensearch` | `http: endpoint: http://opensearch:9200` |

Validate, then restart the Collector so it reads the new file:

```bash
docker compose run --rm --no-deps otel-collector validate --config=/etc/lab/otel-collector-config.yaml.starter
docker compose restart otel-collector
docker compose ps otel-collector        # must stay "Up", not "Restarting"
docker compose logs --tail 20 otel-collector
```

If the validation fails, the error names the problem, for example:
`service::pipelines::traces: references exporter "otlp/jaeger" which is not configured` means the
name in the pipeline doesn't match a declared exporter.

<details>
<summary>Stuck? Show the solution</summary>

```yaml
exporters:
  debug:
    verbosity: detailed
  prometheus:
    endpoint: 0.0.0.0:8889
  otlp/jaeger:
    endpoint: jaeger:4317
    tls:
      insecure: true
  opensearch:
    http:
      endpoint: http://opensearch:9200

service:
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

**Question 2.3** - One `otlp` receiver feeds three pipelines. How does the Collector know which
data goes to which pipeline?

---

## Part 3 - Hands-on: Prometheus scrape job

PetClinic does not serve metrics to Prometheus itself. The agent **pushes** metrics to the
Collector, and the Collector's `prometheus` exporter **publishes** them on port 8889 for Prometheus
to **pull**. Check that the exporter works:

```bash
curl -s http://localhost:8889/metrics | grep -m 3 http_server_request
```

Open **`configs/prometheus.yml.starter`** and add a job under `scrape_configs:` that:

1. is named `otel-collector`
2. scrapes the static target `otel-collector:8889`
3. sets `honor_labels: true`

Why `honor_labels: true`? The Collector labels every series with `job="spring-petclinic"` (from
`OTEL_SERVICE_NAME`). Without it, Prometheus overwrites that label with its own job name and moves
the original to `exported_job`. Every query in this lab filters on `job="spring-petclinic"`.

Validate, then tell Prometheus to reload its config (no restart needed):

```bash
docker compose run --rm --no-deps --entrypoint promtool prometheus check config /etc/lab/prometheus.yml.starter
curl -X POST http://localhost:9090/-/reload
```

<details>
<summary>Stuck? Show the solution</summary>

```yaml
  - job_name: "otel-collector"
    honor_labels: true
    static_configs:
      - targets: ["otel-collector:8889"]
```
Indentation matters: `- job_name` lines up with the existing `- job_name: "prometheus"`.
</details>

**Question 3.1** - The reload works because Prometheus runs with `--web.enable-lifecycle`. Find it
in `docker-compose.yml`. What else could you do to reload it without that flag?

---

## Part 4 - Check every signal

Click around PetClinic for a minute, then:

- [ ] Prometheus http://localhost:9090/targets shows `otel-collector` as **UP**
- [ ] Prometheus query `http_server_request_duration_seconds_count{job="spring-petclinic"}` returns data
- [ ] Jaeger http://localhost:16686 lists the service **spring-petclinic**
- [ ] OpenSearch has log records: `curl -s 'http://localhost:9200/ss4o_logs-*/_count'`
- [ ] Grafana dashboard http://localhost:3000/d/petclinic-red shows data

Or let the script check all of it: `./student-lab.sh check`.

---

## Part 5 - Operate the stack

Try each command and watch `docker compose ps` after it.

| Task | Command |
|---|---|
| See what runs, and the ports | `docker compose ps` |
| Memory and CPU per container | `docker stats --no-stream` |
| A tool's log | `docker compose logs -f grafana` |
| Restart one tool | `docker compose restart grafana` |
| Stop everything, keep containers and data | `docker compose --profile dashboards stop` |
| Start it all again | `docker compose start` |
| Optional: OpenSearch Dashboards (a UI for the logs) | `docker compose up -d opensearch-dashboards`, then http://localhost:5601 |
| Images the lab uses | `docker compose images` |

Remove one tool completely (Grafana as an example):

```bash
docker compose rm -s -f grafana                 # stop and remove the container
docker volume rm sre-otel-lab_grafana-data      # remove its stored data (dashboards you created!)
docker image rm grafana/grafana:13.4.0          # remove the image
docker compose up -d grafana                    # bring it back: a fresh Grafana
```

Remove the whole lab (all containers, the network, all stored data and all images):

```bash
docker compose --profile dashboards down --volumes --rmi all
```

**Question 5.1** - Without `--profile dashboards`, `docker compose stop` leaves
`opensearch-dashboards` running. Why?

**Question 5.2** - After `docker compose restart grafana`, are the dashboards you created still
there? After `docker volume rm sre-otel-lab_grafana-data`? Why?

**Question 5.3** - Restart your laptop (or Docker Desktop). Which containers come back by
themselves? Find the setting in `docker-compose.yml`.

> **Shortcut:** `./lab.sh` runs the same commands for you, plus port checks (it proposes a free port
> and saves it in `.env`) and readiness checks: `./lab.sh up`, `./lab.sh status`,
> `./lab.sh reload-otel-collector`, `./lab.sh reload-prometheus`, `./lab.sh uninstall <tool>`.
> Use it once you know what it does.

**Next:** [Exercise 02 - RED metrics, traces, logs and alerts](02-red-traces-logs-alerts.md)
