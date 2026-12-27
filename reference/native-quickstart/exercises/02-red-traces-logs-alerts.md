# Exercise 02 - RED metrics, traces, logs, alerts and an incident drill

**Time:** about 60 minutes
**Before you start:** Exercise 01 is done, `./lab.sh status` shows every component UP, and
`./student-lab.sh check` passes.

You will measure PetClinic with the **RED** method (Rate, Errors, Duration), follow a single
request through traces and logs, write alert rules, and then work an incident from alert to cause.

The URLs below use the default ports. If the lab moved a port, `./lab.sh status` shows the one in use.

---

## Part 1 - RED metrics

Open the Grafana dashboard first: `http://localhost:3000/d/petclinic-red` (folder **SRE Lab**).
It refreshes every 10s. Then send healthy traffic:

```bash
./student-lab.sh baseline     # 60s of normal browsing; saves Rate, Errors, p95 and CPU as your baseline
```

Open `http://localhost:9090/query` and run each query. Use the **Graph** tab.

| Signal | PromQL |
|---|---|
| **Rate** (req/s) | `sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[5m]))` |
| **Errors** (5xx ratio) | `(sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic",http_response_status_code=~"5.."}[5m])) or vector(0)) / sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[5m]))` |
| **Duration** (p95, seconds) | `histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job="spring-petclinic"}[5m])))` |
| Rate per route | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[5m]))` |

Record your baseline (`./student-lab.sh red` prints it next to the current values):

| Rate (req/s) | Error ratio (%) | p95 (ms) |
|---|---|---|
| | | |

**Question 1.1** - The metric is named `http.server.request.duration` in OpenTelemetry. Which
parts of `http_server_request_duration_seconds_count` did the Collector add, and why?

**Question 1.2** - Why does the error query end with `or vector(0)`? Try it without.

---

## Part 2 - Traces

Create some failures, then look at them in Jaeger:

```bash
./student-lab.sh errors       # 500, 400 and 404 errors plus normal requests; compares metrics, traces and logs
```

Open Jaeger (`http://localhost:16686`), choose **Service: spring-petclinic**, click **Find Traces**.

- [ ] Open a trace for `GET /owners/{ownerId}`. How many spans does it have? Which span is the database query?
- [ ] Find a failed request: **Tags** `error=true`, then **Find Traces**. Open it and read the exception event on the span.
- [ ] Note one failed trace's **Trace ID** (top of the trace view). You need it in Part 3.

**Question 2.1** - The route label in Prometheus is `/owners/{ownerId}`, not `/owners/1`. Why does
that matter for metrics (hint: cardinality) but not for traces?

**Question 2.2** - `./student-lab.sh errors` sent 400 and 404 responses too. Are they marked as
errors in Jaeger? In the Grafana *Error ratio* panels?

---

## Part 3 - Logs, correlated with traces

The lab prints the `trace_id` and `span_id` in every line of `workspace/petclinic.log`, and the
agent also ships the logs over OTLP, so the Collector sends them to OpenSearch.

```bash
./student-lab.sh log                     # one failing request: its log lines, its Jaeger link, an OpenSearch query
./student-lab.sh trace-logs              # recent trace ids found in the app log
./student-lab.sh trace-logs <trace_id>   # every log line of one trace
```

Search OpenSearch for the same trace id:

```bash
curl -sk -u admin:"$OPENSEARCH_INITIAL_ADMIN_PASSWORD" \
  "https://localhost:9200/_search?q=%22<trace_id>%22&size=5" | jq '.hits.hits[]._source'
```

- [ ] Find the log lines for the failed trace ID you noted in Part 2.
- [ ] Do the reverse: copy a `trace_id` from a log line and paste it into Jaeger's search box (top bar). Does the trace open?

**Question 3.1** - Normal page views write no log lines. Which requests do, and why?

---

## Part 4 - Write the alert rules

Create **`configs/alert-rules.yml`**:

