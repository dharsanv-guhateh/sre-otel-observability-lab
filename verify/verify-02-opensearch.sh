#!/usr/bin/env bash
# verify-02-opensearch.sh - checks Module 02 (OpenSearch with TLS and users) on obs-vm.
# It only reads; it changes nothing. It needs the admin password: from OS_ADMIN_PW, or it asks.
set -uo pipefail

ok=0; fail=0
pass() { printf '  [ OK ] %s\n' "$1"; ok=$((ok + 1)); }
bad()  { printf '  [FAIL] %s\n         -> %s\n' "$1" "$2"; fail=$((fail + 1)); }

URL="https://obs-vm:9200"
echo "=== Module 02 checks (OpenSearch) on $(hostname) ==="
if [ "$(hostname)" != obs-vm ]; then echo "Run this on obs-vm."; exit 1; fi

if [ -z "${OS_ADMIN_PW:-}" ]; then
  read -rsp 'OpenSearch admin password: ' OS_ADMIN_PW; echo
fi
# curl reads the login from a file descriptor, so the password is not on its command line.
auth() { curl -s --netrc-file <(printf 'machine obs-vm login admin password %s\n' "$OS_ADMIN_PW") "$@"; }

# Package and service
if dpkg -s opensearch >/dev/null 2>&1; then
  pass "opensearch $(dpkg-query -W -f='${Version}' opensearch) installed"
else
  bad "opensearch is not installed" "step 2"
fi
if apt-mark showhold | grep -qx opensearch; then pass "package is on hold (no surprise upgrades)"; else bad "package is not on hold" "sudo apt-mark hold opensearch (step 2)"; fi
if [ "$(systemctl is-enabled opensearch 2>/dev/null)" = enabled ]; then pass "service is enabled at boot"; else bad "service is not enabled" "sudo systemctl enable opensearch (step 6)"; fi
if [ "$(systemctl is-active opensearch 2>/dev/null)" = active ]; then pass "service is running"; else bad "service is not running" "sudo journalctl -u opensearch -n 50; /var/log/opensearch/sre-lab.log (step 6)"; fi
if [ "$(systemctl is-enabled opensearch-performance-analyzer 2>/dev/null)" != enabled ] \
   && [ "$(systemctl is-active opensearch-performance-analyzer 2>/dev/null)" != active ]; then
  pass "Performance Analyzer agent is off"
else
  bad "Performance Analyzer agent is on" "sudo systemctl disable --now opensearch-performance-analyzer (step 6)"
fi

# Kernel setting
mmc="$(sysctl -n vm.max_map_count 2>/dev/null || echo 0)"
if [ "$mmc" -ge 262144 ]; then pass "vm.max_map_count = ${mmc}"; else bad "vm.max_map_count = ${mmc}" "sudo sysctl -p /etc/sysctl.d/60-opensearch.conf (step 1)"; fi
if [ -f /etc/sysctl.d/60-opensearch.conf ]; then pass "kernel settings persist in /etc/sysctl.d/60-opensearch.conf"; else bad "/etc/sysctl.d/60-opensearch.conf missing" "step 1"; fi

# Demo setup removed
demo=""
for f in esnode.pem esnode-key.pem kirk.pem kirk-key.pem root-ca.pem; do
  sudo -n test -e "/etc/opensearch/$f" && demo+="$f "
done
if [ -z "$demo" ]; then pass "demo certificates removed"; else bad "demo certificates still there: ${demo}" "step 4"; fi
if sudo -n grep -q 'allow_unsafe_democertificates: *true' /etc/opensearch/opensearch.yml 2>/dev/null; then
  bad "opensearch.yml still allows demo certificates" "install the lab opensearch.yml (step 4)"
else
  pass "opensearch.yml does not allow demo certificates"
fi

# Certificate files and permissions
perm() { sudo -n stat -c '%a %U:%G' "$1" 2>/dev/null || echo missing; }
for spec in "node.pem:640 root:opensearch" "node-key.pem:640 root:opensearch" "ca.pem:640 root:opensearch" \
            "admin.pem:600 root:root" "admin-key.pem:600 root:root"; do
  f="${spec%%:*}"; want="${spec#*:}"; got="$(perm "/etc/opensearch/certs/$f")"
  if [ "$got" = "$want" ]; then pass "certs/${f} is ${got}"; else bad "certs/${f} is '${got}', expected '${want}'" "step 3"; fi
