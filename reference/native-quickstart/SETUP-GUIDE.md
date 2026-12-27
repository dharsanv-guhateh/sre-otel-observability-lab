# Setup guide: from a fresh machine to a running lab

Every command, in order: clone the branch, build PetClinic, install and start the tools, configure
the Collector and Prometheus, start the app, and check that telemetry flows. For what each tool
does and why, read the [README](README.md).

> **This guide contains the solution to the hands-on tasks** (the Collector exporters and the
> Prometheus scrape job). Students who want to write the configs themselves should follow
> [Hands-on tasks](README.md#2-hands-on-tasks-wire-up-the-pipelines) in the README instead, and
> use step 6 only to compare.

Tested on: Ubuntu 24.04, amd64. Needs `sudo`, internet access, about 4.5 GB free disk and 4 GB free RAM.

## 1. Install the prerequisites

```bash
sudo apt-get update
sudo apt-get install -y git curl tar jq openjdk-17-jdk
java -version        # must say 17 or newer
```

## 2. Clone the branch

```bash
cd ~
git clone --branch sre-otel-production-linux --single-branch \
  git@github.com:dharsanv-guhateh/sre-otel-observability-lab.git
# No SSH key on this machine? Use HTTPS instead:
# git clone --branch sre-otel-production-linux --single-branch \
#   https://github.com/dharsanv-guhateh/sre-otel-observability-lab.git

cd ~/sre-otel-observability-lab/reference/native-quickstart
chmod +x lab.sh student-lab.sh
```

If the repository is private, the machine needs your SSH key, or a GitHub token for HTTPS.

## 3. Set the OpenSearch password

```bash
# At least 8 characters, with an upper-case letter, a lower-case letter, a digit
# and a special character. Don't use quotes (' ") or backslashes (\):
# step 6 writes the password into a YAML file.
export OPENSEARCH_INITIAL_ADMIN_PASSWORD='<your-strong-password>'
```

Run steps 3 to 6 in the same terminal, so the password is still set in step 6.

## 4. Build PetClinic and download the OTel Java agent

```bash
./lab.sh clone-app
```

Check: `workspace/spring-petclinic/target/*.jar` and `workspace/bin/opentelemetry-javaagent.jar` exist.

## 5. Install and start the tools

```bash
LAB_AUTO_YES=1 ./lab.sh install-prometheus         # Prometheus     :9090
LAB_AUTO_YES=1 ./lab.sh install-grafana            # Grafana        :3000, plus data source and dashboard
LAB_AUTO_YES=1 ./lab.sh install-jaeger-opensearch  # Jaeger UI :16686, OpenSearch :9200
LAB_AUTO_YES=1 ./lab.sh install-otel-collector     # Collector      OTLP :4317 / :4318
./lab.sh status
```

If a default port is busy, `LAB_AUTO_YES=1` takes the next free one without asking. `./lab.sh status`
shows the ports actually in use.

## 6. Configure the Collector and Prometheus

These commands overwrite the starter configs in `configs/`. Don't commit them:
`git checkout configs/` puts the starters back.

**Collector:** adds the Prometheus, Jaeger and OpenSearch exporters. The heredoc fills in the
password from step 3.

```bash
cat > configs/otel-collector-config.yaml.starter <<EOF
extensions:
  basicauth/opensearch:
    client_auth:
      username: admin
      password: "${OPENSEARCH_INITIAL_ADMIN_PASSWORD}"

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
EOF

./lab.sh reload-otel-collector     # checks the config first; deploys nothing if it is invalid
```

The password is now stored in plain text in this file and in `/etc/otelcol-contrib/config.yaml`.

**Prometheus:** adds the scrape job for the Collector. Run it only once, because a second run
adds the job twice.

```bash
cat >> configs/prometheus.yml.starter <<'EOF'
  - job_name: "otel-collector"
    honor_labels: true
    static_configs:
      - targets: ["localhost:8889"]
EOF

./lab.sh reload-prometheus         # checks with promtool, then restarts Prometheus
```

Check: `http://localhost:9090/targets` shows the `otel-collector` job as UP.

## 7. Start PetClinic

```bash
./lab.sh run-petclinic             # the app with the OTel Java agent, on :8081
./lab.sh status                    # every component should be UP
./student-lab.sh check             # metrics, traces and logs flowing? says what is missing
```

## 8. Open the UIs

| Tool | URL |
|---|---|
| PetClinic | http://localhost:8081 |
| Grafana dashboard | http://localhost:3000/d/petclinic-red (first login `admin` / `admin`) |
| Prometheus targets | http://localhost:9090/targets |
| Jaeger | http://localhost:16686 |
| OpenSearch | `curl -sk -u admin:"$OPENSEARCH_INITIAL_ADMIN_PASSWORD" https://localhost:9200` |

On a remote VM, use the VM's IP address instead of `localhost`. If the lab moved a port, use the
port from `./lab.sh status`.

## 9. Run the exercises

```bash
./student-lab.sh baseline     # 60s of healthy traffic, saved as your baseline
./student-lab.sh errors       # a burst of 500, 400 and 404 errors
./student-lab.sh cpu          # a traffic spike
./student-lab.sh log          # one failing request, from its log line to its Jaeger trace
./student-lab.sh red          # current Rate / Errors / Duration next to your baseline
./student-lab.sh trace-logs   # recent trace ids; add an id to see its log lines
```

[Exercises](README.md#4-exercises-create-errors-and-spikes-watch-them-in-grafana) in the README says
what to watch in Grafana, Jaeger and the log for each one.

## Stop, restart, clean up

```bash
./lab.sh stop                  # stop everything, keep it installed
./lab.sh uninstall all         # remove everything (asks for 'yes'; add --yes to skip the question)
```

**After a reboot:** Grafana, OpenSearch and the Collector start again by themselves (systemd).
Start the other three yourself:

```bash
./lab.sh reload-prometheus
./lab.sh install-jaeger
./lab.sh run-petclinic
```

If something does not work, see [Troubleshooting](README.md#troubleshooting) in the README.
