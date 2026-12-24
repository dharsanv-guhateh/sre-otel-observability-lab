# Module 01 - Base server setup

**Time:** about 45 minutes
**You will:** prepare both VMs the way an operations team prepares any new server: names and
addresses, updates, time, swap, the host firewall, and a small certificate authority (CA) that
every TLS connection in this lab will use.

Run each block on the VM named above it. `ssh obs` and `ssh app` from Module 00 take you there.

## 1. The lab variables

Every module uses the two private addresses from Module 00. Put them in a file once, **on both VMs**:

<!-- run: skip-test (the test harness writes this file with the test addresses) -->
```bash
cat > ~/sre-lab.env <<'EOF'
# SRE lab: private addresses of the two VMs (from 'openstack server list')
OBS_IP=10.0.0.11
APP_IP=10.0.0.12
EOF
```

Edit the two addresses, then load the file. Every module starts with this line:

<!-- run: both -->
```bash
source ~/sre-lab.env && echo "obs-vm=$OBS_IP app-vm=$APP_IP"
```

## 2. Host names

Servers find each other by name, not by address: certificates, configs and logs all use the names.

<!-- run: obs-vm -->
```bash
sudo hostnamectl set-hostname obs-vm
```

<!-- run: app-vm -->
```bash
sudo hostnamectl set-hostname app-vm
```

Then, **on both VMs**:

<!-- run: both -->
```bash
echo "$OBS_IP obs-vm" | sudo tee -a /etc/hosts
echo "$APP_IP app-vm" | sudo tee -a /etc/hosts
getent hosts obs-vm app-vm
```

On OpenStack, **cloud-init** may rewrite `/etc/hosts` at every boot. If your entries disappear after
a reboot, check `grep manage_etc_hosts /etc/cloud/cloud.cfg` and add the two lines to
`/etc/cloud/templates/hosts.debian.tmpl` instead.

**Question 1.1** - Why not just use the IP addresses everywhere? Think of certificates, and of
re-creating a VM.

## 3. Updates and base packages

**On both VMs:**

<!-- run: both -->
```bash
sudo apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get -y full-upgrade
sudo apt-get install -y curl jq git openssl ca-certificates gnupg ufw
```

If a new kernel was installed, reboot now (it takes a minute; then `ssh` in again):

<!-- run: skip-test (no reboots in the test containers) -->
```bash
[ -f /var/run/reboot-required ] && sudo reboot
```

Ubuntu installs **security updates automatically** (`unattended-upgrades`). That is good for the OS,
but you do not want OpenSearch or Grafana to be upgraded by surprise. Every module therefore *holds*
its package after installing it (`apt-mark hold`), and you upgrade them on purpose (Module 11).

<!-- run: both -->
```bash
systemctl is-enabled unattended-upgrades 2>/dev/null || echo "unattended-upgrades not installed"
```

## 4. Time

Logs, traces and metrics from two machines are only comparable if both clocks are right. TLS
certificates also fail if the clock is wrong. Use UTC on servers, so timestamps never jump at
daylight-saving changes.

<!-- run: both -->
```bash
sudo timedatectl set-timezone UTC
timedatectl
```

Check: `Time zone: UTC` and `System clock synchronized: yes`. If the clock is not synchronized,
check `systemctl status systemd-timesyncd` (or `chrony`, if your image uses it).

## 5. Swap

OpenSearch and the JVM apps are much slower when their memory is swapped out. Cloud images usually
have no swap. Check:

<!-- run: both -->
```bash
swapon --show
free -h
```

No output from `swapon --show` = no swap, good. If there is swap, turn it off now and for good:

<!-- run: skip-test (the test containers share the laptop's swap) -->
```bash
sudo swapoff -a
sudo sed -i.bak '/\sswap\s/s/^/#/' /etc/fstab
```

## 6. The host firewall (ufw)

The security group protects the VM from outside. **ufw** protects it from inside the network
(another VM in the project, a mistake in a security group). Default: block everything incoming,
then allow only what each module needs.

**On both VMs.** Allow SSH *before* you enable the firewall, or you lock yourself out:

<!-- run: both -->
```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow OpenSSH
sudo ufw --force enable
sudo ufw status verbose
```

Later modules add one rule each, for example `sudo ufw allow from <app-vm> to any port 4317`.

**Question 1.2** - `ufw allow OpenSSH` uses an *application profile*. Find what it allows with
`sudo ufw app info OpenSSH`.

## 7. The lab repository

Configuration templates and the check scripts are in this repository. **On both VMs:**

<!-- run: skip-test (the test harness copies the repository into the VMs) -->
```bash
git clone -b sre-otel-production-linux https://github.com/dharsanv-guhateh/sre-otel-observability-lab.git ~/sre-otel-observability-lab
```

<!-- run: both -->
```bash
ls ~/sre-otel-observability-lab/configs ~/sre-otel-observability-lab/verify
```

## 8. The lab certificate authority (on obs-vm)

Every TLS connection in this lab (OpenSearch, the Collector gateway, nginx) uses a certificate
signed by **your own CA**. Production teams use an internal PKI or HashiCorp Vault for this; the
idea is the same: one CA that every server trusts, and a certificate per service.

The CA's private key is the most sensitive file in the lab: whoever has it can create certificates
that every server trusts. It stays in `/root`, readable by root only.

<!-- run: obs-vm -->
```bash
sudo install -d -m 700 /root/sre-lab-ca
sudo openssl genrsa -out /root/sre-lab-ca/ca.key 4096
sudo chmod 600 /root/sre-lab-ca/ca.key
sudo openssl req -x509 -new -key /root/sre-lab-ca/ca.key -sha256 -days 3650 \
  -subj "/O=Training/OU=SRE Lab/CN=SRE Lab Root CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -out /root/sre-lab-ca/ca.crt
openssl x509 -in <(sudo cat /root/sre-lab-ca/ca.crt) -noout -subject -enddate
```

Add the CA certificate (never the key) to obs-vm's **trusted certificates**. Then `curl`, Grafana and
other tools on obs-vm trust your certificates without extra options:

<!-- run: obs-vm -->
```bash
sudo install -m 644 /root/sre-lab-ca/ca.crt /usr/local/share/ca-certificates/sre-lab-ca.crt
sudo update-ca-certificates
```

app-vm needs the CA certificate too (Module 08 connects it to the gateway with TLS). Copy it through
your laptop:

<!-- run: skip-test (the test harness copies the file between the VMs) -->
```bash
# on your laptop
scp obs:/usr/local/share/ca-certificates/sre-lab-ca.crt /tmp/sre-lab-ca.crt
scp /tmp/sre-lab-ca.crt app:/tmp/sre-lab-ca.crt
```

<!-- run: app-vm -->
```bash
sudo install -m 644 /tmp/sre-lab-ca.crt /usr/local/share/ca-certificates/sre-lab-ca.crt
sudo update-ca-certificates
```

**Question 1.3** - The CA certificate is valid for 10 years, but the server certificates you create
in the next modules only for about 2 years. Why the difference? What has to happen before a server
certificate expires?

## 9. Check your work

**On each VM:**

<!-- run: both -->
```bash
~/sre-otel-observability-lab/verify/verify-01-base.sh
```

Every line must be `[ OK ]`. A `[FAIL]` line says what to fix.

**Next:** [Module 02 - The application: Spring PetClinic](02-petclinic-app.md)