done

# TLS as a client sees it
cert="$(openssl s_client -connect obs-vm:9200 -servername obs-vm </dev/null 2>/dev/null | openssl x509 -noout -subject -issuer -ext subjectAltName -nameopt RFC2253 2>/dev/null)"
if grep -q 'issuer=CN=SRE Lab Root CA' <<<"$cert"; then pass "HTTPS certificate is signed by the lab CA"; else bad "HTTPS certificate is not from the lab CA" "steps 3-4; got: $(grep issuer <<<"$cert")"; fi
if grep -q 'subject=CN=obs-vm' <<<"$cert"; then pass "HTTPS certificate subject is CN=obs-vm"; else bad "HTTPS certificate subject is wrong" "step 3"; fi
if grep -q 'DNS:obs-vm' <<<"$cert" && grep -q 'DNS:localhost' <<<"$cert"; then pass "certificate is valid for obs-vm and localhost"; else bad "certificate SANs are missing names" "step 3"; fi
if curl -s -o /dev/null "$URL"; then pass "the system trusts the certificate (curl without --cacert)"; else bad "TLS check failed for ${URL}" "is the lab CA in the trust store (Module 01, step 8)?"; fi

# Authentication
code="$(curl -s -o /dev/null -w '%{http_code}' "$URL")"
if [ "$code" = 401 ]; then pass "anonymous request gets 401"; else bad "anonymous request gets HTTP ${code}" "the security plugin must be on (step 4)"; fi
code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://obs-vm:9200 2>/dev/null || true)"
if [ "$code" = 000 ]; then pass "plain HTTP is refused"; else bad "plain HTTP answers on 9200 (HTTP ${code})" "plugins.security.ssl.http.enabled must be true (step 4)"; fi
code="$(auth -o /dev/null -w '%{http_code}' "$URL")"
if [ "$code" = 200 ]; then
  pass "admin login works"
else
  bad "admin login gets HTTP ${code}" "wrong password, or internal_users.yml was not loaded (steps 5-6)"
  echo "  (skipping the checks that need the admin login)"
  echo ""; echo "Result: ${ok} OK, ${fail} FAIL"; exit 1
fi

users="$(auth "$URL/_plugins/_security/api/internalusers" | jq -r 'keys[]' 2>/dev/null | tr '\n' ' ')"
if [ "${users% }" = "admin" ]; then
  pass "only the admin user exists"
else
  extra="$(tr ' ' '\n' <<<"$users" | grep -vE '^(admin|grafana|jaeger|otel-collector)?$' | tr '\n' ' ')"
  if [ -z "$extra" ] && [ -n "$users" ]; then pass "users: ${users}(no demo users)"; else bad "users: ${users:-none}" "demo users still exist: install the lab internal_users.yml before the first start, or load it with securityadmin.sh (steps 5, 8)"; fi
fi

# Cluster state
health="$(auth "$URL/_cluster/health" | jq -r '.status // empty' 2>/dev/null)"
case "$health" in
  green)  pass "cluster health is green" ;;
  yellow) pass "cluster health is yellow (normal on one node once indices with replicas exist)" ;;
  *)      bad "cluster health is '${health:-unknown}'" "sudo tail -n 50 /var/log/opensearch/sre-lab.log" ;;
esac
heap="$(auth "$URL/_nodes/stats/jvm" | jq -r '[.nodes[].jvm.mem.heap_max_in_bytes][0] // 0' 2>/dev/null)"
if [ "${heap:-0}" -ge 2000000000 ] && [ "${heap:-0}" -le 2200000000 ]; then pass "JVM heap is 2 GB"; else bad "JVM heap is ${heap:-?} bytes" "install configs/opensearch/heap.options (step 4)"; fi
name="$(auth "$URL" | jq -r '.cluster_name // empty' 2>/dev/null)"
if [ "$name" = sre-lab ]; then pass "cluster name is sre-lab"; else bad "cluster name is '${name}'" "install the lab opensearch.yml (step 4)"; fi

echo ""
echo "Result: ${ok} OK, ${fail} FAIL"
[ "$fail" -eq 0 ]
