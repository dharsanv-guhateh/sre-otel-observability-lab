#!/usr/bin/env bash
# bin/lab-env.sh - load it at the start of every module:
#
#     source "$LAB_DIR/bin/lab-env.sh"
#
# LAB_DIR is the folder you cloned the lab into (Module 01 saves it in ~/.bashrc). This file finds
# it by itself from its own location, so the lab works in any folder.
#
# It loads the tool versions (versions.env in the lab) and your choices (ports, in ~/sre-lab.env),
# and adds a few small helpers. Read it: it installs nothing and changes nothing except ~/sre-lab.env.

LAB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export LAB_DIR
LAB_ENV_FILE="${HOME}/sre-lab.env"
touch "$LAB_ENV_FILE"
set -a
# shellcheck disable=SC1090,SC1091
. "${LAB_DIR}/versions.env"
# shellcheck disable=SC1090
. "$LAB_ENV_FILE"
set +a

# port_free PORT: true if nothing listens on that TCP port.
port_free() { [ -z "$(ss -ltnH "sport = :$1")" ]; }

# port_owner PORT: which program listens on PORT (needs sudo to see other users' programs).
port_owner() { sudo ss -ltnpH "sport = :$1" | grep -o 'users:(("[^"]*",pid=[0-9]*' | head -n 1 | sed 's/users:(("//; s/",pid=/ (pid /; s/$/)/'; }

# save_var NAME VALUE: stores NAME=VALUE in ~/sre-lab.env (replacing an older value).
save_var() {
  sed -i "/^$1=/d" "$LAB_ENV_FILE"
  echo "$1=$2" >> "$LAB_ENV_FILE"
  export "$1=$2"
}

# choose_port NAME DEFAULT: if NAME was chosen before, keep it. Otherwise take DEFAULT, or the next
# free port if DEFAULT is busy (or already given to another tool), and save it in ~/sre-lab.env.
choose_port() {
  local name="$1" port="$2"
  if [ -n "${!name:-}" ]; then
    printf '  %-22s %s (chosen earlier)\n' "$name" "${!name}"
    return 0
  fi
  while ! port_free "$port" || grep -q "^[A-Z_]*PORT=${port}\$" "$LAB_ENV_FILE"; do
    if port_free "$port"; then
      echo "  port ${port} is already given to another tool in ~/sre-lab.env"
    else
      echo "  port ${port} is in use by $(port_owner "$port" || echo 'another program')"
    fi
    port=$((port + 1))
  done
  save_var "$name" "$port"
  printf '  %-22s %s\n' "$name" "$port"
}

# render TEMPLATE: prints the template with every @NAME@ replaced by NAME's value from versions.env
# or ~/sre-lab.env. Fails if a @NAME@ is left (a port not chosen yet).
render() {
  local script out
  script="$(sed -n 's/^\([A-Z_][A-Z0-9_]*\)=\(.*\)$/s|@\1@|\2|g/p' "${LAB_DIR}/versions.env" "$LAB_ENV_FILE")"
  out="$(sed "$script" "$1")" || return 1
  if grep -qE '@[A-Z_][A-Z0-9_]*@' <<<"$out"; then
    echo "render: $1 still contains $(grep -oE '@[A-Z_][A-Z0-9_]*@' <<<"$out" | sort -u | tr '\n' ' ')" >&2
    return 1
  fi
  printf '%s\n' "$out"
}

# wait_http URL [SECONDS]: waits until URL answers with any HTTP status (default: 120 seconds).
wait_http() {
  local url="$1" max="${2:-120}" i
  for ((i = 0; i < max; i += 3)); do
    if [ "$(curl -s -k -o /dev/null -w '%{http_code}' "$url")" != 000 ]; then return 0; fi
    sleep 3
  done
  echo "wait_http: no answer from ${url} after ${max}s" >&2
  return 1
}

# os_curl PATH [curl options]: calls OpenSearch as admin. curl reads the login from a file
# descriptor, so the password is never on a command line (visible in ps) or in your history.
os_curl() {
  if [ -z "${OS_ADMIN_PW:-}" ]; then read -rsp 'OpenSearch admin password: ' OS_ADMIN_PW; echo; export OS_ADMIN_PW; fi
  local path="$1"; shift
  curl -s --netrc-file <(printf 'machine localhost login admin password %s\n' "$OS_ADMIN_PW") \
    "$@" "https://localhost:${OS_PORT}${path}"
}

# grafana_curl PATH [curl options]: calls the Grafana API as admin, the same way.
grafana_curl() {
  if [ -z "${GF_ADMIN_PW:-}" ]; then read -rsp 'Grafana admin password: ' GF_ADMIN_PW; echo; export GF_ADMIN_PW; fi
  local path="$1"; shift
  curl -s --netrc-file <(printf 'machine localhost login admin password %s\n' "$GF_ADMIN_PW") \
    "$@" "http://localhost:${GRAFANA_PORT}${path}"
}

# demo_compose ARGS: docker compose for the OpenTelemetry Demo, with the right files.
# DEMO_MODE=minimal (default, ~3 GB) or full (adds Kafka and two services, ~6 GB), in ~/sre-lab.env.
# Module 08 adds the lab's own compose file (the route from the demo to this machine).
DEMO_DIR="${HOME}/opentelemetry-demo"
demo_compose() {
  local files=(-f compose.yaml)
  [ "${DEMO_MODE:-minimal}" = full ] && files+=(-f compose.full.yaml)
  files+=(-f compose.extras.yaml)
  [ -f "${DEMO_DIR}/compose.sre-lab.yaml" ] && files+=(-f compose.sre-lab.yaml)
  (cd "$DEMO_DIR" && sudo docker compose --env-file .env --env-file .env.override "${files[@]}" "$@")
}

# lab_urls: every tool of the lab, its URL, and whether it answers right now.
lab_urls() {
  local name url code
  while read -r name url; do
    [ -n "$url" ] || continue
    code="$(curl -s -k -m 3 -o /dev/null -w '%{http_code}' "$url")"
    [ "$code" = 000 ] && code="not running"
    printf '  %-16s %-40s %s\n' "$name" "$url" "$code"
  done <<EOF
Shop ${SHOP_PORT:+http://localhost:${SHOP_PORT}/}
Load-generator ${SHOP_PORT:+http://localhost:${SHOP_PORT}/loadgen/}
Feature-flags ${SHOP_PORT:+http://localhost:${SHOP_PORT}/feature/}
Prometheus ${PROM_PORT:+http://localhost:${PROM_PORT}}
Grafana ${GRAFANA_PORT:+http://localhost:${GRAFANA_PORT}}
OpenSearch ${OS_PORT:+https://localhost:${OS_PORT}}
Jaeger ${JAEGER_UI_PORT:+http://localhost:${JAEGER_UI_PORT}}
EOF
}
