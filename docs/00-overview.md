# Module 00 - What you build, and on what

**Time:** 15 minutes of reading
**You will:** understand the setup before you type anything: one machine, one application (an
online shop), five monitoring tools you install yourself, and how the shop's telemetry reaches them.

## The setup

Everything runs on **one Ubuntu machine**: your Ubuntu laptop, Ubuntu in WSL 2 on a Windows laptop,
or one Ubuntu VM.

- **The application** is the [OpenTelemetry Demo](https://opentelemetry.io/docs/demo/): an online
  shop of about 15 microservices in different languages, with a load generator that never stops
  and feature flags that break it on purpose. It runs in **Docker**, as it is shipped.
- **The monitoring tools** are installed the way they are installed on a production server: from the
  vendor's apt repository or release files (checksum checked), under their own system user, as
  **systemd** services, configured with files in `/etc`. No Docker for them.

```
  your browser:  http://localhost:8080 (shop)   :9090 Prometheus   :3000 Grafana   :16686 Jaeger
        |
  +-----|-----------------------------------------------------------------------------------+
  |     |              Ubuntu (laptop / WSL 2 / VM)                 every port on 127.0.0.1  |
  |     v                                                                                     |
  |  Docker: OpenTelemetry Demo shop                     systemd services (you install them)  |
  |  15 services --OTLP--> demo's Collector  --OTLP-->  OTel Collector --> Prometheus <-- Grafana
  |                        (agent)        docker0 bridge  (gateway)    --> Jaeger              |
  |                                                          ^         --> OpenSearch          |
  |                                     host metrics --------+                                 |
  +-------------------------------------------------------------------------------------------+
```

**Agent and gateway.** The shop's own Collector (the *agent*) collects everything next to the
services. Your Collector (the *gateway*) is the only door into the tools: it holds their addresses
and passwords, and sends each signal to its store. This is how companies run OpenTelemetry.

## The order of the course

The application comes **first**, the monitoring after it: this is how it happens at work, too.

| Module | What | Port (default) |
|---|---|---|
| [01](01-prepare-your-machine.md) | Prepare the machine, get the lab files | - |
| [02](02-otel-demo-app.md) | **The shop**: Docker Engine, the OpenTelemetry Demo, check the ports, open it in the browser | 8080 (+10000) |
| [03](03-prometheus.md) | **Prometheus**: metrics database | 9090 |
| [04](04-grafana.md) | **Grafana**: dashboards and alerts, connected to Prometheus | 3000 |
| [05](05-opensearch.md) | **OpenSearch**: log store with TLS and users, connected to Grafana | 9200 (+9300) |
| [06](06-jaeger.md) | **Jaeger**: trace store and UI | 16686 (+14317, 16685) |
| [07](07-otel-collector.md) | **OpenTelemetry Collector** (gateway): receives everything, sends it on; host metrics | 4317, 4318 (+8888, 8889, 13133) |
| [08](08-connect-the-demo.md) | **Connect the shop**: hands-on, the agent's exporter; the shop in every tool | - |
| [09](09-grafana-dashboards.md) | **Dashboards**: a RED dashboard per service, in the browser, then as code | - |
| [10](10-alerts-and-incidents.md) | **Alerts and an incident**: an alert rule, break the shop with a feature flag, find the cause, fix it | - |

Each module ends with a `verify/verify-NN-....sh` script that checks your work and only reads.

## Ports: always check first

The default ports above are popular: another program on your laptop may already use one. Before
each tool is installed, the module checks its port with `ss`, and if the port is busy picks the
next free one. Your choices are saved in `~/sre-lab.env` and used by every later step, for example:

```
SHOP_PORT=8080
PROM_PORT=9090
GRAFANA_PORT=3001      <- 3000 was busy on this laptop
```

Every tool and the shop's entry point listen on **127.0.0.1** only (the gateway also on the docker0
bridge address, for the shop's Collector): reachable from your browser on the same machine, not
from the network. On WSL 2, Windows forwards `localhost` to WSL, so you use the Windows browser.
(The shop's internal services publish random ports of their own; see the instructor notes in the
README.)

## What the machine needs

| | Minimum | Better |
|---|---|---|
| OS | Ubuntu 24.04 LTS (22.04 should work too; the lab is tested on 24.04) | |
| RAM | 8 GB, with the demo's minimal mode (WSL 2: 8 GB given to WSL) | 16 GB |
| CPU | 2 cores | 4 cores |
| Free disk | 30 GB (container images, logs, metrics) | 50 GB |
| Network | Internet access to github.com, ghcr.io, docker.com, apt.grafana.com, artifacts.opensearch.org, the Ubuntu mirrors | |
| Rights | `sudo` | |

Memory used when everything runs (measured on the test machine; yours will differ a little):

| What | Memory |
|---|---|
| The shop, minimal mode (Docker, 19 containers) | about 3 GB |
| OpenSearch | about 1.7 GB (heap 1 GB) |
| Grafana | about 0.25 GB |
| Prometheus, Jaeger, Collector | about 0.1-0.3 GB each |
| **Total** | **about 5-6 GB** (full mode: about 3 GB more) |

## Windows laptops: WSL 2

The lab needs **systemd** in WSL (every tool is a systemd service). Recent WSL versions enable it
for new Ubuntu installs; Module 01 checks it. If it is off, put this in `/etc/wsl.conf` inside
Ubuntu:

```ini
[boot]
systemd=true
```

and give WSL enough memory in `C:\Users\<you>\.wslconfig` on Windows:

```ini
[wsl2]
memory=8GB
```

Install **Docker Engine inside Ubuntu** (Module 02), not Docker Desktop: with Docker Desktop the
shop's containers run in a separate VM and cannot reach the tools you install in Ubuntu.

Then, in Windows PowerShell: `wsl --shutdown`, and open Ubuntu again.

## How to read the modules

- Run the commands **in order**, in a terminal on the lab machine. Each code block is safe to copy
  as a whole.
- `source "$LAB_DIR/bin/lab-env.sh"` at the start of each module loads your ports and a few
  helpers (`choose_port`, `render`, `lab_urls`). `LAB_DIR` is the folder you cloned the lab into
  (Module 01; the default is `~/sre-otel-observability-lab`). Read that file: it is short.
- Files in `configs/` are the real configuration files. Some contain `@NAME@` placeholders (a port
  you chose); `render` fills them in before they are installed.
- **Questions** in the text are for discussion: there is no single right answer.

**Two machines instead of one?** [Appendix A](appendix-a-openstack-two-vms.md) has the notes for
splitting the lab over two VMs on OpenStack, the way a company would run it (not tested yet).

**Next:** [Module 01 - Prepare your machine](01-prepare-your-machine.md)
