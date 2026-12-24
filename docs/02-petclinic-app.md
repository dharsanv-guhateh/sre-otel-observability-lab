# Module 02 - The application: Spring PetClinic

**Time:** about 40 minutes (the first build downloads Maven and its dependencies: 5 to 10 minutes)
**You will:** put the application on the machine before any monitoring exists: get the source,
build it, check that its port is free, run it, open it in your browser, and then run it the
production way, as a hardened systemd service that restarts itself.

PetClinic runs **without** any OpenTelemetry agent for now: Module 08 adds it, once the monitoring
tools are installed. Start every module like this:

<!-- run: machine -->
```bash
source ~/sre-otel-observability-lab/bin/lab-env.sh
cd ~/sre-otel-observability-lab
```

## 1. Java

PetClinic is a Spring Boot application and needs Java 17 or newer. Install the JDK (the compiler is
needed to build it; a server that only runs the app needs just the JRE):

<!-- run: machine -->
```bash
sudo apt-get install -y openjdk-21-jdk-headless
java -version
```

## 2. Get the source and build it

Clone it on a new machine, update it on a machine that has it already:

<!-- run: machine -->
```bash
if [ -d ~/spring-petclinic/.git ]; then
  echo "PetClinic is already here: updating it"
  git -C ~/spring-petclinic pull --ff-only
else
  git clone --depth 1 https://github.com/spring-projects/spring-petclinic.git ~/spring-petclinic
fi
cd ~/spring-petclinic
git log -1 --format='Building commit %h from %cd: %s'
./mvnw -q -DskipTests package
ls -lh target/*.jar
```

`./mvnw` is the **Maven wrapper**: it downloads the right Maven version itself, so the build does
not depend on what is installed. The result is one file, `target/spring-petclinic-<version>.jar`,
that contains the app *and* its web server (Tomcat).

At work, this build runs in **CI** (Jenkins, GitLab CI, GitHub Actions), and only the finished jar
is copied to the servers. You build it here because the lab has no CI.

## 3. Check the port, and choose one

PetClinic listens on port 8080 by default. Is 8080 free on this machine? No output means free:

<!-- run: machine -->
```bash
sudo ss -ltnp 'sport = :8080'
```

`choose_port` does that check for you: it takes 8080 if it is free, otherwise the next free port,
and saves the choice as `APP_PORT` in `~/sre-lab.env`:

<!-- run: machine -->
```bash
choose_port APP_PORT 8080
cat ~/sre-lab.env
```

Try it: start a throw-away web server on the port in a second terminal
(`python3 -m http.server 8080`), then run `sed -i '/^APP_PORT=/d' ~/sre-lab.env; unset APP_PORT;
choose_port APP_PORT 8080`: it says who uses 8080 and picks 8081. Stop the web server (Ctrl-C).
You may keep 8081: every later step uses `$APP_PORT`.

**Question 2.1** - What does `ss -ltnp` show that `ss -ltn` does not, and why does it need `sudo`?

## 4. Run it by hand, and open it in the browser

Start the app in the foreground. This is how you see, in your own terminal, whether it starts at all:

<!-- run: skip-test (foreground; the harness runs it in the background and checks it) -->
```bash
cd ~/spring-petclinic
echo "PetClinic will be at: http://localhost:${APP_PORT}"
java -jar target/spring-petclinic-*.jar --server.port="$APP_PORT" --server.address=127.0.0.1
```

Wait for `Started PetClinicApplication in ... seconds`, then open the URL it printed,
**http://localhost:8080** (or your port), in your browser. On WSL, use the Windows browser:
Windows forwards `localhost` to WSL.

Click around: *Find owners*, open an owner, add a visit, *Veterinarians*. Then open
`http://localhost:8080/oups`: an error page on purpose. You will see that error again later, in
metrics, traces and logs.

Check it from the command line too, **in a second terminal**:

<!-- run: skip-test (part of the foreground run above) -->
```bash
curl -s -o /dev/null -w 'HTTP %{http_code}\n' "http://localhost:${APP_PORT}/"
sudo ss -ltnp "sport = :${APP_PORT}"     # which process listens now? On which address?
```

**The browser shows a different app, or nothing?** On WSL, a Windows program may hold the same port
on the Windows side. Check in PowerShell:
`Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue`; if something is
there, choose another `APP_PORT` (step 3).

