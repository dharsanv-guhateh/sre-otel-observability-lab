# Module 02 - The application: Spring PetClinic

**Time:** about 45 minutes (the first build downloads Maven and its dependencies: 5 to 10 minutes)
**You will:** put the application on app-vm before any monitoring exists: build it from source,
check that its port is free, run it, open it in your browser, and then run it the production way,
as a hardened systemd service that restarts itself.

This is the application you will monitor in the rest of the course. For now it runs **without** any
OpenTelemetry agent: Module 08 adds it, once the monitoring tools are installed.

Everything in this module runs **on app-vm** (`ssh app`), except step 5 (your laptop). Start with:

<!-- run: app-vm -->
```bash
source ~/sre-lab.env
cd ~
```

## 1. Java

PetClinic is a Spring Boot application and needs Java 17 or newer. Install the JDK (the compiler is
needed to build it; a production server that only runs the app needs just the JRE):

<!-- run: app-vm -->
```bash
sudo apt-get install -y openjdk-21-jdk-headless
java -version
```

## 2. Get the source and build it

<!-- run: app-vm -->
```bash
git clone --depth 1 https://github.com/spring-projects/spring-petclinic.git ~/spring-petclinic
cd ~/spring-petclinic
git log -1 --format='Building commit %h from %cd: %s'
./mvnw -q -DskipTests package
ls -lh target/*.jar
```

`./mvnw` is the **Maven wrapper**: it downloads the right Maven version itself, so the build does not
depend on what is installed on the server. The result is one file, `target/spring-petclinic-<version>.jar`,
that contains the app *and* its web server (Tomcat).

In a company, this build runs in **CI** (Jenkins, GitLab CI, GitHub Actions), and only the finished
jar is copied to the servers. You build on app-vm here because the lab has no CI.

## 3. Check that the port is free

PetClinic listens on port 8080 by default. Before you start anything that listens on a port, check
that nothing else already uses it. `ss` lists the listening (`-l`) TCP (`-t`) sockets, numerically
(`-n`), with the process that owns them (`-p`, needs sudo):

<!-- run: app-vm -->
```bash
sudo ss -ltnp
sudo ss -ltnpH 'sport = :8080'          # only port 8080; no output = free
```

Pick the first free port of a short list, and remember it in `~/sre-lab.env`:

<!-- run: app-vm -->
```bash
APP_PORT=""
for p in 8080 8081 8082 8083 8090; do
  if [ -z "$(sudo ss -ltnH "sport = :$p")" ]; then APP_PORT=$p; break; fi
  echo "port $p is in use: $(sudo ss -ltnpH "sport = :$p" | grep -o 'users:.*')"
done
echo "PetClinic will use port ${APP_PORT:?no free port in the list - pick another one}"

sed -i '/^APP_PORT=/d' ~/sre-lab.env && echo "APP_PORT=${APP_PORT}" >> ~/sre-lab.env
cat ~/sre-lab.env
```

Try it: start a throw-away web server on 8080 in a second SSH session
(`python3 -m http.server 8080`), run the block again, and see it pick 8081. Stop the web server
(Ctrl-C) and run the block once more before you go on.

If you end up with a port other than 8080, also change the OpenStack security group rule from
Module 00 (`sre-app`, port 8080) to your port: nginx on obs-vm will use it in Module 09.

**Question 2.1** - What does `ss -ltnp` show you that `ss -ltn` does not, and why does it need `sudo`?

## 4. Run it by hand first

Start the app in the foreground. This is how you see, in your own terminal, whether it starts at all:

<!-- run: skip-test (foreground; the harness runs it in the background and checks it) -->
```bash
cd ~/spring-petclinic
java -jar target/spring-petclinic-*.jar --server.port="$APP_PORT"
```

Wait for `Started PetClinicApplication in ... seconds`. Then, **in a second SSH session** to app-vm:

<!-- run: skip-test (part of the foreground run above) -->
```bash
source ~/sre-lab.env
curl -s -o /dev/null -w 'HTTP %{http_code}\n' "http://localhost:${APP_PORT}/"
sudo ss -ltnp "sport = :${APP_PORT}"     # which process listens now?
```

`HTTP 200` and a `java` process on your port: the app works. Leave it running for step 5.

## 5. Open it in your browser

app-vm has no public address, and its firewall only allows SSH. You reach the app through an
**SSH tunnel**: your laptop listens on a local port and forwards everything, through SSH and the
jump host, to the app's port on app-vm.

First check that the **local** port on your laptop is free too (8080 is popular: Jenkins, other dev
servers...). On your laptop:

<!-- run: laptop -->
```bash
# Linux or WSL:            no output = free
ss -ltn 'sport = :8080'
# macOS:
lsof -iTCP:8080 -sTCP:LISTEN
# Windows PowerShell:
Get-NetTCPConnection -LocalPort 8080 -State Listen -ErrorAction SilentlyContinue
```

Then open the tunnel. The first number is the port **on your laptop**, the second the app's port **on
app-vm** (your `APP_PORT`). If 8080 is busy on your laptop, use another local port, for example `18080:localhost:8080`.

