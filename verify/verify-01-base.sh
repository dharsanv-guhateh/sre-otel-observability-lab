#!/usr/bin/env bash
# verify-01-base.sh - checks Module 01 (base server setup) on the VM it runs on.
# It only reads; it changes nothing. Run it on obs-vm and on app-vm.
set -uo pipefail

ok=0; fail=0
pass() { printf '  [ OK ] %s\n' "$1"; ok=$((ok + 1)); }
bad()  { printf '  [FAIL] %s\n         -> %s\n' "$1" "$2"; fail=$((fail + 1)); }
warn() { printf '  [WARN] %s\n' "$1"; }

ENV_FILE="${HOME}/sre-lab.env"
host="$(hostname)"
echo "=== Module 01 checks on ${host} ==="

# Lab variables
if [ -f "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  if [ -n "${OBS_IP:-}" ] && [ -n "${APP_IP:-}" ]; then
    pass "~/sre-lab.env has OBS_IP=${OBS_IP} and APP_IP=${APP_IP}"
  else
    bad "~/sre-lab.env is incomplete" "it must set OBS_IP and APP_IP (step 1)"
  fi
else
  bad "~/sre-lab.env is missing" "create it (step 1)"
fi

# Host name
case "$host" in
  obs-vm|app-vm) pass "host name is ${host}" ;;
  *)             bad "host name is '${host}'" "sudo hostnamectl set-hostname obs-vm (or app-vm) (step 2)" ;;
esac

# Name resolution
for name in obs-vm app-vm; do
  want="$([ "$name" = obs-vm ] && echo "${OBS_IP:-}" || echo "${APP_IP:-}")"
  got="$(getent hosts "$name" | awk '{print $1}' | head -n 1)"
  if [ -n "$got" ] && [ "$got" = "$want" ]; then
    pass "${name} resolves to ${got}"
  else
    bad "${name} resolves to '${got:-nothing}', expected '${want:-?}'" "add '${want:-<ip>} ${name}' to /etc/hosts (step 2)"
  fi
done

# Packages
missing=""
for p in curl jq git openssl ca-certificates gnupg ufw; do
  dpkg -s "$p" >/dev/null 2>&1 || missing+="$p "
done
if [ -z "$missing" ]; then pass "base packages installed"; else bad "missing packages: ${missing}" "sudo apt-get install -y ${missing}(step 3)"; fi

if [ -f /var/run/reboot-required ]; then
  warn "a reboot is pending (new kernel or libraries): sudo reboot when convenient"
fi

# Time
tz="$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null)"
if [ "$tz" = "UTC" ] || [ "$tz" = "Etc/UTC" ]; then pass "time zone is UTC"; else bad "time zone is '${tz}'" "sudo timedatectl set-timezone UTC (step 4)"; fi
if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = "yes" ]; then
  pass "clock is synchronized (NTP)"
else
  bad "clock is not synchronized" "check: systemctl status systemd-timesyncd (step 4)"
fi

# Swap
if [ -z "$(swapon --show --noheadings 2>/dev/null)" ]; then
  pass "no swap"
else
  warn "swap is on ($(swapon --show --noheadings | awk '{print $1}' | tr '\n' ' ')): turn it off on a real VM (step 5)"
fi

# Firewall
ufw_out="$(sudo -n ufw status verbose 2>/dev/null || true)"
if [ -z "$ufw_out" ]; then
  bad "cannot read the firewall status" "run this script as a user with sudo rights"
elif ! grep -q '^Status: active' <<<"$ufw_out"; then
  bad "ufw is not active" "sudo ufw --force enable, after allowing OpenSSH (step 6)"
else
  pass "ufw is active"
  if grep -q 'deny (incoming)' <<<"$ufw_out"; then pass "ufw blocks incoming traffic by default"; else bad "ufw does not block incoming traffic by default" "sudo ufw default deny incoming (step 6)"; fi
  if grep -qE '^(22/tcp|OpenSSH).*ALLOW' <<<"$ufw_out"; then pass "ufw allows SSH"; else bad "ufw does not allow SSH" "sudo ufw allow OpenSSH (step 6)"; fi
fi

# Repository
if [ -d "${HOME}/sre-otel-observability-lab/configs" ]; then pass "lab repository is in ~/sre-otel-observability-lab"; else bad "lab repository not found in ~/sre-otel-observability-lab" "git clone it (step 7)"; fi

# CA
ca=/usr/local/share/ca-certificates/sre-lab-ca.crt
if [ -f "$ca" ] && openssl x509 -in "$ca" -noout -subject 2>/dev/null | grep -q 'SRE Lab Root CA'; then
  pass "lab CA certificate is installed ($(openssl x509 -in "$ca" -noout -enddate | sed 's/notAfter=/valid until /'))"
  if [ -f /etc/ssl/certs/ca-certificates.crt ] && grep -qF "$(sed -n '2p' "$ca")" /etc/ssl/certs/ca-certificates.crt; then
    pass "lab CA is in the system trust store"
  else
    bad "lab CA is not in the system trust store" "sudo update-ca-certificates (step 8)"
  fi
else
  bad "lab CA certificate not found at ${ca}" "step 8"
fi
if [ "$host" = obs-vm ]; then
  perms="$(sudo -n stat -c '%a %U' /root/sre-lab-ca/ca.key 2>/dev/null || true)"
  if [ "$perms" = "600 root" ]; then pass "CA private key is root-only (600)"; else bad "CA private key: '${perms:-not found}'" "it must be /root/sre-lab-ca/ca.key, mode 600, owner root (step 8)"; fi
fi

echo ""
echo "Result: ${ok} OK, ${fail} FAIL"
[ "$fail" -eq 0 ]