Now stop the app with **Ctrl-C** and reload the browser: the page is gone. That is the problem with
running by hand: if the process stops, the terminal closes or the machine reboots, the app is gone.

## 5. Run it as a systemd service

In production an application runs as a **service**: under its own user with no login and no rights,
started at boot, restarted if it crashes, with its logs in the journal.

<!-- run: machine -->
```bash
# A system user for the app: no password, no shell, no home directory
id petclinic 2>/dev/null || sudo useradd --system --home-dir /opt/petclinic --no-create-home --shell /usr/sbin/nologin petclinic

# The jar belongs to root: the app can run it, but not change it
sudo install -d -m 755 /opt/petclinic
sudo install -m 644 ~/spring-petclinic/target/spring-petclinic-*.jar /opt/petclinic/petclinic.jar

# Settings in /etc/petclinic (rendered with your port), the unit in /etc/systemd/system
sudo install -d -m 755 /etc/petclinic
render configs/petclinic/petclinic.env | sudo install -m 644 /dev/stdin /etc/petclinic/petclinic.env
sudo install -m 644 configs/petclinic/petclinic.service /etc/systemd/system/petclinic.service
cat /etc/petclinic/petclinic.env
sudo systemd-analyze verify /etc/systemd/system/petclinic.service
```

Read `/etc/systemd/system/petclinic.service`: every line has a comment. Check the port once more
(the app you started by hand must be stopped), then start the service:

<!-- run: machine -->
```bash
port_free "$APP_PORT" && echo "port ${APP_PORT} is free" || echo "port ${APP_PORT} is STILL IN USE by $(port_owner "$APP_PORT") - stop the app from step 4 first"
sudo systemctl daemon-reload
sudo systemctl enable --now petclinic
wait_http "http://localhost:${APP_PORT}/" 180
systemctl status petclinic --no-pager --lines=0
echo ""
echo "PetClinic is running: http://localhost:${APP_PORT}"
```

Open that URL in your browser again: the app is back, now as a service. Check it like an operator:

<!-- run: machine -->
```bash
curl -s -o /dev/null -w 'home page: HTTP %{http_code}\n' "http://localhost:${APP_PORT}/"
curl -s -o /dev/null -w 'vets page: HTTP %{http_code}\n' "http://localhost:${APP_PORT}/vets.html"
sudo ss -ltnp "sport = :${APP_PORT}"               # 127.0.0.1 only
ps -o user,pid,rss,args -C java | cut -c1-150      # runs as user petclinic, with -Xmx512m
sudo journalctl -u petclinic --no-pager -n 5
```

## 6. Does it heal itself?

`Restart=on-failure` restarts the app if it **crashes**. Simulate a crash: kill the Java process
the hard way (`kill -9`, as the kernel's out-of-memory killer would):

<!-- run: machine -->
```bash
PID="$(systemctl show -p MainPID --value petclinic)"
echo "killing PetClinic, pid ${PID}"
sudo kill -9 "$PID"
sleep 8
systemctl show -p MainPID -p NRestarts -p ActiveState petclinic
wait_http "http://localhost:${APP_PORT}/" 180 && echo "PetClinic answers again"
sudo journalctl -u petclinic --no-pager -n 30 | grep -E 'Main process exited|Scheduled restart|Started' || true
```

A new PID and `NRestarts=1`: systemd brought it back about 5 seconds later (`RestartSec=5`).

Now stop it **on purpose** with `sudo systemctl stop petclinic`: it stays stopped, because a clean
stop is not a failure. Start it again with `sudo systemctl start petclinic`.

**Question 2.2** - Right now, how would you know that PetClinic crashed at 3 am and restarted
itself? What could you *not* know: how many users got errors, which pages were slow? That is what
the next modules build.

**Question 2.3** - The unit has `ProtectSystem=strict` and `ProtectHome=true`. Find out what they do
(`man systemd.exec`). What could an attacker who takes over the app no longer do?

## 7. Check your work

<!-- run: machine -->
```bash
~/sre-otel-observability-lab/verify/verify-02-petclinic.sh
```

Every line must be `[ OK ]`. Your app's URL: `lab_urls` prints it at any time.

**Next:** [Module 03 - Prometheus](03-prometheus.md): the monitoring tools, one by one.
