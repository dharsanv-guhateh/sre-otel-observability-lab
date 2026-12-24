#!/usr/bin/env bash
# verify-02-petclinic.sh - checks Module 02 (Spring PetClinic as a systemd service) on app-vm.
# It only reads; it changes nothing.
set -uo pipefail

ok=0; fail=0
pass() { printf '  [ OK ] %s\n' "$1"; ok=$((ok + 1)); }
bad()  { printf '  [FAIL] %s\n         -> %s\n' "$1" "$2"; fail=$((fail + 1)); }

echo "=== Module 02 checks (PetClinic) on $(hostname) ==="
if [ "$(hostname)" != app-vm ]; then echo "Run this on app-vm."; exit 1; fi

# shellcheck disable=SC1090
[ -f ~/sre-lab.env ] && source ~/sre-lab.env
if [ -n "${APP_PORT:-}" ]; then pass "APP_PORT=${APP_PORT} is in ~/sre-lab.env"; else bad "APP_PORT is not in ~/sre-lab.env" "step 3"; APP_PORT=8080; fi

# Java
jv="$(java -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -n 1)"
if [ -n "$jv" ] && [ "$jv" -ge 17 ]; then pass "Java ${jv} installed"; else bad "Java 17+ not found (got '${jv:-none}')" "sudo apt-get install -y openjdk-21-jdk-headless (step 1)"; fi

# Service user
if id petclinic >/dev/null 2>&1; then
  sh="$(getent passwd petclinic | cut -d: -f7)"
  if [ "$(id -u petclinic)" -lt 1000 ] && [ "$sh" = /usr/sbin/nologin ]; then pass "system user petclinic, no login shell"; else bad "user petclinic is not a system user with nologin (uid $(id -u petclinic), shell ${sh})" "step 6"; fi
else
  bad "user petclinic does not exist" "step 6"
fi

# Files
p="$(stat -c '%a %U:%G' /opt/petclinic/petclinic.jar 2>/dev/null || echo missing)"
if [ "$p" = "644 root:root" ]; then pass "/opt/petclinic/petclinic.jar is 644 root:root (the app cannot change it)"; else bad "/opt/petclinic/petclinic.jar is '${p}'" "step 6"; fi
envport="$(sed -n 's/^SERVER_PORT=//p' /etc/petclinic/petclinic.env 2>/dev/null)"
if [ "$envport" = "$APP_PORT" ]; then pass "/etc/petclinic/petclinic.env has SERVER_PORT=${envport}"; else bad "/etc/petclinic/petclinic.env has SERVER_PORT='${envport:-missing}', expected ${APP_PORT}" "step 6"; fi

# Service
if [ "$(systemctl is-enabled petclinic 2>/dev/null)" = enabled ]; then pass "service is enabled at boot"; else bad "service is not enabled" "sudo systemctl enable petclinic (step 6)"; fi
if [ "$(systemctl is-active petclinic 2>/dev/null)" = active ]; then pass "service is running"; else bad "service is not running" "sudo journalctl -u petclinic -n 50 (step 6)"; fi
for prop in "Restart=on-failure" "User=petclinic" "NoNewPrivileges=yes" "ProtectSystem=strict" "ProtectHome=yes" "PrivateTmp=yes"; do
  if systemctl show petclinic -p "${prop%%=*}" | grep -qx "$prop"; then pass "unit: ${prop}"; else bad "unit: $(systemctl show petclinic -p "${prop%%=*}")" "expected ${prop}: install the lab petclinic.service (step 6)"; fi
done

# Process and port
pid="$(systemctl show -p MainPID --value petclinic 2>/dev/null)"
if [ -n "$pid" ] && [ "$pid" != 0 ]; then
  user="$(ps -o user= -p "$pid" | tr -d ' ')"
  if [ "$user" = petclinic ]; then pass "process ${pid} runs as petclinic"; else bad "process ${pid} runs as '${user}'" "User=petclinic in the unit (step 6)"; fi
  if tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q -- '-Xmx512m'; then pass "heap limit -Xmx512m is set"; else bad "heap limit -Xmx512m not on the command line" "JAVA_OPTS in /etc/petclinic/petclinic.env (step 6)"; fi
  listener="$(sudo -n ss -ltnpH "sport = :${APP_PORT}" 2>/dev/null)"
  if grep -q "pid=${pid}," <<<"$listener"; then
    pass "port ${APP_PORT} is held by the service's process"
  elif [ -n "$listener" ] && ! grep -q 'users:' <<<"$listener"; then
    pass "port ${APP_PORT} is listening (this system does not show the owning process)"
  else
    bad "port ${APP_PORT} is not held by the service (got: ${listener:-nothing})" "another program on the port? (step 3)"
  fi
fi

# HTTP
for path in / /vets.html /owners/1; do
  code="$(curl -s -m 10 -o /dev/null -w '%{http_code}' "http://localhost:${APP_PORT}${path}")"
  if [ "$code" = 200 ]; then pass "GET ${path} -> 200"; else bad "GET ${path} -> ${code}" "sudo journalctl -u petclinic -n 50"; fi
done

# Firewall: the app port must not be open to the network (yet)
if sudo -n ufw status 2>/dev/null | grep -qE "^${APP_PORT}(/tcp)? .*ALLOW"; then
  bad "ufw allows port ${APP_PORT} from the network" "not needed: you reach it through the SSH tunnel; Module 09 opens it for obs-vm only"
else
  pass "ufw does not open port ${APP_PORT} to the network"
fi

echo ""
echo "Result: ${ok} OK, ${fail} FAIL"
[ "$fail" -eq 0 ]