```yaml
groups:
  - name: petclinic-red
    rules:
      - alert: PetclinicHighErrorRatio
        expr: |
          (
            sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic", http_response_status_code=~"5.."}[1m]))
            or vector(0)
          )
          /
          sum(rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[1m]))
          > 0.05
        for: 1m
        labels:
          severity: page
        annotations:
          summary: "PetClinic is failing more than 5% of requests"
          description: "{{ $value | humanizePercentage }} of requests returned 5xx over the last minute."

      - alert: PetclinicSlowRequests
        expr: |
          histogram_quantile(0.95,
            sum by (le) (rate(http_server_request_duration_seconds_bucket{job="spring-petclinic"}[5m]))
          ) > 0.5
        for: 5m
        labels:
          severity: ticket
        annotations:
          summary: "PetClinic p95 latency is above 500ms"
          description: "p95 request duration is {{ $value | humanizeDuration }}."
```

Then load it from **`configs/prometheus.yml.starter`**. Add this block above `scrape_configs:`:

```yaml
rule_files:
  - "../configs/alert-rules.yml"
```

The path is relative to the running copy of the config, `workspace/prometheus.yml`, so `../configs/`
points to the file you just created.

```bash
./lab.sh reload-prometheus    # promtool checks the config and the rules, then restarts Prometheus
```

- [ ] promtool prints `SUCCESS: 2 rules found`.
- [ ] `http://localhost:9090/alerts` shows both rules as **Inactive** (green).

**Question 4.1** - What does `for: 1m` protect you from? What does it cost you?

**Question 4.2** - Why is the threshold 5% and not 0.1%? What would happen during normal traffic
with a threshold that low?

---

## Part 5 - Incident drill

Keep `http://localhost:9090/alerts` open in your browser, then run this 3-minute drill: about 1 in 3
requests hits `/oups`, which always fails.

```bash
APP=http://localhost:8081      # your PetClinic URL, from ./lab.sh status
end=$((SECONDS + 180))
while [ "$SECONDS" -lt "$end" ]; do
  curl -s -o /dev/null "$APP/"
  curl -s -o /dev/null "$APP/owners/find"
  curl -s -o /dev/null "$APP/oups"
  sleep 0.3
done; echo "Drill over"
```

To watch the alert state in a second terminal instead of the browser:

```bash
watch -n 15 "curl -s http://localhost:9090/api/v1/alerts | jq -r '.data.alerts[] | \"\(.labels.alertname) \(.state)\"'"
```

Work through this checklist **while the drill runs**. Write down the time of each step.

| # | Step | Time |
|---|---|---|
| 1 | `PetclinicHighErrorRatio` turns **Pending** (yellow) | |
| 2 | It turns **Firing** (red), about 1 minute later | |
| 3 | **Scope**: which route fails? `sum by (http_route, http_response_status_code) (rate(http_server_request_duration_seconds_count{job="spring-petclinic"}[1m]))` | |
| 4 | **Evidence**: in Jaeger, `error=true` traces for that route. What exception? | |
| 5 | **Logs**: find the matching `ERROR` log line with `./student-lab.sh trace-logs <trace_id>` | |
| 6 | **Impact**: what share of all requests failed at the peak? (Grafana *Error ratio* panel) | |
| 7 | **Recovery**: after the drill ends, how long until the alert goes back to **Inactive**? | |

---

## Part 6 - Debrief

1. From first failed request to **Firing**, how long did it take? Which settings add up to that delay?
   (Agent export interval, scrape interval, `rate()` window, rule evaluation interval, `for:`.)
2. Which signal told you **that** something was wrong, which told you **where**, and which told you **why**?
3. `/oups` failures are by design. In a real service, would you silence this alert, fix the code, or change the SLO? Why?
4. `PetclinicSlowRequests` did not fire. Try to make it fire with a bigger traffic spike:
   `CPU_WORKERS=16 CPU_SECONDS=360 ./student-lab.sh cpu`. Did p95 cross 500ms for 5 minutes? If
   not, what does that tell you about the threshold?
5. Write a two-line incident summary: impact, duration, cause, detection time.

When you are done:

```bash
./lab.sh stop              # stop everything, keep it installed
./lab.sh uninstall all     # optional: remove everything the lab installed (asks first)
```

To do the lab again from the starter configs: `git checkout configs/` and delete `configs/alert-rules.yml`.
