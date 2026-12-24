# Module 05 - OpenSearch with TLS and users

**Time:** about 60 minutes
**You will:** install OpenSearch from its signed apt repository, replace the package's demo
security with your own certificate authority, certificates and users, size it for a laptop, run it
as a systemd service, check it like an operator, and give Grafana a read-only user.

OpenSearch stores the **logs**: from Module 08 on, every log line of PetClinic arrives here through
the OpenTelemetry Collector, with the trace ID of the request that wrote it.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Choose the ports

OpenSearch uses two: **HTTP** (the REST API, for clients) and **transport** (node to node; a single
node still opens it).

<!-- run: machine -->
```bash
choose_port OS_PORT 9200
choose_port OS_TRANSPORT_PORT 9300
```

## 2. Kernel setting

OpenSearch memory-maps its index files and needs more map areas than Linux allows by default.
A file in `/etc/sysctl.d/` keeps the setting after a reboot:

<!-- run: machine -->
```bash
cat configs/opensearch/60-opensearch.conf
sudo install -m 644 configs/opensearch/60-opensearch.conf /etc/sysctl.d/60-opensearch.conf
```

<!-- run: skip-test (the test container cannot change kernel settings; the host already has them) -->
```bash
sudo sysctl -p /etc/sysctl.d/60-opensearch.conf
```

<!-- run: machine -->
```bash
sysctl vm.max_map_count
```

## 3. Install the package

<!-- run: machine -->
```bash
curl -fsSL https://artifacts.opensearch.org/publickeys/opensearch.pgp \
  | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/opensearch-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/opensearch-keyring.gpg] https://artifacts.opensearch.org/releases/bundle/opensearch/2.x/apt stable main" \
  | sudo tee /etc/apt/sources.list.d/opensearch-2.x.list
sudo apt-get update
apt-cache madison opensearch | sed -n 1,5p
```

Install the **fixed version** from `versions.env`. The package insists on setting up its *demo*
security (demo certificates, demo users) and refuses to install without an initial admin password.
Give it a random throw-away password: you replace the whole demo setup in the next steps.

<!-- run: machine -->
```bash
sudo env OPENSEARCH_INITIAL_ADMIN_PASSWORD="$(openssl rand -base64 18)Aa1!" \
  apt-get install -y "opensearch=${OPENSEARCH_VERSION}"
sudo apt-mark hold opensearch
```

Look at what the package installed. It is **not started** yet, and it must not be, until the demo
setup is gone:

<!-- run: machine -->
```bash
systemctl is-enabled opensearch || true
sudo ls -l /etc/opensearch/
sudo grep -E '^[a-z]+:$' /etc/opensearch/opensearch-security/internal_users.yml
```

You see `esnode.pem`, `kirk.pem`, `root-ca.pem`: demo certificates whose private keys are published
on the internet. And eight demo users. **Never start a production cluster like this.**

**Question 5.1** - The demo config sets `plugins.security.allow_unsafe_democertificates: true`.
Find it in `/etc/opensearch/opensearch.yml`. What could an attacker on the network do?

## 4. Your own certificate authority

Production teams get certificates from an internal PKI or HashiCorp Vault. The idea is the same in
this lab: **one CA** that the machine trusts, and a certificate per service, signed by it.

The CA's private key is the most sensitive file of the lab: whoever has it can make certificates
that this machine trusts. It stays in `/root`, readable by root only.

<!-- run: machine -->
```bash
if sudo test -f /root/sre-lab-ca/ca.key; then
  echo "The lab CA exists already: keeping it"
else
  sudo install -d -m 700 /root/sre-lab-ca
  sudo openssl genrsa -out /root/sre-lab-ca/ca.key 4096
  sudo chmod 600 /root/sre-lab-ca/ca.key
  sudo openssl req -x509 -new -key /root/sre-lab-ca/ca.key -sha256 -days 3650 \
    -subj "/O=Training/OU=SRE Lab/CN=SRE Lab Root CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -out /root/sre-lab-ca/ca.crt
fi
sudo openssl x509 -in /root/sre-lab-ca/ca.crt -noout -subject -enddate
```