<!-- run: laptop -->
```bash
ssh -N -L 8080:localhost:8080 app        # leave it running; Ctrl-C closes the tunnel
```

Open **http://localhost:8080** in your browser. Click around: *Find owners*, open an owner, add a
visit, *Veterinarians*. Then try `http://localhost:8080/oups`: an error page on purpose. You will
see that error again later, in metrics, traces and logs.

Now stop the app in the first session with **Ctrl-C**. The browser shows an error, and the tunnel
prints `connect failed`: nothing listens on app-vm any more. That is the problem with running by
hand: if the process stops, or the VM reboots, the app is gone.

**Question 2.2** - The tunnel works although ufw on app-vm only allows SSH. Why? (Hint: where does
the forwarded connection come from, as app-vm sees it?)

## 6. Run it as a systemd service

In production an application runs as a **service**: under its own user with no login and no rights,
started at boot, restarted if it crashes, with its logs in the journal.

<!-- run: app-vm -->
```bash
# A system user for the app: no password, no shell, no home directory
sudo useradd --system --home-dir /opt/petclinic --no-create-home --shell /usr/sbin/nologin petclinic

# The jar belongs to root: the app can run it, but not change it
sudo install -d -m 755 /opt/petclinic
sudo install -m 644 ~/spring-petclinic/target/spring-petclinic-*.jar /opt/petclinic/petclinic.jar

# Settings in /etc/petclinic, the unit in /etc/systemd/system
sudo install -d -m 755 /etc/petclinic
sed "s/^SERVER_PORT=APP_PORT$/SERVER_PORT=${APP_PORT}/" ~/sre-otel-observability-lab/configs/petclinic/petclinic.env \
  | sudo install -m 644 /dev/stdin /etc/petclinic/petclinic.env
sudo install -m 644 ~/sre-otel-observability-lab/configs/petclinic/petclinic.service /etc/systemd/system/petclinic.service
cat /etc/petclinic/petclinic.env
sudo systemd-analyze verify /etc/systemd/system/petclinic.service
```

Read `/etc/systemd/system/petclinic.service`: every line has a comment. Check the port once more
(the app you started by hand must be stopped), then start the service:

<!-- run: app-vm -->
```bash
[ -z "$(sudo ss -ltnH "sport = :${APP_PORT}")" ] && echo "port ${APP_PORT} is free" || echo "port ${APP_PORT} is STILL IN USE - stop the app from step 4 first"
sudo systemctl daemon-reload
sudo systemctl enable --now petclinic
until curl -s -o /dev/null "http://localhost:${APP_PORT}/"; do sleep 3; echo "waiting for PetClinic..."; done
systemctl status petclinic --no-pager --lines=0
```

Check it like an operator:

<!-- run: app-vm -->
```bash
curl -s -o /dev/null -w 'home page: HTTP %{http_code}\n' "http://localhost:${APP_PORT}/"
curl -s -o /dev/null -w 'vets page: HTTP %{http_code}\n' "http://localhost:${APP_PORT}/vets.html"
sudo ss -ltnp "sport = :${APP_PORT}"
ps -o user,pid,rss,args -C java | cut -c1-150     # runs as user petclinic, with -Xmx512m
sudo journalctl -u petclinic --no-pager -n 5
```

Open the SSH tunnel from step 5 again: the app is back in your browser, now as a service.

## 7. Does it heal itself?

`Restart=on-failure` restarts the app if it **crashes**. Simulate a crash: kill the Java process
the hard way (`kill -9`, as the kernel's out-of-memory killer would):

<!-- run: app-vm -->
```bash
PID="$(systemctl show -p MainPID --value petclinic)"
echo "killing PetClinic, pid ${PID}"
sudo kill -9 "$PID"
sleep 8
systemctl show -p MainPID -p NRestarts -p ActiveState petclinic
until curl -s -o /dev/null "http://localhost:${APP_PORT}/"; do sleep 3; done
echo "PetClinic answers again"
sudo journalctl -u petclinic --no-pager -n 30 | grep -E 'Main process exited|Scheduled restart|Started' || true
```

A new PID and `NRestarts=1`: systemd brought it back about 5 seconds later (`RestartSec=5`).

Now stop it **on purpose** with `sudo systemctl stop petclinic`: it stays stopped, because a clean
stop is not a failure. Start it again with `sudo systemctl start petclinic`.

**Question 2.3** - Right now, how would you know that PetClinic crashed at 3 am and restarted
itself? What could you *not* know: how many users got errors, which pages were slow? That is what
the next modules build.

**Question 2.4** - The unit has `ProtectSystem=strict` and `ProtectHome=true`. Find out what they do
(`man systemd.exec`). What could an attacker who takes over the app no longer do?

## 8. Check your work

<!-- run: app-vm -->
```bash
~/sre-otel-observability-lab/verify/verify-02-petclinic.sh
```

Every line must be `[ OK ]`.

**Next:** [Module 03 - OpenSearch](03-opensearch.md): the monitoring tools, one by one, on obs-vm.
