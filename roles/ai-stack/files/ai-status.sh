#!/usr/bin/env bash
# Show each AI-stack service's systemd state, container and published ports.
#   Usage: ai-status [service...]
set -euo pipefail

names=("$@")
[[ "${#names[@]}" -gt 0 ]] || names=(ollama localai nginx)

for n in "${names[@]}"; do
  printf '\033[1;32m==>\033[0m %-10s %s\n' "${n}" "$(systemctl --user is-active "${n}.service" 2>/dev/null || echo unknown)"
done
echo
podman ps --filter label=ai-stack.service --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
