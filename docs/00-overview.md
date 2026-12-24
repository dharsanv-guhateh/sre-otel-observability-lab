# Module 00 - What you build, and on what

**Time:** 15 minutes of reading
**You will:** understand the setup before you type anything: one machine, one application, four
monitoring tools, and one OpenTelemetry Collector that connects them.

## The setup

Everything runs on **one Ubuntu machine**: your Ubuntu laptop, Ubuntu in WSL 2 on a Windows laptop,
or one Ubuntu VM. Every tool is installed the way it is installed on a production server: from the
vendor's apt repository or release files (checksum checked), under its own system user, as a
**systemd service**, configured with files in `/etc`. No Docker.

```
                                  your browser (http://localhost:...)
                                        |
   +------------------------------------|---------------------------------------------+
   |  Ubuntu (laptop / WSL 2 / VM)      |                     all ports on 127.0.0.1   |
   |                                    v                                               |
   |  Spring PetClinic --OTLP--> OpenTelemetry Collector --metrics--> Prometheus <-- Grafana
   |  (+ OTel Java agent)          ^         |   (scraped)                     |   |
   |                               |         +--traces---> Jaeger <-----------(link)  |
   |  this machine --hostmetrics---+         +--logs-----> OpenSearch <-----------+   |
   +------------------------------------------------------------------------------------+
```

**Why one Collector?** It is the only agent on the machine. The app sends all three signals
(traces, metrics, logs) to it with one protocol (OTLP); the Collector also reads the host's CPU,
memory, disk and network itself (no node_exporter); then it sends each signal to the tool that
stores it. Change a backend, and only the Collector's config changes, never the app.

## The order of the course

The application comes **first**, the monitoring after it: this is how it happens at work, too.

| Module | What | Port (default) |
|---|---|---|
| [01](01-prepare-your-machine.md) | Prepare the machine, get the lab files | - |
| [02](02-petclinic-app.md) | **Spring PetClinic**: build, check the port, run it, open it in the browser, run it as a service | 8080 |
| [03](03-prometheus.md) | **Prometheus**: metrics database | 9090 |
| [04](04-grafana.md) | **Grafana**: dashboards, connected to Prometheus | 3000 |
| [05](05-opensearch.md) | **OpenSearch**: log store with TLS and users, connected to Grafana | 9200 (+9300) |
| [06](06-jaeger.md) | **Jaeger**: trace store and UI | 16686 (+14317, 16685) |
| [07](07-otel-collector.md) | **OpenTelemetry Collector**: receives everything, sends it on; host metrics | 4317, 4318 (+8888, 8889, 13133) |
| [08](08-instrument-petclinic.md) | **Connect the app**: the OpenTelemetry Java agent; see one request in all tools | - |

Each module ends with a `verify/verify-NN-....sh` script that checks your work and only reads.

## Ports: always check first

The default ports above are popular: another program on your laptop may already use one. Before
each tool is installed, the module checks its port with `ss`, and if the port is busy picks the
next free one. Your choices are saved in `~/sre-lab.env` and used by every later step, for example:

```
APP_PORT=8080
PROM_PORT=9090
GRAFANA_PORT=3001      <- 3000 was busy on this laptop
```

Every tool listens on **127.0.0.1** only: reachable from your browser on the same machine, not from
the network. On WSL 2, Windows forwards `localhost` to WSL, so you use the Windows browser.

## What the machine needs

| | Minimum | Better |
|---|---|---|
| OS | Ubuntu 24.04 LTS (22.04 should work too; the lab is tested on 24.04) | |
| RAM | 8 GB (WSL 2: 6 GB given to WSL) | 16 GB |
| CPU | 2 cores | 4 cores |
| Free disk | 15 GB | 25 GB |
| Network | Internet access to github.com, apt.grafana.com, artifacts.opensearch.org, the Ubuntu mirrors, Maven Central | |
| Rights | `sudo` | |

Memory used when everything runs (measured on the test machine with `systemctl show -p MemoryCurrent`;
yours will differ a little):

| Service | Memory |
|---|---|
| PetClinic + Java agent | ~0.6 GB (heap max 512 MB) |
| OpenSearch | ~1.7 GB (heap 1 GB, plus file cache) |
| Grafana | ~0.25 GB |
| Prometheus, Jaeger, Collector | under 0.1 GB each |
| **Total** | **about 2.7 GB** |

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
memory=6GB
```

Then, in Windows PowerShell: `wsl --shutdown`, and open Ubuntu again.

## How to read the modules

- Run the commands **in order**, in a terminal on the lab machine. Each code block is safe to copy
  as a whole.
- `source ~/sre-otel-observability-lab/bin/lab-env.sh` at the start of each module loads your
  ports and a few helpers (`choose_port`, `render`, `lab_urls`). Read that file: it is short.
- Files in `configs/` are the real configuration files. Some contain `@NAME@` placeholders (a port
  you chose); `render` fills them in before they are installed.
- **Questions** in the text are for discussion: there is no single right answer.

**Two machines instead of one?** [Appendix A](appendix-a-openstack-two-vms.md) has the notes for
splitting the lab over two VMs on OpenStack, the way a company would run it (not tested yet).

**Next:** [Module 01 - Prepare your machine](01-prepare-your-machine.md)
