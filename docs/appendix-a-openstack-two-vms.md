# Appendix A - Two VMs on OpenStack (optional, not tested)

The main course runs everything on **one machine** (Modules 00-08). A company would split it:
the application on its own VM, the monitoring tools on another, with firewalls between them. This
appendix keeps the OpenStack part of an earlier, two-VM version of the course, for a later
"move it to production" exercise. **Nothing here has been tested yet.**

What changes when you split the lab over two VMs:

| On one machine (this course) | On two VMs |
|---|---|
| Every tool listens on 127.0.0.1 | The tools that other VMs call listen on the private address (`network.host`, `--web.listen-address`, `endpoint: 0.0.0.0:...`) |
| No firewall needed | ufw on each VM plus OpenStack security groups: allow only the ports another VM needs (for example OTLP 4317 from app-vm to obs-vm) |
| Collector to Jaeger and the app to the Collector in plain text | TLS between the VMs: a certificate for the Collector gateway from the lab CA, the CA certificate copied to app-vm |
| One Collector | Two: an *agent* on app-vm (app data + host metrics) and a *gateway* on obs-vm (sends to the backends) |
| Certificates for `localhost` | Certificates with the VM names and private addresses in the subjectAltName |
| Browser on `localhost` | SSH tunnels through a jump host, or nginx with HTTPS in front |

Module numbers in the text below refer to that earlier version.

## 1. What you will build

```
                          your laptop
                 SSH (and later HTTPS through nginx)
                               |
  OpenStack project, private network (example 10.0.0.0/24)
  +--------------------------------+          +------------------------------------------------+
  | app-vm   2 vCPU, 4 GB          |   OTLP   | obs-vm   4 vCPU, 8 GB, 50 GB disk              |
  |                                |  gRPC    |                                                |
  | Spring PetClinic (systemd)     |  + TLS   | OTel Collector, gateway   :4317 (TLS)          |
  |   + OTel Java agent            | -------> |   metrics -> Prometheus   :9090 -> Alertmanager|
  | OTel Collector, agent          |   4317   |   traces  -> Jaeger       :16686               |
  |   + host metrics (CPU, disk)   |          |   logs    -> OpenSearch   :9200 (TLS + users)  |
  +--------------------------------+          | Jaeger stores its traces in OpenSearch too     |
                                              | Grafana :3000                                  |
                                              | nginx :443 - the only web port open outside    |
                                              +------------------------------------------------+
```

Why two VMs and two Collectors?

- **The app and its monitoring fail independently.** If the app VM is overloaded or down, the
  monitoring still shows you what happened. This is why production never runs the observability
  backend on the application servers.
