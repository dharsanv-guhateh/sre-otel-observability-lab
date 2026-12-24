# SRE OpenTelemetry Observability - Production Track (Linux)

Hands-on training for working engineers, on **one Ubuntu machine** (an Ubuntu laptop, Ubuntu in
WSL 2 on Windows, or one VM). The application is the **OpenTelemetry Demo**, an online shop of
about 15 microservices, running in Docker as it is shipped. Students install every monitoring tool
**themselves, with real Linux commands**: from the vendor's apt repository or release files
(checksums checked), as **systemd** services under their own users, on 127.0.0.1, configured with
files in `/etc`. Every module ends by printing the tool's URL, so you continue in the browser:
build dashboards, write alert rules, break the shop with a feature flag and find the cause.

```
  Docker: OpenTelemetry Demo shop              systemd services, installed by the student
  15 services --OTLP--> demo's Collector --->  OTel Collector (gateway) --> Prometheus <-- Grafana
                        (agent)                     ^                   --> Jaeger
                                   host metrics ----+                   --> OpenSearch (TLS + users)
```

## Start here

Module 01 clones this repository on a new machine and updates it on one that has it. Then follow
the modules in order:

| # | Module | You learn |
|---|---|---|
| 00 | [What you build, and on what](docs/00-overview.md) | The setup, agent and gateway, ports, machine requirements, WSL 2 |
| 01 | [Prepare your machine](docs/01-prepare-your-machine.md) | Checks, base tools, clone or update the lab, the lab helpers, `ss` |
| 02 | [The application: the OpenTelemetry Demo shop](docs/02-otel-demo-app.md) | Docker Engine from its apt repo, the demo pinned to a release, ports, start it without monitoring, open it in the browser |
| 03 | [Prometheus](docs/03-prometheus.md) | Release binaries with sha256 checks, a systemd unit, retention, `promtool`, reload without restart |
| 04 | [Grafana](docs/04-grafana.md) | Signed apt repository, version hold, systemd drop-in, provisioning, admin password from a file |
| 05 | [OpenSearch with TLS and users](docs/05-opensearch.md) | Replacing the demo security, your own CA and certificates, bcrypt users, `securityadmin.sh`, least-privilege users via the REST API |
| 06 | [Jaeger](docs/06-jaeger.md) | Jaeger v2, one YAML config, memory limits in systemd |
| 07 | [The OpenTelemetry Collector](docs/07-otel-collector.md) | The gateway: receivers, processors, exporters, pipelines, host metrics, secrets in the environment, testing pipelines with `curl` |
| 08 | [Connect the shop](docs/08-connect-the-demo.md) | **Hands-on:** the agent's exporter to the gateway; the shop in Jaeger, Prometheus, OpenSearch |
| 09 | [Dashboards in Grafana](docs/09-grafana-dashboards.md) | A RED dashboard per service in the browser (variables, PromQL, logs panel, links), then as code |
| 10 | [Alerts, and a real incident](docs/10-alerts-and-incidents.md) | An alert rule in the browser and as code, a feature flag breaks payments, find the cause, fix, resolve |
| A | [Two VMs on OpenStack](docs/appendix-a-openstack-two-vms.md) | What changes when the lab is split over two VMs (optional, not tested) |

Other branches of this repository:

| Branch | For |
|---|---|
| `sre-otel-production-linux` (this one) | Engineers who run services on Linux: install, configure and use every tool |
| `sre-otel-observability-hands-on` | Classroom lab with PetClinic, everything in Docker Compose |
| `otel-lab-test` | Demo and reference setup |

## How to work through a module

- **Start every module with** `source "$LAB_DIR/bin/lab-env.sh"`. `LAB_DIR` is the folder the lab
  is cloned into: `~/sre-otel-observability-lab` by default, any other folder works (Module 01 saves
  it in `~/.bashrc`). It loads the versions (`versions.env`), your ports (`~/sre-lab.env`) and
  a few helpers: `choose_port`, `render`, `wait_http`, `os_curl`, `grafana_curl`, `demo_compose`,
  `lab_urls`.
