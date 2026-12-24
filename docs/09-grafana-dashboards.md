# Module 09 - Dashboards in Grafana

**Time:** about 60 minutes, mostly in the browser
**You will:** build a **RED** dashboard for the shop in Grafana: **R**ate (requests per second),
**E**rrors (% of requests that fail) and **D**uration (how slow the slowest 5% are), per service,
with a service selector, a logs panel and a link to the traces. Then you compare it with the lab's
version, which is installed from a file.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
lab_urls
```

## 1. The metrics behind it

The demo's Collector turns every span into metrics (the `span_metrics` connector, Module 08):

| Metric | What | Labels you use |
|---|---|---|
| `traces_span_metrics_calls_total` | Counter: number of spans | `service_name`, `span_name`, `span_kind`, `status_code` |
| `traces_span_metrics_duration_milliseconds_bucket` | Histogram: span durations | the same, plus `le` |

Count only **server** spans (`span_kind="SPAN_KIND_SERVER"`): one per request a service *receives*.
Client spans are the same calls seen from the caller, and would count each request twice.

Try the three queries in **Grafana > Explore** (data source *Prometheus (SRE lab)*) before you build
the panels. The same queries through the API:

<!-- run: machine -->
```bash
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- Rate: requests per second, per service"
q 'sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}[5m]))'
echo "--- Errors: % of requests that fail, per service (empty = no errors right now)"
q '100 * sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR"}[5m])) / sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}[5m]))'
echo "--- Duration: 95th percentile in ms, per service"
q 'histogram_quantile(0.95, sum by (le, service_name) (rate(traces_span_metrics_duration_milliseconds_bucket{span_kind="SPAN_KIND_SERVER"}[5m])))'
```

## 2. Build the dashboard (in the browser)

Open Grafana (`lab_urls`), sign in as `admin`, then **Dashboards > New > New dashboard**.

**a) A service selector.** *Settings (gear) > Variables > Add variable*:

- Type *Query*, name `service`, label `Service`, data source *Prometheus (SRE lab)*
- Query type *Label values*, label `service_name`, metric `traces_span_metrics_calls_total`
- *Multi-value* on, *Include All option* on, custom all value `.*`

Back to the dashboard: a *Service* drop-down at the top.

**b) Rate panel.** *Add > Visualization*, data source *Prometheus (SRE lab)*, switch the query
editor to *Code* and enter:

```promql
sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER", service_name=~"$service"}[$__rate_interval]))
```

*Legend*: `{{service_name}}`. *Standard options > Unit*: `requests/sec (rps)`. Title:
`Rate: requests per second`. **Back to dashboard**.

**c) Errors panel.** Same steps, unit `Percent (0-100)`:

```promql
100 * sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR", service_name=~"$service"}[$__rate_interval]))
    / sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER", service_name=~"$service"}[$__rate_interval]))
```

**d) Duration panel.** Unit `milliseconds (ms)`:

```promql
histogram_quantile(0.95, sum by (le, service_name) (rate(traces_span_metrics_duration_milliseconds_bucket{span_kind="SPAN_KIND_SERVER", service_name=~"$service"}[$__rate_interval])))
```

**e) Logs panel.** Visualization *Logs*, data source *OpenSearch logs (SRE lab)*, query type
*Logs*, query `severity.number:>=17` (errors and worse).

**f) A link to the traces.** *Settings > Links > New link*: title `Traces in Jaeger`, URL
`http://localhost:16686/search?service=${service}` (your `JAEGER_UI_PORT`), *Open in new tab*.

**g) Save** the dashboard (folder: *Dashboards*, a new folder `My dashboards`). Choose a service,
change the time range to *Last 15 minutes*, set auto-refresh to *30s*.

**Question 9.1** - Why `rate(...[$__rate_interval])` and not the counter itself? What does the
raw `traces_span_metrics_calls_total` show when a service restarts?

**Question 9.2** - Why the **95th percentile** and not the average? Think of 100 requests: 94
take 50 ms, 6 take 5 seconds. What is the average, and what do 6 of your users feel?

## 3. Dashboards as code: the lab's version

A dashboard you clicked together lives in Grafana's database. In production, important dashboards
are **files** in git, installed by provisioning (Module 04): reviewed, versioned, the same on every
Grafana. The lab's version of this dashboard is `configs/grafana/shop-red.json`:

<!-- run: machine -->
```bash
render configs/grafana/shop-red.json | sudo install -m 644 /dev/stdin /var/lib/grafana/dashboards/sre-lab/shop-red.json
sleep 35   # Grafana looks for new dashboard files every 30 s
grafana_curl '/api/search?type=dash-db' | jq -r '.[] | "\(.folderTitle // "General") / \(.title)  ->  http://localhost:'"${GRAFANA_PORT}"'\(.url)"'
```

Open **SRE lab / Shop - RED per service** and compare it with yours. Try to save a change to it:
Grafana refuses, because the file is the source. To change it: edit the JSON, install it again.

To get a dashboard's JSON out of Grafana: *Share > Export > Save to file* (or the API:
`grafana_curl /api/dashboards/uid/<uid>`).

## 4. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-09-dashboards.sh
```

**Next:** [Module 10 - Alerts, and a real incident](10-alerts-and-incidents.md)
