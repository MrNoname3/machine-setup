#!/usr/bin/env bash
# Show each service's systemd state, container and published ports.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SERVICES_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)/services"

names=("$@")
if [ "${#names[@]}" -eq 0 ]; then
  for d in "$SERVICES_DIR"/*/; do
    n=$(basename "$d")
    [ -f "$d/$n.container" ] && names+=("$n")
  done
fi

for n in "${names[@]}"; do
  printf '\033[1;32m==>\033[0m %-10s %s\n' "$n" "$(systemctl --user is-active "$n.service" 2>/dev/null || echo unknown)"
done
echo
podman ps --filter label=ai-stack.service --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'
