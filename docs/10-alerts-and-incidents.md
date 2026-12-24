# Module 10 - Alerts, and a real incident

**Time:** about 60 minutes
**You will:** create an alert rule in Grafana (in the browser, then as code), break the shop on
purpose with a **feature flag**, watch the alert fire, find the cause with the dashboard, Jaeger and
the logs, fix it, and watch the alert resolve.

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. What deserves an alert?

An alert wakes someone up, so it must mean **users are hurt now**, not "a metric moved". A good
first alert for a shop: *payments fail*. In numbers:

> More than **5%** of the payment requests fail, for at least **1 minute**.

- 5%: one failed request out of thousands is noise; one in twenty is a real problem.
- 1 minute (`for`): a short spike does not page anyone.

## 2. Create the alert rule (in the browser)

Grafana: **Alerting > Alert rules > New alert rule**.

1. **Name**: `Payment error rate above 5% (mine)`.
2. **Query**: data source *Prometheus (SRE lab)*, *Code*:
   ```promql
   (sum(rate(traces_span_metrics_calls_total{service_name="payment", span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR"}[2m])) or vector(0))
     / sum(rate(traces_span_metrics_calls_total{service_name="payment", span_kind="SPAN_KIND_SERVER"}[2m]))
   ```
   *Run queries*: about `0` now. (`or vector(0)`: no errors at all must give 0, not "no data".)
3. **Expressions**: keep *Threshold*, set **IS ABOVE `0.05`**.
4. **Folder**: `SRE lab`; **Evaluation group**: new, `my-rules`, every `30s`; **Pending period**: `1m`.
5. **Labels**: `severity = page`. **Summary**: `Payment errors above 5%`.
6. **Contact point**: keep the default. (In production: Slack, Teams, PagerDuty or email. This lab
   has no mail server, so the alert is visible in Grafana only.)
7. **Save rule and exit**.

The rule shows **Normal**. Grafana evaluates it every 30 seconds.

## 3. The same rule as code

Like dashboards, alert rules belong in git. `configs/grafana/alert-rules.yaml` is the same rule as a
provisioning file (read it: every part is explained):

<!-- run: machine -->
```bash
sudo install -d -m 755 /etc/grafana/provisioning/alerting
sudo install -m 640 -o root -g grafana configs/grafana/alert-rules.yaml /etc/grafana/provisioning/alerting/sre-lab.yaml
sudo systemctl restart grafana-server
wait_http "http://localhost:${GRAFANA_PORT}/api/health"
sleep 10
grafana_curl /api/prometheus/grafana/api/v1/rules \
  | jq -r '.data.groups[] | .name as $g | .rules[] | "\($g) / \(.name): \(.state) (\(.health))"'
```

Two rules now: yours and the provisioned one (`shop-slo / Payment error rate above 5%`), both
`inactive` (= Normal).

## 4. Break the shop

Open the **feature flags** page, `http://localhost:8080/feature/` (your `SHOP_PORT`), find
**paymentFailure** and set it to **50%**. Half of all payments now fail.

The flags are a file in the demo (`src/flagd/demo.flagd.json`), and the page only edits it. The
same from the terminal:

<!-- run: machine -->
```bash
F=~/opentelemetry-demo/src/flagd/demo.flagd.json
jq '.flags.paymentFailure.defaultVariant = "50%"' "$F" > /tmp/flags.json && cp /tmp/flags.json "$F" && rm /tmp/flags.json
jq -c '.flags.paymentFailure | {defaultVariant}' "$F"
date -u +'incident started: %H:%M:%S UTC'
```

## 5. Watch the alert

The alert goes **Normal -> Pending** (above 5%, waiting 1 minute) **-> Firing**. Watch it in
*Alerting > Alert rules*, or here. It takes about 3 to 6 minutes, because the payment service
gets only a few requests a minute:

<!-- run: machine -->
```bash
for i in $(seq 1 40); do
  STATE="$(grafana_curl /api/prometheus/grafana/api/v1/rules | jq -r '.data.groups[].rules[] | select(.name == "Payment error rate above 5%") | .state')"
  echo "$(date -u +%H:%M:%S)  ${STATE}"
  [ "$STATE" = firing ] && break
  sleep 15
done
grafana_curl /api/prometheus/grafana/api/v1/rules \
  | jq -r '.data.groups[].rules[] | select(.name == "Payment error rate above 5%") | .alerts[]? | "\(.state): \(.annotations.summary)"'
```

## 6. Find the cause, like on call

You know **what** (payments fail) from the alert. Now find **where** and **why**:

1. **Dashboard** *Shop - RED per service*: the *Errors* panel. Which services show errors? Only
   `payment`, or also the services that call it (`checkout`, `frontend`)? That is the error
   travelling up the call chain.
2. **Jaeger**: service `payment`, tag `error=true`, *Find Traces*. Open one: which span is red,
   and what does its event (the exception) say?
3. **Logs**: Grafana *Explore*, *OpenSearch logs (SRE lab)*, query `severity.number:>=17`. Open a
   line and follow its `traceId` to the same trace in Jaeger.

The same from the terminal:

<!-- run: machine -->
```bash
q() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[] | "\(.metric | del(.__name__) | tostring)  \(.value[1])"'; }
echo "--- % of failing requests per service, now:"
q 'sort_desc(100 * sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER", status_code="STATUS_CODE_ERROR"}[2m])) / sum by (service_name) (rate(traces_span_metrics_calls_total{span_kind="SPAN_KIND_SERVER"}[2m])))'
echo "--- the newest error log lines:"
os_curl '/ss4o_logs-*/_search?q=severity.number:>=17&size=3&sort=@timestamp:desc' \
  | jq -r '.hits.hits[]._source | "\(."@timestamp")  traceId=\(.traceId)  \(.body | tostring | .[0:120])"'
```

## 7. Fix it, and watch it resolve

The "fix" is turning the flag off (in a real incident: a rollback, a restart, a config change):

<!-- run: machine -->
```bash
F=~/opentelemetry-demo/src/flagd/demo.flagd.json
jq '.flags.paymentFailure.defaultVariant = "off"' "$F" > /tmp/flags.json && cp /tmp/flags.json "$F" && rm /tmp/flags.json
date -u +'fix applied: %H:%M:%S UTC'
for i in $(seq 1 40); do
  STATE="$(grafana_curl /api/prometheus/grafana/api/v1/rules | jq -r '.data.groups[].rules[] | select(.name == "Payment error rate above 5%") | .state')"
  echo "$(date -u +%H:%M:%S)  ${STATE}"
  [ "$STATE" = inactive ] && break
  sleep 15
done
```

The alert goes back to **Normal** once the 2-minute window no longer holds 5% errors.

**Question 10.1** - From the flag change to *Firing* took a few minutes. Which settings add up to
that delay (scrape interval, export interval, `rate` window, evaluation interval, `for`)? Which
would you change to be faster, and what would it cost?

**Question 10.2** - Write down a short incident timeline: started, alert fired, cause found, fixed,
resolved. Which of those times did the tools give you, and which did you have to note yourself?

**Question 10.3** - Try other flags, one at a time: `cartFailure`, `productCatalogFailure`,
`imageSlowLoad`, `adHighCpu`. Which ones does your dashboard show? Which would your alert catch?
Write one more alert rule for the one it misses.

## 8. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-10-alerts.sh
```

That is the complete lab: an application, five tools installed and configured by you, telemetry from
the app through an agent and a gateway into the tools, a dashboard and an alert that caught a real
incident.
