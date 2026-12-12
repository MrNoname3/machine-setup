#!/usr/bin/env bash
# Follow one service's logs.  Usage: logs.sh [service] [tail-lines]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SERVICES_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)/services"

name="${1:-}"
if [ -z "$name" ]; then
  # Only guess when there is nothing to guess between.
  mapfile -t all < <(for d in "$SERVICES_DIR"/*/; do
    n=$(basename "$d"); [ -f "$d/$n.container" ] && echo "$n"
  done)
  if [ "${#all[@]}" -eq 1 ]; then
    name="${all[0]}"
  else
    printf 'Usage: %s <service> [tail-lines]\nServices: %s\n' "$0" "${all[*]}" >&2
    exit 2
  fi
fi

exec podman logs -f --tail "${2:-50}" "$name"
