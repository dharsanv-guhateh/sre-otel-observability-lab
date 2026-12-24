# Module 03 - OpenSearch with TLS and users

**Time:** about 60 minutes
**You will:** install OpenSearch from its official apt repository, replace the package's demo
security setup with your own certificates and users, size it for the VM, run it as a systemd
service, and check it like an operator.

Everything in this module runs **on obs-vm** (`ssh obs`). Start with:

<!-- run: obs-vm -->
```bash
source ~/sre-lab.env
cd ~/sre-otel-observability-lab
```

OpenSearch stores the **logs** (Module 07) and, in production, Jaeger's **traces** too (Module 06).

## 1. Kernel settings

OpenSearch memory-maps its index files and needs more map areas than Linux allows by default.
A setting in `/etc/sysctl.d/` survives reboots:

<!-- run: obs-vm -->
```bash
cat configs/opensearch/60-opensearch.conf
sudo install -m 644 configs/opensearch/60-opensearch.conf /etc/sysctl.d/60-opensearch.conf
```

<!-- run: skip-test (the test containers cannot change kernel settings; the laptop already has them) -->
```bash
sudo sysctl -p /etc/sysctl.d/60-opensearch.conf
```

<!-- run: obs-vm -->
```bash
sysctl vm.max_map_count
```

## 2. Install the package

Add the OpenSearch apt repository with its **signing key**: apt then refuses packages that were not
signed by OpenSearch.

<!-- run: obs-vm -->
```bash
curl -fsSL https://artifacts.opensearch.org/publickeys/opensearch.pgp \
  | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/opensearch-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/opensearch-keyring.gpg] https://artifacts.opensearch.org/releases/bundle/opensearch/2.x/apt stable main" \
  | sudo tee /etc/apt/sources.list.d/opensearch-2.x.list
sudo apt-get update
apt-cache madison opensearch | sed -n 1,5p
```

Install a **fixed version**, so every server (and every student) runs the same one. The package
insists on setting up its *demo* security (demo certificates, demo users) and refuses to install
without an initial admin password. Give it a random throw-away password: you replace the whole demo
setup in the next steps.

<!-- run: obs-vm -->
```bash
sudo env OPENSEARCH_INITIAL_ADMIN_PASSWORD="$(openssl rand -base64 18)Aa1!" \
  apt-get install -y opensearch=2.19.9
sudo apt-mark hold opensearch
```

Look at what the package installed. It is **not started** yet, and it must not be, until the demo
setup is gone:

<!-- run: obs-vm -->
```bash
systemctl is-enabled opensearch || true
sudo ls -l /etc/opensearch/
sudo grep -E '^[a-z]+:$' /etc/opensearch/opensearch-security/internal_users.yml
```

You see `esnode.pem`, `kirk.pem`, `root-ca.pem`: demo certificates whose private keys are published
on the internet. And eight demo users. **Never start a production cluster like this.**

**Question 2.1** - The demo config sets `plugins.security.allow_unsafe_democertificates: true`.
Find it in `/etc/opensearch/opensearch.yml`. What would an attacker on the network be able to do?

## 3. Certificates from your CA

OpenSearch needs two certificates, both signed by the lab CA from Module 01:

| Certificate | Subject | Used for |
|---|---|---|
| `node.pem` | `CN=obs-vm` | The node itself: HTTPS on 9200 and node-to-node TLS on 9300 |
| `admin.pem` | `CN=sre-lab-admin` | A client certificate that may change the security config (`securityadmin.sh`) |

The node certificate lists every name clients use to reach it (**subjectAltName**): `obs-vm`,
`localhost` and the two addresses. A client that connects with any other name rejects it.

<!-- run: obs-vm -->
```bash
C=/etc/opensearch/certs            # /etc/opensearch is readable by the opensearch group only: every command uses sudo
sudo install -d -m 750 -o root -g opensearch "$C"

# Node: key + certificate request + certificate signed by the lab CA
sudo openssl req -new -newkey rsa:2048 -nodes -keyout "$C/node-key.pem" \
  -subj "/O=Training/OU=SRE Lab/CN=obs-vm" -out "$C/node.csr"
cat <<EOF | sudo tee "$C/node.ext"
basicConstraints = CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = DNS:obs-vm, DNS:localhost, IP:127.0.0.1, IP:${OBS_IP}
EOF
sudo openssl x509 -req -in "$C/node.csr" -CA /root/sre-lab-ca/ca.crt -CAkey /root/sre-lab-ca/ca.key \
  -CAcreateserial -days 825 -sha256 -extfile "$C/node.ext" -out "$C/node.pem"

# Admin client certificate
sudo openssl req -new -newkey rsa:2048 -nodes -keyout "$C/admin-key.pem" \
  -subj "/O=Training/OU=SRE Lab/CN=sre-lab-admin" -out "$C/admin.csr"
printf 'basicConstraints = CA:FALSE\nkeyUsage = critical, digitalSignature\nextendedKeyUsage = clientAuth\n' \
  | sudo tee "$C/admin.ext"
sudo openssl x509 -req -in "$C/admin.csr" -CA /root/sre-lab-ca/ca.crt -CAkey /root/sre-lab-ca/ca.key \
  -CAcreateserial -days 825 -sha256 -extfile "$C/admin.ext" -out "$C/admin.pem"

# The CA certificate, so OpenSearch can check client certificates
sudo cp /root/sre-lab-ca/ca.crt "$C/ca.pem"

sudo rm -f "$C/node.csr" "$C/admin.csr" "$C/node.ext" "$C/admin.ext"
sudo chown root:opensearch "$C/node.pem" "$C/node-key.pem" "$C/ca.pem"
sudo chmod 640 "$C/node.pem" "$C/node-key.pem" "$C/ca.pem"
sudo chown root:root "$C/admin.pem" "$C/admin-key.pem"
sudo chmod 600 "$C/admin.pem" "$C/admin-key.pem"
sudo ls -l "$C"
```

