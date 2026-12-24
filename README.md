# SRE OpenTelemetry Observability - Production Track (Linux)

Hands-on training for working engineers: build an observability platform for a Java application on
**one Ubuntu machine** (an Ubuntu laptop, Ubuntu in WSL 2 on Windows, or one VM), the way an
operations team installs it on a server. Every tool comes from its official apt repository or
release files (checksums checked), runs as a **systemd** service under its own user, listens on
127.0.0.1 only, and is configured with files in `/etc`. No Docker, no wrapper script: you type every
command and see what it does.

```
  Spring PetClinic + OTel Java agent --OTLP--> OpenTelemetry Collector --> Prometheus <-- Grafana
                                                  ^   (the only agent)  --> Jaeger
                       host metrics ---------------+                    --> OpenSearch (TLS + users)
```

It stays **light** (about 2.7 GB of RAM with everything running): one OpenTelemetry Collector
collects the app's traces, metrics and logs and the machine's metrics; there is no other agent.

## Start here

On a new machine, Module 01 clones this repository; on a machine that has it, the same command
updates it. Then follow the modules in order:

| # | Module | You learn |
|---|---|---|
| 00 | [What you build, and on what](docs/00-overview.md) | The setup, ports, machine requirements, WSL 2 |
| 01 | [Prepare your machine](docs/01-prepare-your-machine.md) | Checks, base tools, clone or update the lab, the lab helpers, `ss` |
| 02 | [The application: Spring PetClinic](docs/02-petclinic-app.md) | Build from source, choose a free port, run it, open it in the browser, run it as a hardened systemd service that restarts itself |
| 03 | [Prometheus](docs/03-prometheus.md) | Release binaries with sha256 checks, a systemd unit, retention, `promtool`, reload without restart |
| 04 | [Grafana](docs/04-grafana.md) | Signed apt repository, version hold, systemd drop-in, provisioning, admin password from a file |
| 05 | [OpenSearch with TLS and users](docs/05-opensearch.md) | Replacing the demo security, your own CA and certificates, bcrypt users, `securityadmin.sh`, least-privilege users via the REST API |
| 06 | [Jaeger](docs/06-jaeger.md) | Jaeger v2, one YAML config, memory limits in systemd |
| 07 | [The OpenTelemetry Collector](docs/07-otel-collector.md) | Receivers, processors, exporters, pipelines, host metrics, secrets in the environment, testing pipelines with `curl` |
| 08 | [Connect PetClinic](docs/08-instrument-petclinic.md) | The OTel Java agent; one error followed through Prometheus, Jaeger, OpenSearch and Grafana |
| A | [Two VMs on OpenStack](docs/appendix-a-openstack-two-vms.md) | What changes when the lab is split over two VMs (optional, not tested) |

Planned next: SRE exercises (SLOs, alerts with Alertmanager), incident drills, day-2 operations.

Other branches of this repository:

| Branch | For |
|---|---|
| `sre-otel-production-linux` (this one) | Engineers who run services on Linux: production-style setup, step by step |
| `sre-otel-observability-hands-on` | Classroom lab on a laptop with Docker Compose |
| `otel-lab-test` | Demo and reference setup |

## How to work through a module

- **Start every module with** `source ~/sre-otel-observability-lab/bin/lab-env.sh` (Module 01 also
  adds it to `~/.bashrc`). It loads the versions (`versions.env`), your ports (`~/sre-lab.env`) and
  a few helpers: `choose_port`, `render`, `wait_http`, `os_curl`, `grafana_curl`, `lab_urls`.
- **Ports are checked before every install.** If a default port is busy, `choose_port` takes the
  next free one and every later step uses it. `lab_urls` prints all URLs at any time.
- **Read before you run.** The text explains why each command is there; the questions make you look
  at what it did.
- **End every module with its check script**, for example
  `~/sre-otel-observability-lab/verify/verify-05-opensearch.sh`. It only reads, never changes
  anything, and says what to fix.

## Repository layout

```
.
├── README.md
├── versions.env                  # The version of every tool, in one place
├── bin/lab-env.sh                # Helpers loaded at the start of each module
├── docs/                         # One runbook per module
├── configs/                      # The real config files the runbooks install (@NAME@ = your port)
├── verify/                       # verify-NN-*.sh: read-only checks, one per module
├── grafana/dashboards/           # PetClinic RED + JVM dashboard (Module 08)
└── reference/native-quickstart/  # The earlier one-command installer (lab.sh), for comparison only
```

## Notes for instructors

- **Tested** (2026-12-24): Modules 01 to 08 were run block by block, exactly as written, on a fresh
  systemd-enabled Ubuntu 24.04 container standing in for a laptop; every check script passes.
  **Not tested:** WSL 2 and a real Ubuntu laptop (browser access, `localhost` forwarding from
  Windows), arm64 machines, Ubuntu 22.04, and Appendix A. Do one run on a student-like laptop
  before a class.
- **Repository access:** Module 01 clones over HTTPS. If the repository is private, students need
  access (a GitHub account with a personal access token) or a copy of the files.
- **Versions** are in `versions.env`: OpenSearch 2.19.9, Prometheus 3.13.7, Grafana 13.4.1,
  Jaeger 2.23.0, OpenTelemetry Collector contrib 0.140.0, OTel Java agent 2.34.0. Prometheus 3.13 was
  chosen because it still gets patch releases while 3.17 is out, which suggests a long-term-support
  line; check the Prometheus release cycle page before relying on that.
- **PetClinic** is built from the `main` branch of spring-projects/spring-petclinic; Module 02 prints
  the commit it built.
- **Security review needed** before this is used beyond a lab:
  - the lab CA private key is in `/root/sre-lab-ca` on each student machine;
  - the OpenSearch and Grafana admin passwords are chosen by the student (`read -s`), kept in shell
    variables, and passed to `curl` through a file descriptor (`--netrc-file`), never on a command
    line; OpenSearch stores only a bcrypt hash;
  - the service passwords (OpenSearch users `grafana` and `otelcol`) are generated with
    `openssl rand` and stored only in `/etc/grafana/provisioning/datasources/opensearch.yaml` and
    `/etc/otelcol-contrib/otelcol-contrib.conf` (both mode 640, root and the service's group);
  - the Grafana admin password file `/etc/grafana/admin-password` stays on disk (mode 640) after
    the first start;
  - the Collector talks to Jaeger, and the app to the Collector, without TLS (all on 127.0.0.1).
- **Memory:** about 2.7 GB with everything running (OpenSearch ~1.7 GB, PetClinic ~0.6 GB).
