# Exercise 02 - RED metrics, traces, logs, alerts and an incident drill

**Time:** about 60 minutes
**Before you start:** Exercise 01 is done and `./lab.sh status` shows all four processes running.

You will measure PetClinic with the **RED** method (Rate, Errors, Duration), follow a single
request through traces and logs, write alert rules, and then work an incident from alert to cause.

Replace `<PROM>` below with your Prometheus address (`./lab.sh status` prints it, e.g. `localhost:9091`).

---

## Part 1 - RED metrics

```bash
./lab.sh traffic        # 60s of normal browsing (about 1 in 50 requests hits PetClinic's failing /oups page)
./lab.sh verify         # checks metrics, traces and logs, and prints the queries below
```

Open `http://<PROM>/query` and run each query. Use the **Graph** tab.

| Signal | PromQL |
|---|---|
| **Rate** (req/s) | `sum(rate(http_server_request_duration_seconds_count{job="petclinic"}[5m]))` |
| **Errors** (5xx ratio) | `(sum(rate(http_server_request_duration_seconds_count{job="petclinic",http_response_status_code=~"5.."}[5m])) or vector(0)) / sum(rate(http_server_request_duration_seconds_count{job="petclinic"}[5m]))` |
| **Duration** (p95, seconds) | `histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job="petclinic"}[5m])))` |
| Rate per route | `sum by (http_route) (rate(http_server_request_duration_seconds_count{job="petclinic"}[5m]))` |

Record your baseline:

| Rate (req/s) | Error ratio (%) | p95 (ms) |
|---|---|---|
| | | |

**Question 1.1** - The metric is named `http.server.request.duration` in OpenTelemetry. Which
parts of `http_server_request_duration_seconds_count` did the Collector add, and why?

**Question 1.2** - Why does the error query end with `or vector(0)`? Try it without.

---

## Part 2 - Traces

Open Jaeger (`http://localhost:16686`), choose **Service: petclinic**, click **Find Traces**.

- [ ] Open a trace for `GET /owners/{ownerId}`. How many spans does it have? Which span is the database query?
- [ ] Find a failed request: **Tags** `error=true`, then **Find Traces**. Open it and read the exception event on the span.
- [ ] Note one failed trace's **Trace ID** (top of the trace view). You need it in Part 3.

**Question 2.1** - The route label in Prometheus is `/owners/{ownerId}`, not `/owners/1`. Why does
that matter for metrics (hint: cardinality) but not for traces?

---

## Part 3 - Logs, correlated with traces

The agent ships the app's logs over OTLP. The Collector writes them to `workspace/logs/otel-logs.json`.
Show the log records that carry a trace ID:

```bash
jq -c '.resourceLogs[].scopeLogs[].logRecords[]
       | select(.traceId != null and .traceId != "")
       | {severity: .severityText, traceId, body: (.body.stringValue // "" | .[0:90])}' \
   workspace/logs/otel-logs.json | tail -5
```

(No `jq`? Use `grep -o '"traceId":"[0-9a-f]*"' workspace/logs/otel-logs.json | tail -5`.)

- [ ] Find the log line for the failed trace ID you noted in Part 2.
- [ ] Do the reverse: copy a `traceId` from a log line and paste it into Jaeger's search box (top bar). Does the trace open?

**Question 3.1** - Normal page views produce almost no trace-linked logs. Which requests do, and why?

---

## Part 4 - Write the alert rules

Open **`workspace/configs/alert-rules.yml`** (it contains `groups: []`) and replace its contents with:

```yaml
groups:
  - name: petclinic-red
    rules:
      - alert: PetclinicHighErrorRatio
        expr: |
          (
            sum(rate(http_server_request_duration_seconds_count{job="petclinic", http_response_status_code=~"5.."}[1m]))
            or vector(0)
          )
          /
          sum(rate(http_server_request_duration_seconds_count{job="petclinic"}[1m]))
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
            sum by (le) (rate(http_server_request_duration_seconds_bucket{job="petclinic"}[5m]))
          ) > 0.5
        for: 5m
        labels:
          severity: ticket
        annotations:
          summary: "PetClinic p95 latency is above 500ms"
          description: "p95 request duration is {{ $value | humanizeDuration }}."
```

```bash
./lab.sh reload     # validates, then reloads Prometheus ("rules loaded: 2")
```

- [ ] `http://<PROM>/alerts` shows both rules as **Inactive** (green).

**Question 4.1** - What does `for: 1m` protect you from? What does it cost you?

**Question 4.2** - Your baseline error ratio from Part 1 is about 2%. Why is the threshold 5% and not 1%?

---

## Part 5 - Incident drill

Keep `http://<PROM>/alerts` open in your browser, then run:

```bash
./lab.sh incident   # 3 minutes; about 1 in 3 requests fails. Prints the alert states every 15s.
```

Work through this checklist **while the drill runs**. Write down the time of each step.

| # | Step | Time |
|---|---|---|
| 1 | `PetclinicHighErrorRatio` turns **Pending** (yellow) | |
| 2 | It turns **Firing** (red), about 1 minute later | |
| 3 | **Scope**: which route fails? `sum by (http_route, http_response_status_code) (rate(http_server_request_duration_seconds_count{job="petclinic"}[1m]))` | |
| 4 | **Evidence**: in Jaeger, `error=true` traces for that route - what exception? | |
| 5 | **Logs**: find the matching `SEVERE` log line by `traceId` (Part 3 command) | |
| 6 | **Impact**: what share of all requests failed at the peak? | |
| 7 | **Recovery**: after the drill ends, how long until the alert goes back to **Inactive**? | |

---

## Part 6 - Debrief

1. From first failed request to **Firing**, how long did it take? Which settings add up to that delay?
   (Agent export interval, scrape interval, `rate()` window, rule evaluation interval, `for:`.)
2. Which signal told you **that** something was wrong, which told you **where**, and which told you **why**?
3. `/oups` failures are by design. In a real service, would you silence this alert, fix the code, or change the SLO? Why?
4. `PetclinicSlowRequests` did not fire. Design a drill that would make it fire.
5. Write a two-line incident summary: impact, duration, cause, detection time.

When you are done:

```bash
./lab.sh stop       # stop everything
./lab.sh reset      # optional: clear configs and progress to do the lab again (keeps downloads)
```
