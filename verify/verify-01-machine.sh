#!/usr/bin/env bash
# verify-01-machine.sh - checks Module 01 (the machine and the lab files).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
title "Module 01 checks (machine)"

. /etc/os-release
if [ "${ID:-}" = ubuntu ]; then pass "Ubuntu ${VERSION_ID}"; else bad "this is ${PRETTY_NAME:-unknown}, not Ubuntu" "the lab is written for Ubuntu"; fi
if [ "$(ps -p 1 -o comm=)" = systemd ]; then pass "systemd is running (PID 1)"; else bad "PID 1 is $(ps -p 1 -o comm=), not systemd" "WSL: /etc/wsl.conf [boot] systemd=true, then wsl --shutdown (step 1)"; fi
mem_gb="$(awk '/MemTotal/ {printf "%d", $2/1024/1024 + 0.5}' /proc/meminfo)"
if [ "$mem_gb" -ge 14 ]; then pass "RAM: ${mem_gb} GB"; elif [ "$mem_gb" -ge 7 ]; then warn "RAM: ${mem_gb} GB" "enough for the demo's minimal mode (about 5-6 GB in total); close other programs"; else bad "RAM: ${mem_gb} GB" "the lab needs about 6 GB; 16 GB recommended"; fi
disk_gb="$(df -BG --output=avail "$HOME" | tail -n 1 | tr -dc 0-9)"
if [ "$disk_gb" -ge 30 ]; then pass "free disk: ${disk_gb} GB"; else warn "free disk: ${disk_gb} GB" "30 GB recommended (container images, OpenSearch, Prometheus)"; fi
for c in curl jq git openssl gpg ss tar; do
  if command -v "$c" >/dev/null; then pass "command $c is installed"; else bad "command $c is missing" "step 2"; fi
done
if git -C "$LAB_DIR" rev-parse --git-dir >/dev/null 2>&1; then pass "lab files in ${LAB_DIR} ($(git -C "$LAB_DIR" log -1 --format=%h))"; else bad "${LAB_DIR} is not a git clone" "step 3"; fi
if grep -qxF "export LAB_DIR=$(printf %q "$LAB_DIR")   # sre-lab" ~/.bashrc && grep -q 'bin/lab-env.sh"   # sre-lab$' ~/.bashrc; then pass "~/.bashrc sets LAB_DIR=${LAB_DIR} and loads the lab helpers"; else bad "~/.bashrc does not set LAB_DIR=${LAB_DIR} or load lab-env.sh" "step 4"; fi
if [ -f /var/run/reboot-required ]; then warn "a reboot is pending" "sudo reboot (WSL: wsl --shutdown)"; fi
result