- **Ports are checked before every install.** If a default port is busy, `choose_port` takes the
  next free one and every later step uses it. `lab_urls` prints every URL at any time.
- **Read before you run.** The text explains why each command is there; the questions make you look
  at what it did.
- **End every module with its check script**, for example `verify/verify-05-opensearch.sh`. It
  only reads, never changes anything, and says what to fix.

## Repository layout

```
.
├── README.md
├── versions.env                  # The version of every tool and of the demo, in one place
├── bin/lab-env.sh                # Helpers loaded at the start of each module
├── docs/                         # One runbook per module
├── configs/                      # The real config files the runbooks install (@NAME@ = your port)
│   └── otel-demo/                # The lab's changes to the demo: compose override, Collector exporter
├── verify/                       # verify-NN-*.sh: read-only checks, one per module
└── reference/native-quickstart/  # The earlier one-command installer (lab.sh), for comparison only
```

## Notes for instructors

- **Tested** (2026-12-24): Modules 01 to 10 were run block by block, exactly as written, on a fresh
  systemd-enabled Ubuntu 24.04 container with Docker Engine inside, standing in for a laptop, with
  the lab cloned into a non-default folder (`LAB_DIR=~/sre-otel-production-lab`) next to another
  branch's checkout in `~/sre-otel-observability-lab`; every check script passes. Steps done by clicking in the browser (building the dashboard in Module 09,
  the alert rule in Module 10, the feature-flag page) are **not** automatically tested; their
  results are tested through the same files and APIs. **Not tested:** WSL 2 and a real laptop
  (browser access, `localhost` forwarding from Windows), arm64, Ubuntu 22.04, the demo's full mode,
  and Appendix A. Do one run on a student-like laptop before a class.
- **Repository access:** Module 01 clones over HTTPS. If the repository is private, students need
  access (a GitHub account with a personal access token) or a copy of the files.
- **Versions** are in `versions.env`: OpenTelemetry Demo 3.2.0 (git tag *and* images, via
  `DEMO_VERSION` in the demo's `.env.override`), OpenSearch 2.19.9, Prometheus 3.13.7, Grafana
  13.4.1, Jaeger 2.23.0, OpenTelemetry Collector contrib 0.140.0. Prometheus 3.13 was chosen because
  it still gets patch releases while 3.17 is out, which suggests a long-term-support line; check the
  Prometheus release cycle page before relying on that.
- **First start downloads** about 2-3 GB of container images per laptop; on a classroom network,
  start Module 02 early or pre-pull the images.
- **Security review needed** before this is used beyond a lab:
  - Docker commands run with `sudo` (the lab does not add students to the root-equivalent `docker`
    group);
  - the shop's entry point is bound to 127.0.0.1, but the demo's internal services publish random
    ports on all addresses (as the demo ships them); on an untrusted network, use a host firewall;
  - the gateway's `otlp/demo` receiver listens on the docker0 bridge address, without
    authentication: any container on the machine can send to it;
  - the lab CA private key is in `/root/sre-lab-ca` on each student machine;
  - the OpenSearch and Grafana admin passwords are chosen by the student (`read -s`), kept in shell
    variables, and passed to `curl` through a file descriptor (`--netrc-file`), never on a command
    line; OpenSearch stores only a bcrypt hash;
  - the service passwords (OpenSearch users `grafana` and `otelcol`) are generated with
    `openssl rand` and stored only in `/etc/grafana/provisioning/datasources/opensearch.yaml` and
    `/etc/otelcol-contrib/otelcol-contrib.conf` (both mode 640, root and the service's group);
  - the Grafana admin password file `/etc/grafana/admin-password` stays on disk (mode 640) after
    the first start;
  - telemetry from the demo to the gateway, and from the gateway to Jaeger, is not encrypted (all on
    this machine).
