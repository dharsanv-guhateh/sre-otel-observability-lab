# SRE OpenTelemetry Observability - Production Track (Linux VMs)

Hands-on training for working engineers: build an observability platform for a Java application on
**Ubuntu 24.04 VMs in OpenStack**, the way an operations team does it in production. You install
every component from its official repository or release, run it as a **systemd** service under its
own user, secure it with **TLS and logins**, open only the ports it needs, and verify each step.
There is no wrapper script: you type every command and see what it does.

```
  app-vm                                         obs-vm
  Spring PetClinic + OTel Java agent             OTel Collector (gateway)  :4317 TLS
  OTel Collector (agent) + host metrics  ---->     -> Prometheus + Alertmanager
                              OTLP/gRPC + TLS      -> Jaeger (traces stored in OpenSearch)
                                                   -> OpenSearch (logs, TLS + users)
                                                 Grafana, behind nginx :443
```

Other branches of this repository:

| Branch | For |
|---|---|
| `sre-otel-production-linux` (this one) | Engineers who run services on Linux VMs: production-style setup, step by step |
| `sre-otel-observability-hands-on` | Classroom lab on a laptop with Docker Compose |
| `otel-lab-test` | Demo and reference setup |

## Modules

| # | Module | You learn | Status |
|---|---|---|---|
| 00 | [Architecture and OpenStack](docs/00-architecture-and-openstack.md) | Why two VMs and two Collectors, security groups, jump host, SSH tunnels | Ready |
| 01 | [Base server setup](docs/01-base-server-setup.md) | Host names, updates and package holds, UTC time, swap, ufw, your own CA | Ready |
| 02 | [OpenSearch with TLS and users](docs/02-opensearch.md) | apt repository with signing key, replacing the demo security, certificates, bcrypt users, heap, `securityadmin.sh` | Ready |
| 03 | Prometheus and Alertmanager | Release binaries with sha256 checks, writing systemd units, retention, alert rules | Planned |
| 04 | Grafana | apt install, provisioning data sources and dashboards from files | Planned |
| 05 | Jaeger | Traces stored in OpenSearch, a least-privilege OpenSearch user | Planned |
| 06 | OTel Collector gateway | TLS receiver, exporters to every backend, validate before reload | Planned |
| 07 | App VM | PetClinic as a systemd service with the Java agent, Collector agent with host metrics | Planned |
| 08 | nginx in front | One HTTPS entry point, basic auth for Prometheus and Jaeger | Planned |
| 09 | SRE exercises | RED dashboard, alerts reaching Alertmanager, error bursts and load spikes | Planned |
| 10 | Incident drills | Collector down, disk full, OpenSearch red, expired certificate, bad config | Planned |
| 11 | Day-2 operations | Backups and restore, upgrades, log rotation | Planned |
| 12 | Ansible | Rebuild both VMs with one playbook | Planned |

## How to work through a module

- **Every command block says which VM it runs on** (`obs-vm`, `app-vm`, both, or your laptop).
  Connect with `ssh obs` / `ssh app` (Module 00 sets this up).
- **Start every module with** `source ~/sre-lab.env` (the two private addresses, Module 01).
- **Read before you run.** The text explains why each command is there; the questions make you
  look at what it did.
- **End every module with its check script**, for example
  `~/sre-otel-observability-lab/verify/verify-02-opensearch.sh`. It only reads, never changes
  anything, and says what to fix.

## Repository layout

```
.
├── README.md
├── docs/                         # One runbook per module
├── configs/                      # Config files the runbooks install (opensearch/, later prometheus/, ...)
├── verify/                       # verify-NN-*.sh: read-only checks, one per module
├── grafana/dashboards/           # RED + JVM dashboard (Module 04)
└── reference/native-quickstart/  # The earlier one-command installer (lab.sh) and its exercises, for comparison
```

`reference/native-quickstart/` is the earlier version of this branch: `lab.sh` installs everything on
one machine with a single command. It is kept to compare with, not to follow.

## Notes for instructors

- **Tested** (2026-12-24): Modules 01 and 02 were run block by block, exactly as written, on two
  systemd-enabled Ubuntu 24.04 containers standing in for the two VMs; both check scripts pass.
  **Not tested:** the OpenStack commands in Module 00 (security groups, servers, floating IP, SSH
  jump host) and the extra-disk step in Module 02. Do a first run on your OpenStack before a class.
- **Security review needed:** the lab runs its own CA (key in `/root/sre-lab-ca` on obs-vm). The
  OpenSearch admin password is chosen by each student and stored only as a bcrypt hash; the runbook
  passes it to `curl` on the command line in a few checks (Question 2.4 discusses this).
- **Versions:** OpenSearch 2.19.9 (the latest 2.19 patch when this was written), Ubuntu 24.04.
- **Sizing:** obs-vm 4 vCPU / 8 GB / 50 GB; app-vm 2 vCPU / 4 GB / 20 GB. OpenSearch alone used about
  2.5 GB of RAM in the test (2 GB heap).