- **Agent + gateway is the standard OpenTelemetry pattern.** The *agent* Collector on every app
  server collects local data (host metrics, the app's telemetry) and forwards it. The *gateway*
  Collector is the single entry point to the backends: TLS, batching, retries and routing are
  configured in one place, not on every server.
- **Only one port crosses the network**: 4317 from app-vm to obs-vm, encrypted. Everything else on
  obs-vm listens on localhost or is blocked by the firewall.

### Ports

| VM | Port | What | Reachable from |
|---|---|---|---|
| both | 22 | SSH | obs-vm: your laptop. app-vm: obs-vm only (jump host) |
| obs-vm | 4317 | Collector gateway, OTLP gRPC + TLS | app-vm only |
| obs-vm | 443 | nginx: Grafana, Prometheus, Jaeger, Alertmanager (Module 09) | your laptop |
| obs-vm | 9200, 9300 | OpenSearch HTTP and transport | obs-vm itself only |
| obs-vm | 9090, 9093, 3000, 16686 | Prometheus, Alertmanager, Grafana, Jaeger | obs-vm itself (nginx in front) |
| app-vm | 8080 (or the free port you pick in Module 02) | PetClinic | app-vm itself, and obs-vm (nginx, Module 09) |

Until Module 09 you reach the web UIs through an **SSH tunnel** (step 5).

**The order of the course** follows real life: first the **application** runs on app-vm, without any
monitoring (Module 02). Then you build the monitoring platform on obs-vm, tool by tool (Modules
03-07). Finally you *onboard* the application to it (Module 08).

**Question 0.1** - Two layers block traffic: the OpenStack **security group** (outside the VM) and
**ufw** (inside the VM, Module 01). Why use both?

## 2. What you need from your OpenStack administrator

- A project with room for 2 VMs (6 vCPU, 12 GB RAM, about 80 GB disk)
- An **Ubuntu 24.04** image, a private network with a router to the internet, and one floating IP
- The VMs must reach the internet (Ubuntu, OpenSearch, Grafana apt repositories, GitHub, Maven
  Central). If they must use a proxy, ask for its address before you start.
- Your laptop's public IP or your training network's CIDR (for the SSH rule), here `TRAINER_CIDR`

The commands below use the `openstack` command-line client. You can do the same in the Horizon web UI
(Network > Security Groups, Compute > Instances). Load your project credentials first
(Horizon > API Access > *Download OpenStack RC File*):

<!-- run: laptop -->
```bash
source ~/Downloads/<project>-openrc.sh          # asks for your OpenStack password
openstack image list | grep -i 24.04
openstack flavor list
openstack network list
```

## 3. Security groups

One group per VM role. Rules point at the *other group*, not at IP addresses, so they keep working
when VMs are re-created with new addresses.

<!-- run: laptop -->
```bash
TRAINER_CIDR=203.0.113.0/24        # <- your laptop's public IP/32 or the training network

openstack security group create sre-obs --description "SRE lab: observability VM"
openstack security group create sre-app --description "SRE lab: application VM"

# obs-vm: SSH and HTTPS from the trainer network, OTLP from the app VMs
openstack security group rule create sre-obs --protocol tcp --dst-port 22   --remote-ip "$TRAINER_CIDR"
openstack security group rule create sre-obs --protocol tcp --dst-port 443  --remote-ip "$TRAINER_CIDR"
openstack security group rule create sre-obs --protocol tcp --dst-port 4317 --remote-group sre-app

# app-vm: SSH and PetClinic only from obs-vm (jump host, nginx)
openstack security group rule create sre-app --protocol tcp --dst-port 22   --remote-group sre-obs
openstack security group rule create sre-app --protocol tcp --dst-port 8080 --remote-group sre-obs

openstack security group rule list sre-obs
openstack security group rule list sre-app
```

New security groups allow all *outgoing* traffic, so the VMs can reach the apt repositories.

## 4. Key pair and the two VMs

<!-- run: laptop -->
```bash
ls ~/.ssh/id_ed25519.pub || ssh-keygen -t ed25519 -C "sre-lab"
openstack keypair create --public-key ~/.ssh/id_ed25519.pub sre-lab-key

IMAGE="Ubuntu 24.04"             # <- the name from 'openstack image list'
NET="private"                    # <- your private network from 'openstack network list'

openstack server create obs-vm --image "$IMAGE" --flavor <4vcpu-8gb-flavor> \
  --boot-from-volume 50 --network "$NET" --security-group sre-obs --key-name sre-lab-key
openstack server create app-vm --image "$IMAGE" --flavor <2vcpu-4gb-flavor> \
  --boot-from-volume 20 --network "$NET" --security-group sre-app --key-name sre-lab-key

openstack server list            # wait until both are ACTIVE; note their private IPs

openstack floating ip create <external-network>
openstack server add floating ip obs-vm <floating-ip>
```

Only obs-vm gets a floating IP. app-vm stays on the private network: you reach it *through*
obs-vm. This is a **jump host** (bastion), the usual way to reach servers without public addresses.

Write down three addresses, you need them in every module:

| Name | Example | Where from |
|---|---|---|
| obs-vm floating IP | 198.51.100.20 | `openstack server list` |
| obs-vm private IP (`OBS_IP`) | 10.0.0.11 | `openstack server list` |
| app-vm private IP (`APP_IP`) | 10.0.0.12 | `openstack server list` |

## 5. SSH access from your laptop

Add this to `~/.ssh/config` on your laptop (create the file if it does not exist):

```
Host obs
    HostName 198.51.100.20          # obs-vm floating IP
    User ubuntu
    IdentityFile ~/.ssh/id_ed25519

Host app
    HostName 10.0.0.12              # app-vm private IP
    User ubuntu
    IdentityFile ~/.ssh/id_ed25519
    ProxyJump obs                   # go through obs-vm
```

<!-- run: laptop -->
```bash
ssh obs hostname                   # first time: type 'yes' to accept the host key
ssh app hostname
```

To open a web UI that only listens on obs-vm (before Module 09), forward a port through SSH. For
example, Grafana on obs-vm:3000 becomes http://localhost:3000 on your laptop:

<!-- run: laptop -->
```bash
ssh -N -L 3000:localhost:3000 obs           # leave it running; Ctrl-C to close
```

**Question 0.2** - `ssh app` works although app-vm has no public address. Trace the path of the
connection. What happens to it if obs-vm is down?

**Question 0.3** - The security group allows port 4317 from `--remote-group sre-app`, not from
`10.0.0.12/32`. What is the advantage when you add a second app VM?

**Back to the course:** [Module 00 - What you build](00-overview.md). The base setup of the two VMs is in the git history (commit 7325f31, `docs/01-base-server-setup.md`).