Check the node certificate:

<!-- run: obs-vm -->
```bash
sudo openssl x509 -in /etc/opensearch/certs/node.pem -noout -subject -issuer -enddate -ext subjectAltName -nameopt RFC2253
sudo openssl verify -CAfile /etc/opensearch/certs/ca.pem /etc/opensearch/certs/node.pem /etc/opensearch/certs/admin.pem
```

The subject printed with `-nameopt RFC2253` (`CN=obs-vm,OU=SRE Lab,O=Training`) is exactly what
`opensearch.yml` must contain in `plugins.security.nodes_dn`. A difference of one space, and the
node refuses to start.

**Question 2.2** - The node key is readable by the group `opensearch` (mode 640), the admin key by
root only (mode 600). Why do they need different permissions?

## 4. Remove the demo setup and install your configuration

<!-- run: obs-vm -->
```bash
sudo rm -f /etc/opensearch/esnode.pem /etc/opensearch/esnode-key.pem \
           /etc/opensearch/kirk.pem /etc/opensearch/kirk-key.pem /etc/opensearch/root-ca.pem

sudo cp /etc/opensearch/opensearch.yml /etc/opensearch/opensearch.yml.package-demo
sudo install -m 640 -o root -g opensearch configs/opensearch/opensearch.yml /etc/opensearch/opensearch.yml
sudo install -m 644 configs/opensearch/heap.options /etc/opensearch/jvm.options.d/heap.options
```

Read `/etc/opensearch/opensearch.yml` now: every setting has a comment. Compare it with the demo
version with `sudo diff /etc/opensearch/opensearch.yml.package-demo /etc/opensearch/opensearch.yml`.

**Question 2.3** - `heap.options` sets 2 GB on an 8 GB VM. Where does the rest of the memory go?
(Hint: OpenSearch reads its index files through the Linux page cache.)

## 5. The admin user

Choose the admin password and keep it in your password manager. It needs at least 8 characters,
with upper and lower case, a digit and a special character.

<!-- run: skip-test (the test harness sets OS_ADMIN_PW) -->
```bash
read -rsp 'New OpenSearch admin password: ' OS_ADMIN_PW; echo
export OS_ADMIN_PW
```

OpenSearch stores only a **bcrypt hash** of the password, never the password itself. `hash.sh`
makes the hash; `-env` reads the password from a variable, so it never appears in the process
list or in your shell history:

<!-- run: obs-vm -->
```bash
ADMIN_HASH="$(OPENSEARCH_JAVA_HOME=/usr/share/opensearch/jdk \
  /usr/share/opensearch/plugins/opensearch-security/tools/hash.sh -env OS_ADMIN_PW | tail -n 1)"
echo "$ADMIN_HASH"

sudo cp /etc/opensearch/opensearch-security/internal_users.yml /etc/opensearch/opensearch-security/internal_users.yml.package-demo
sed "s|ADMIN_PASSWORD_HASH|${ADMIN_HASH}|" configs/opensearch/internal_users.yml \
  | sudo install -m 640 -o root -g opensearch /dev/stdin /etc/opensearch/opensearch-security/internal_users.yml
sudo grep -E '^[a-z_]+:$' /etc/opensearch/opensearch-security/internal_users.yml
```

Only `_meta` and `admin` are left.

## 6. Start it as a systemd service

The package also installed a separate **Performance Analyzer** agent: a second JVM you do not need
in this lab. Turn it off, then start OpenSearch and make it start at boot:

<!-- run: obs-vm -->
```bash
sudo systemctl disable --now opensearch-performance-analyzer
sudo systemctl daemon-reload
sudo systemctl enable --now opensearch
systemctl status opensearch --no-pager --lines=0
```

Starting takes 20 to 60 seconds. At the very first start, the security plugin also builds its
index from the files in `/etc/opensearch/opensearch-security/`: until then OpenSearch answers
`503 Security not initialized`. Wait for `401`, which means "running, and asking for a login":

