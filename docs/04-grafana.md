# Module 04 - Grafana

**Time:** about 30 minutes
**You will:** install Grafana from its signed apt repository, configure it with a systemd drop-in
and **provisioning** files (configuration as code, not clicks), set the admin password without it
ever appearing on a command line, and connect it to Prometheus.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Choose the port

<!-- run: machine -->
```bash
choose_port GRAFANA_PORT 3000
```

## 2. Install the package

Add Grafana's apt repository with its **signing key**, then install a fixed version and hold it,
so `apt upgrade` does not change it under you:

<!-- run: machine -->
```bash
sudo install -d -m 755 /etc/apt/keyrings
curl -fsSL https://apt.grafana.com/gpg.key | sudo gpg --batch --yes --dearmor -o /etc/apt/keyrings/grafana.gpg
echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" \
  | sudo tee /etc/apt/sources.list.d/grafana.list
sudo apt-get update
apt-cache madison grafana | sed -n 1,3p
sudo apt-get install -y "grafana=${GRAFANA_VERSION}"
sudo apt-mark hold grafana
```

The package created the user `grafana`, the unit `grafana-server.service`, the config
`/etc/grafana/grafana.ini` and the data directory `/var/lib/grafana`. It did **not** start Grafana:
at the first start, Grafana creates its database and the admin user. Set everything up before that.

## 3. The admin password

Choose the password for the Grafana user `admin` (and keep it in your password manager).
`read -s` does not show it, and `printf` is a shell built-in: the password never shows up in the
process list or your shell history.

<!-- run: skip-test (the test harness sets GF_ADMIN_PW) -->
```bash
read -rsp 'New Grafana admin password: ' GF_ADMIN_PW; echo
export GF_ADMIN_PW
```

<!-- run: machine -->
```bash
printf '%s' "$GF_ADMIN_PW" | sudo install -m 640 -o root -g grafana /dev/stdin /etc/grafana/admin-password
sudo ls -l /etc/grafana/admin-password
```

## 4. Settings: a systemd drop-in

`grafana.ini` belongs to the package. Instead of editing it, add your settings in a **drop-in**:
a small file that systemd adds to the package's unit. Grafana reads every `GF_<SECTION>_<KEY>`
variable as a `grafana.ini` setting.

<!-- run: machine -->
```bash
cat configs/grafana/sre-lab.conf
sudo install -d -m 755 /etc/systemd/system/grafana-server.service.d
render configs/grafana/sre-lab.conf | sudo install -m 644 /dev/stdin /etc/systemd/system/grafana-server.service.d/sre-lab.conf
sudo systemctl daemon-reload
systemctl cat grafana-server | grep -E '^# /|^Environment=GF_'
```

`systemctl cat` shows the package's unit, then your drop-in: that is what systemd runs.

## 5. Provisioning: the data source as code

Provisioning files in `/etc/grafana/provisioning/` create data sources and dashboards at every
start. Ten Grafana servers with the same files are configured the same way, and nobody can change
them by clicking in the UI.

<!-- run: machine -->
```bash
render configs/grafana/datasource-prometheus.yaml \
  | sudo install -m 640 -o root -g grafana /dev/stdin /etc/grafana/provisioning/datasources/prometheus.yaml
sudo install -m 640 -o root -g grafana configs/grafana/dashboards.yaml /etc/grafana/provisioning/dashboards/sre-lab.yaml
sudo install -d -m 755 /var/lib/grafana/dashboards/sre-lab
sudo cat /etc/grafana/provisioning/datasources/prometheus.yaml
```

The dashboard folder is empty for now: Module 08 puts the PetClinic dashboard there.

## 6. Start it

<!-- run: machine -->
```bash
systemctl is-active -q grafana-server || port_free "$GRAFANA_PORT" || { echo "port ${GRAFANA_PORT} is in use by $(port_owner "$GRAFANA_PORT")"; false; }
sudo systemctl enable --now grafana-server
wait_http "http://localhost:${GRAFANA_PORT}/api/health"
systemctl status grafana-server --no-pager --lines=0
echo ""
echo "Grafana is running: http://localhost:${GRAFANA_PORT}  (user admin)"
```

## 7. Check it like an operator

<!-- run: machine -->
```bash
curl -s "http://localhost:${GRAFANA_PORT}/api/health" | jq .
sudo ss -ltnp "sport = :${GRAFANA_PORT}"                     # 127.0.0.1 only
# Without a login: 401
curl -s -o /dev/null -w 'no login: HTTP %{http_code}\n' "http://localhost:${GRAFANA_PORT}/api/datasources"
# As admin (the helper reads the password from a file descriptor, not the command line)
grafana_curl /api/datasources | jq -r '.[] | "\(.uid)  \(.type)  \(.url)"'
grafana_curl /api/datasources/uid/lab-prometheus/health | jq -r '.status + ": " + .message'
sudo journalctl -u grafana-server --no-pager -n 3 | cut -c1-200
```

The Prometheus data source answers `OK`. Open **http://localhost:3000** (your `GRAFANA_PORT`) and
sign in as `admin`:

- *Connections > Data sources*: **Prometheus (SRE lab)**, with a note that it is provisioned.
- *Explore*: choose that data source and run `up`, then `rate(prometheus_http_requests_total[5m])`.
- *Dashboards > New*: build a panel that shows `prometheus_tsdb_head_series`. Save it in a new
  folder. (Dashboards you click together live in Grafana's database; Module 08 provisions one from
  a file.)

**Question 4.1** - You changed the admin password in the UI next week, then deleted
`/var/lib/grafana/grafana.db` by mistake. What happens at the next start? What is in the
database that provisioning cannot bring back?

## 8. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-04-grafana.sh
```

**Next:** [Module 05 - OpenSearch](05-opensearch.md)