Add the CA certificate (never the key) to the machine's **trust store**. Then `curl`, Grafana and
the Collector trust your certificates without extra options:

<!-- run: machine -->
```bash
sudo install -m 644 /root/sre-lab-ca/ca.crt /usr/local/share/ca-certificates/sre-lab-ca.crt
sudo update-ca-certificates
```

## 5. Certificates for OpenSearch

OpenSearch needs two certificates, both signed by the lab CA:

| Certificate | Subject | Used for |
|---|---|---|
| `node.pem` | `CN=sre-lab-node` | The node itself: HTTPS for clients, TLS on the transport port |
| `admin.pem` | `CN=sre-lab-admin` | A client certificate that may change the security config (`securityadmin.sh`) |

The node certificate lists every name clients use to reach it (**subjectAltName**): `localhost`,
`127.0.0.1` and the machine's name. A client that connects with any other name rejects it.

<!-- run: machine -->
```bash
C=/etc/opensearch/certs            # /etc/opensearch is readable by the opensearch group only: every command uses sudo
sudo install -d -m 750 -o root -g opensearch "$C"

# Node: key + certificate request + certificate signed by the lab CA
sudo openssl req -new -newkey rsa:2048 -nodes -keyout "$C/node-key.pem" \
  -subj "/O=Training/OU=SRE Lab/CN=sre-lab-node" -out "$C/node.csr"
cat <<EOF | sudo tee "$C/node.ext"
basicConstraints = CA:FALSE
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = DNS:localhost, IP:127.0.0.1, DNS:$(hostname)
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

<!-- run: machine -->
```bash
sudo openssl x509 -in /etc/opensearch/certs/node.pem -noout -subject -issuer -enddate -ext subjectAltName -nameopt RFC2253
sudo openssl verify -CAfile /etc/opensearch/certs/ca.pem /etc/opensearch/certs/node.pem /etc/opensearch/certs/admin.pem
```

The subject printed with `-nameopt RFC2253` (`CN=sre-lab-node,OU=SRE Lab,O=Training`) is exactly
what `opensearch.yml` must contain in `plugins.security.nodes_dn`. A difference of one space, and
the node refuses to start.

**Question 5.2** - The node key is readable by the group `opensearch` (mode 640), the admin key by
root only (mode 600). Why do they need different permissions?

## 6. Remove the demo setup and install your configuration

<!-- run: machine -->
```bash
sudo rm -f /etc/opensearch/esnode.pem /etc/opensearch/esnode-key.pem \
           /etc/opensearch/kirk.pem /etc/opensearch/kirk-key.pem /etc/opensearch/root-ca.pem

sudo test -f /etc/opensearch/opensearch.yml.package-demo \
  || sudo cp /etc/opensearch/opensearch.yml /etc/opensearch/opensearch.yml.package-demo
render configs/opensearch/opensearch.yml | sudo install -m 640 -o root -g opensearch /dev/stdin /etc/opensearch/opensearch.yml
sudo install -m 644 configs/opensearch/heap.options /etc/opensearch/jvm.options.d/heap.options
sudo grep -E '^(network.host|http.port|transport.port|node.name):' /etc/opensearch/opensearch.yml
```

Read `/etc/opensearch/opensearch.yml` now: every setting has a comment. Compare it with the demo
version: `sudo diff /etc/opensearch/opensearch.yml.package-demo /etc/opensearch/opensearch.yml`.

**Question 5.3** - `heap.options` gives OpenSearch 1 GB, although it would happily take half the
RAM. Where does the rest of the memory go on a server? (Hint: OpenSearch reads its index files
through the Linux page cache.)

## 7. The admin user

Choose the OpenSearch admin password and keep it in your password manager. It needs at least 8
characters, with upper and lower case, a digit and a special character.

<!-- run: skip-test (the test harness sets OS_ADMIN_PW) -->
```bash
read -rsp 'New OpenSearch admin password: ' OS_ADMIN_PW; echo
export OS_ADMIN_PW
```

OpenSearch stores only a **bcrypt hash** of the password, never the password itself. `hash.sh`
makes the hash; `-env` reads the password from a variable, so it never appears in the process
list or in your shell history:

<!-- run: machine -->
```bash
ADMIN_HASH="$(OPENSEARCH_JAVA_HOME=/usr/share/opensearch/jdk \
  /usr/share/opensearch/plugins/opensearch-security/tools/hash.sh -env OS_ADMIN_PW | tail -n 1)"
