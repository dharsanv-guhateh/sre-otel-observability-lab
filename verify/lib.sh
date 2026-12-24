# verify/lib.sh - shared by the verify-NN scripts. They only read; they change nothing.
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../bin/lab-env.sh"
ok=0; fail=0; warns=0
pass() { printf '  [ OK ] %s\n' "$1"; ok=$((ok + 1)); }
bad()  { printf '  [FAIL] %s\n         -> %s\n' "$1" "$2"; fail=$((fail + 1)); }
warn() { printf '  [WARN] %s\n         -> %s\n' "$1" "$2"; warns=$((warns + 1)); }
title() { echo "=== $1 on $(hostname) ==="; }
result() { echo ""; echo "Result: ${ok} OK, ${fail} FAIL, ${warns} WARN"; [ "$fail" -eq 0 ]; }

# check_var NAME STEP: the variable is set in ~/sre-lab.env
check_var() { if [ -n "${!1:-}" ]; then pass "$1=${!1} (in ~/sre-lab.env)"; else bad "$1 is not set" "choose_port, $2"; fi; }
# check_service UNIT STEP: enabled at boot and running
check_service() {
  if [ "$(systemctl is-enabled "$1" 2>/dev/null)" = enabled ]; then pass "$1 is enabled at boot"; else bad "$1 is not enabled" "sudo systemctl enable $1 ($2)"; fi
  if [ "$(systemctl is-active "$1" 2>/dev/null)" = active ]; then pass "$1 is running"; else bad "$1 is not running" "sudo journalctl -u $1 -n 50 ($2)"; fi
}
# check_local_port PORT [ALSO_ADDR]: something listens, and only on 127.0.0.1 (and ALSO_ADDR, if given)
check_local_port() {
  local l allowed='127\.0\.0\.1|\[::ffff:127\.0\.0\.1\]' where="127.0.0.1"
  [ -n "${2:-}" ] && allowed="${allowed}|${2//./\\.}" && where="127.0.0.1 and $2"
  l="$(ss -ltnH "sport = :$1" | awk '{print $4}' | sort -u | tr '\n' ' ')"
  if [ -z "$l" ]; then bad "nothing listens on port $1" "is the service running?"
  elif grep -qvE "^(${allowed}):" <<<"$(tr ' ' '\n' <<<"$l" | sed '/^$/d')"; then bad "port $1 listens on: ${l}" "it must listen on ${where} only"
  else pass "port $1 listens on ${where} only"; fi
}
# check_http NAME URL EXPECTED-CODE
check_http() {
  local c; c="$(curl -s -k -m 10 -o /dev/null -w '%{http_code}' "$2")"
  if [ "$c" = "$3" ]; then pass "$1: $2 -> $c"; else bad "$1: $2 -> $c (expected $3)" "check the service and its journal"; fi
}
# check_file PATH "MODE OWNER:GROUP" STEP
check_file() {
  local p; p="$(sudo stat -c '%a %U:%G' "$1" 2>/dev/null || echo missing)"
  if [ "$p" = "$2" ]; then pass "$1 is $2"; else bad "$1 is '${p}', expected '$2'" "$3"; fi
}
# check_hold PACKAGE
check_hold() { if apt-mark showhold | grep -qx "$1"; then pass "package $1 is on hold"; else bad "package $1 is not on hold" "sudo apt-mark hold $1"; fi; }
# prom_query QUERY: the first value, or nothing
prom_query() { curl -s "http://localhost:${PROM_PORT}/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[0].value[1] // empty'; }
