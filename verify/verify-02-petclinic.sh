#!/usr/bin/env bash
# verify-02-petclinic.sh - checks Module 02 (Spring PetClinic as a systemd service).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 02 checks (PetClinic)"

check_var APP_PORT "step 3"; APP_PORT="${APP_PORT:-8080}"
jv="$(java -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p' | head -n 1)"
if [ -n "$jv" ] && [ "$jv" -ge 17 ]; then pass "Java ${jv}"; else bad "Java 17+ not found" "step 1"; fi
if [ -d ~/spring-petclinic/.git ]; then pass "source in ~/spring-petclinic"; else bad "~/spring-petclinic missing" "step 2"; fi
if id petclinic >/dev/null 2>&1 && [ "$(id -u petclinic)" -lt 1000 ] && [ "$(getent passwd petclinic | cut -d: -f7)" = /usr/sbin/nologin ]; then
  pass "system user petclinic, no login shell"; else bad "no system user petclinic with nologin" "step 5"; fi
check_file /opt/petclinic/petclinic.jar "644 root:root" "step 5"
envport="$(sed -n 's/^SERVER_PORT=//p' /etc/petclinic/petclinic.env 2>/dev/null)"
if [ "$envport" = "$APP_PORT" ]; then pass "petclinic.env: SERVER_PORT=${envport}"; else bad "petclinic.env: SERVER_PORT='${envport}', expected ${APP_PORT}" "step 5"; fi
check_service petclinic "step 5"
for prop in Restart=on-failure User=petclinic NoNewPrivileges=yes ProtectSystem=strict ProtectHome=yes PrivateTmp=yes; do
  if systemctl show petclinic -p "${prop%%=*}" | grep -qx "$prop"; then pass "unit: ${prop}"; else bad "unit: $(systemctl show petclinic -p "${prop%%=*}")" "expected ${prop} (step 5)"; fi
done
pid="$(systemctl show -p MainPID --value petclinic 2>/dev/null)"
if [ -n "$pid" ] && [ "$pid" != 0 ]; then
  if [ "$(ps -o user= -p "$pid" | tr -d ' ')" = petclinic ]; then pass "process ${pid} runs as petclinic"; else bad "process ${pid} does not run as petclinic" "step 5"; fi
  if tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q -- '-Xmx512m'; then pass "heap limit -Xmx512m"; else bad "no -Xmx512m on the command line" "JAVA_OPTS (step 5)"; fi
fi
check_local_port "$APP_PORT"
for path in / /vets.html /owners/1; do check_http "PetClinic" "http://localhost:${APP_PORT}${path}" 200; done
echo "  PetClinic: http://localhost:${APP_PORT}"
result