<!-- run: obs-vm -->
```bash
until [ "$(curl -s -o /dev/null -w '%{http_code}' https://obs-vm:9200)" = 401 ]; do sleep 5; echo "waiting for OpenSearch..."; done
sudo journalctl -u opensearch --no-pager -n 5
sudo tail -n 5 /var/log/opensearch/sre-lab.log
```

If it does not start, the reason is in `/var/log/opensearch/sre-lab.log` (the file is named after
`cluster.name`). The most common one: a certificate DN in `opensearch.yml` that does not match the
certificate.

## 7. Check it like an operator

The CA is in obs-vm's trust store (Module 01), so `curl` checks the certificate without extra options.

<!-- run: obs-vm -->
```bash
# Without a login: 401 Unauthorized
curl -s -o /dev/null -w 'no login: HTTP %{http_code}\n' https://obs-vm:9200

# Plain HTTP is refused: there is no unencrypted port
curl -s -m 5 -o /dev/null -w 'plain http: HTTP %{http_code}\n' http://obs-vm:9200 || true

# With the admin user
curl -s -u "admin:${OS_ADMIN_PW}" https://obs-vm:9200
curl -s -u "admin:${OS_ADMIN_PW}" 'https://obs-vm:9200/_cluster/health?pretty'

# Who am I, and which users exist
curl -s -u "admin:${OS_ADMIN_PW}" https://obs-vm:9200/_plugins/_security/authinfo | jq '{user_name, roles}'
curl -s -u "admin:${OS_ADMIN_PW}" https://obs-vm:9200/_plugins/_security/api/internalusers | jq 'keys'

# The certificate the server presents
openssl s_client -connect obs-vm:9200 -servername obs-vm </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -enddate
```

Cluster health is **yellow**, and that is expected here: some indices (for example the security
audit log) want one **replica**, a copy on another node, and a single node has nowhere to put it.
On a 3-node production cluster it would be green.

**Question 2.4** - You typed the password on the `curl` command line. Where could it be seen? How
could you avoid that? (Hint: `curl --netrc-file`, or `-u admin` without the password.)

## 8. The admin certificate: changing the security configuration

The files in `/etc/opensearch/opensearch-security/` were read **once**, at the first start, into a
security index. Changing a file now changes nothing until you load it with `securityadmin.sh`,
signed in with the **admin certificate** (not a password):

<!-- run: obs-vm -->
```bash
sudo OPENSEARCH_JAVA_HOME=/usr/share/opensearch/jdk \
  /usr/share/opensearch/plugins/opensearch-security/tools/securityadmin.sh \
  -cd /etc/opensearch/opensearch-security -icl -h obs-vm \
  -cacert /etc/opensearch/certs/ca.pem \
  -cert /etc/opensearch/certs/admin.pem -key /etc/opensearch/certs/admin-key.pem
```

It ends with `Done with success`. Day to day, you add users and roles with the REST API instead
(`/_plugins/_security/api/...`): Modules 06 and 07 create the users for Jaeger and the Collector
that way.

## 9. Data on its own disk (production practice)

In production, `/var/lib/opensearch` sits on its own OpenStack **volume**: it can grow without
touching the OS disk, and survives if the VM is re-created. Optional in this lab:

<!-- run: skip-test (needs an attached OpenStack volume) -->
```bash
# on your laptop
openstack volume create --size 50 obs-vm-data
openstack server add volume obs-vm obs-vm-data      # appears as /dev/vdb on obs-vm

# on obs-vm
lsblk                                               # find the new empty disk, e.g. vdb
sudo systemctl stop opensearch
sudo mkfs.ext4 -L osdata /dev/vdb
sudo mkdir -p /mnt/osdata && sudo mount /dev/vdb /mnt/osdata
sudo rsync -a /var/lib/opensearch/ /mnt/osdata/ && sudo umount /mnt/osdata
echo 'LABEL=osdata /var/lib/opensearch ext4 defaults,noatime 0 2' | sudo tee -a /etc/fstab
sudo mount -a && sudo chown opensearch:opensearch /var/lib/opensearch
sudo systemctl start opensearch
df -h /var/lib/opensearch
```

## 10. The firewall

OpenSearch listens on obs-vm's private address too, but ufw (Module 01) blocks port 9200 from
other machines. Check it **from app-vm**: the connection must time out.

<!-- run: app-vm -->
```bash
curl -s -m 5 -o /dev/null -w '%{http_code}\n' https://obs-vm:9200 || echo "blocked (as it should be)"
```

**Question 2.5** - Grafana, Jaeger and the Collector gateway will all run on obs-vm and connect to
`https://obs-vm:9200`. Why does the firewall not block them?

## 11. Check your work

<!-- run: obs-vm -->
```bash
~/sre-otel-observability-lab/verify/verify-03-opensearch.sh
```

It asks for the admin password (or reads `OS_ADMIN_PW`). Every line must be `[ OK ]`.

**Next:** Module 04 - Prometheus and Alertmanager (coming next)