echo "$ADMIN_HASH"

sudo test -f /etc/opensearch/opensearch-security/internal_users.yml.package-demo \
  || sudo cp /etc/opensearch/opensearch-security/internal_users.yml /etc/opensearch/opensearch-security/internal_users.yml.package-demo
sed "s|ADMIN_PASSWORD_HASH|${ADMIN_HASH}|" configs/opensearch/internal_users.yml \
  | sudo install -m 640 -o root -g opensearch /dev/stdin /etc/opensearch/opensearch-security/internal_users.yml
sudo grep -E '^[a-z_]+:$' /etc/opensearch/opensearch-security/internal_users.yml
```

Only `_meta` and `admin` are left.

## 8. Start it as a systemd service

The package also installed a separate **Performance Analyzer** agent: a second JVM you do not need.
Turn it off, check the ports one last time, then start OpenSearch:

<!-- run: machine -->
```bash
sudo systemctl disable --now opensearch-performance-analyzer
systemctl is-active -q opensearch || for p in "$OS_PORT" "$OS_TRANSPORT_PORT"; do port_free "$p" || { echo "port $p is in use by $(port_owner "$p")"; false; }; done
sudo systemctl daemon-reload
sudo systemctl enable --now opensearch
systemctl status opensearch --no-pager --lines=0
```

Starting takes 20 to 60 seconds. At the very first start, the security plugin also builds its
index from the files in `/etc/opensearch/opensearch-security/`: until then OpenSearch answers
`503 Security not initialized`. Wait for `401`, which means "running, and asking for a login":

<!-- run: machine -->
```bash
until [ "$(curl -s -o /dev/null -w '%{http_code}' "https://localhost:${OS_PORT}")" = 401 ]; do sleep 5; echo "waiting for OpenSearch..."; done
echo "OpenSearch is running: https://localhost:${OS_PORT}"
sudo journalctl -u opensearch --no-pager -n 3 | cut -c1-200
sudo tail -n 3 /var/log/opensearch/sre-lab.log | cut -c1-200
```

If it does not start, the reason is in `/var/log/opensearch/sre-lab.log` (the file is named after
`cluster.name`). The most common one: a certificate DN in `opensearch.yml` that does not match the
certificate.

## 9. Check it like an operator

The CA is in the trust store, so `curl` checks the certificate without extra options. `os_curl`
(from `lab-env.sh`) signs in as admin without the password on the command line:

<!-- run: machine -->
```bash
# Without a login: 401 Unauthorized
curl -s -o /dev/null -w 'no login: HTTP %{http_code}\n' "https://localhost:${OS_PORT}"
# Plain HTTP is refused: there is no unencrypted port
curl -s -m 5 -o /dev/null -w 'plain http: HTTP %{http_code}\n' "http://localhost:${OS_PORT}" || true
# Listening on 127.0.0.1 only
sudo ss -ltnp "( sport = :${OS_PORT} or sport = :${OS_TRANSPORT_PORT} )"

# As admin
os_curl / | jq '{name, cluster_name, version: .version.number}'
os_curl '/_cluster/health?pretty'
os_curl /_plugins/_security/authinfo | jq '{user_name, roles}'
os_curl /_plugins/_security/api/internalusers | jq 'keys'

# The certificate the server presents
openssl s_client -connect "localhost:${OS_PORT}" -servername localhost </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -enddate
```

Cluster health is **yellow**, and that is expected: some indices (for example the security audit
log) want one **replica**, a copy on another node, and a single node has nowhere to put it.
On a 3-node production cluster it would be green.

**Question 5.4** - `curl -u admin:password` is shorter than `os_curl`. Where could that password be
seen by someone else on the machine?

## 10. The admin certificate: changing the security configuration

The files in `/etc/opensearch/opensearch-security/` were read **once**, at the first start, into a
security index. Changing a file now changes nothing until you load it with `securityadmin.sh`,
signed in with the **admin certificate** (not a password):

<!-- run: machine -->
```bash
sudo OPENSEARCH_JAVA_HOME=/usr/share/opensearch/jdk \
  /usr/share/opensearch/plugins/opensearch-security/tools/securityadmin.sh \
  -cd /etc/opensearch/opensearch-security -icl -h localhost -p "$OS_PORT" \
  -cacert /etc/opensearch/certs/ca.pem \
  -cert /etc/opensearch/certs/admin.pem -key /etc/opensearch/certs/admin-key.pem
```

It ends with `Done with success`. Day to day, you add users and roles with the **REST API** instead,
as in the next step.

**Careful:** `securityadmin.sh` replaces the *whole* security configuration with the files. Users
and roles made with the REST API (the next step, and Module 07) are **not** in the files: run it
again later, and they are gone. In production, keep every user and role in the files (in git), or
only ever use the API, never both.

## 11. A read-only user for Grafana

Grafana will show the logs. It gets its **own** user that can only *read* the log indices
(`ss4o_logs-*`, where the Collector writes them in Module 07), never the admin login. First the role
(what it may do), then the user, then the mapping (who has the role):

<!-- run: machine -->
```bash
cat configs/opensearch/role-logs-reader.json
os_curl /_plugins/_security/api/roles/sre_logs_reader -X PUT \
  -H 'Content-Type: application/json' --data-binary @configs/opensearch/role-logs-reader.json | jq -c .

# A random password: nobody types it, only Grafana's config file holds it
GRAFANA_OS_PW="$(openssl rand -base64 24 | tr -d '/+=')"
printf '{"password": "%s", "description": "SRE lab: Grafana, read-only logs"}' "$GRAFANA_OS_PW" \
  | os_curl /_plugins/_security/api/internalusers/grafana -X PUT \
      -H 'Content-Type: application/json' --data-binary @- | jq -c .
os_curl /_plugins/_security/api/rolesmapping/sre_logs_reader -X PUT \
  -H 'Content-Type: application/json' --data-binary '{"users": ["grafana"]}' | jq -c .

# Grafana's OpenSearch plugin, and the data source with that password (file mode 640, root:grafana)
sudo grafana cli --homepath /usr/share/grafana --pluginsDir /var/lib/grafana/plugins \
  plugins install grafana-opensearch-datasource
sudo chown -R grafana:grafana /var/lib/grafana/plugins/grafana-opensearch-datasource
DS="$(render configs/grafana/datasource-opensearch.yaml)"
printf '%s\n' "${DS//GRAFANA_OS_PASSWORD/$GRAFANA_OS_PW}" \
  | sudo install -m 640 -o root -g grafana /dev/stdin /etc/grafana/provisioning/datasources/opensearch.yaml
unset GRAFANA_OS_PW DS
sudo systemctl restart grafana-server
wait_http "http://localhost:${GRAFANA_PORT}/api/health"
grafana_curl /api/datasources | jq -r '.[] | "\(.uid)  \(.type)  \(.url)"'
```

Check that the new user can sign in, and what it may do: read, but not write.

<!-- run: machine -->
```bash
GPW="$(sudo sed -n 's/^ *basicAuthPassword: //p' /etc/grafana/provisioning/datasources/opensearch.yaml)"
gcurl() { curl -s --netrc-file <(printf 'machine localhost login grafana password %s\n' "$GPW") "$@"; }
gcurl "https://localhost:${OS_PORT}/_plugins/_security/authinfo" | jq -c '{user_name, roles}'
gcurl -o /dev/null -w 'grafana writes a document: HTTP %{http_code} (403 = refused, as it should be)\n' \
  -X POST "https://localhost:${OS_PORT}/ss4o_logs-test/_doc" -H 'Content-Type: application/json' -d '{"body":"test"}'
unset GPW
```

The data source has nothing to show yet: the Collector writes the first logs in Module 07.

## 12. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-05-opensearch.sh
```

It asks for the admin password (or reads `OS_ADMIN_PW`). Every line must be `[ OK ]`.

**Next:** [Module 06 - Jaeger](06-jaeger.md)
