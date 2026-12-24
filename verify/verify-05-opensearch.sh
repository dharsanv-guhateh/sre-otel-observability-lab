#!/usr/bin/env bash
# verify-05-opensearch.sh - checks Module 05 (OpenSearch with TLS and users).
# Needs the admin password: from OS_ADMIN_PW, or it asks.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 05 checks (OpenSearch)"

check_var OS_PORT "step 1"; check_var OS_TRANSPORT_PORT "step 1"; OS_PORT="${OS_PORT:-9200}"
if dpkg -s opensearch >/dev/null 2>&1; then pass "opensearch $(dpkg-query -W -f='${Version}' opensearch) installed"; else bad "opensearch is not installed" "step 3"; fi
check_hold opensearch
mmc="$(sysctl -n vm.max_map_count 2>/dev/null || echo 0)"
if [ "$mmc" -ge 262144 ]; then pass "vm.max_map_count = ${mmc}"; else bad "vm.max_map_count = ${mmc}" "sudo sysctl -p /etc/sysctl.d/60-opensearch.conf (step 2)"; fi

# CA and certificates
check_file /root/sre-lab-ca/ca.key "600 root:root" "step 4"
if [ -f /usr/local/share/ca-certificates/sre-lab-ca.crt ] && grep -q "$(sed -n 2p /usr/local/share/ca-certificates/sre-lab-ca.crt)" /etc/ssl/certs/ca-certificates.crt; then
  pass "lab CA is in the system trust store"; else bad "lab CA is not trusted" "step 4"; fi
check_file /etc/opensearch/certs/node-key.pem "640 root:opensearch" "step 5"
check_file /etc/opensearch/certs/admin-key.pem "600 root:root" "step 5"
for f in esnode.pem kirk.pem root-ca.pem; do
  if sudo test -e "/etc/opensearch/$f"; then bad "demo file /etc/opensearch/$f is still there" "step 6"; else pass "demo file $f removed"; fi
done
if sudo openssl verify -CAfile /etc/opensearch/certs/ca.pem /etc/opensearch/certs/node.pem >/dev/null 2>&1; then pass "node certificate is signed by the lab CA"; else bad "node certificate does not verify" "step 5"; fi

# Service
check_service opensearch "step 8"
if [ "$(systemctl is-active opensearch-performance-analyzer 2>/dev/null)" != active ]; then pass "Performance Analyzer is off"; else bad "Performance Analyzer runs" "sudo systemctl disable --now opensearch-performance-analyzer"; fi
check_local_port "$OS_PORT"
check_http "HTTPS without login" "https://localhost:${OS_PORT}" 401
c="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://localhost:${OS_PORT}")"
if [ "$c" = 000 ] || [ "$c" = 400 ]; then pass "plain HTTP is refused"; else bad "plain HTTP answers ${c}" "plugins.security.ssl.http.enabled: true"; fi
if [ "$(curl -s -o /dev/null -w '%{ssl_verify_result}' "https://localhost:${OS_PORT}")" = 0 ]; then
  pass "curl trusts the certificate (no -k needed)"; else bad "curl does not trust the certificate" "lab CA in the trust store, SAN localhost (steps 4-5)"; fi

# Admin
code="$(os_curl /_plugins/_security/authinfo -o /dev/null -w '%{http_code}')"
if [ "$code" != 200 ]; then bad "admin login -> HTTP ${code}" "wrong password? (step 7)"; result; exit; fi
pass "admin can sign in"
users="$(os_curl /_plugins/_security/api/internalusers | jq -r 'keys[]' | sort | tr '\n' ' ')"
for u in kibanaserver logstash readall snapshotrestore anomalyadmin kibanaro; do
  if grep -qw "$u" <<<"$users"; then bad "demo user ${u} exists" "step 7"; fi
done
pass "users: ${users}"
health="$(os_curl /_cluster/health | jq -r .status)"
if [ "$health" = green ] || [ "$health" = yellow ]; then pass "cluster health ${health} (yellow is normal for one node)"; else bad "cluster health ${health}" "/var/log/opensearch/sre-lab.log"; fi
heap="$(os_curl '/_nodes/stats/jvm' | jq -r '[.nodes[].jvm.mem.heap_max_in_bytes][0] / 1048576 | floor')"
if [ "${heap:-0}" -le 1100 ] && [ "${heap:-0}" -ge 900 ]; then pass "heap ${heap} MB"; else bad "heap ${heap} MB, expected 1024" "heap.options (step 6)"; fi

# Grafana's user
if grep -qw grafana <<<"$users"; then pass "user grafana exists"; else bad "user grafana missing" "step 11"; fi
if [ "$(os_curl /_plugins/_security/api/rolesmapping/sre_logs_reader | jq -r '.sre_logs_reader.users | index("grafana")')" != null ]; then pass "grafana has role sre_logs_reader"; else bad "grafana is not mapped to sre_logs_reader" "step 11"; fi
check_file /etc/grafana/provisioning/datasources/opensearch.yaml "640 root:grafana" "step 11"
if sudo test -d /var/lib/grafana/plugins/grafana-opensearch-datasource; then pass "Grafana OpenSearch plugin installed"; else bad "Grafana OpenSearch plugin missing" "step 11"; fi
result
