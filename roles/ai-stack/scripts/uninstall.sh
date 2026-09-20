#!/usr/bin/env bash
#
# Stop and remove services installed by setup.sh.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/uninstall.sh [--purge] [service...] [-h|--help]

Stop and remove services (service + quadlet + container). With no service
named, does every service in services/.

Options:
  --purge     Also delete each service's state directories — pulled models and
              downloaded backends are lost (gigabytes; re-downloaded on next
              use). The <name>.env tuning file is kept.
  -h, --help  Show this help and exit.

Examples:
  scripts/uninstall.sh              # all services, keep their state
  scripts/uninstall.sh localai      # just one
  scripts/uninstall.sh --purge      # all, and delete their models too
EOF
}

PURGE=0
SERVICES=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --purge)   PURGE=1 ;;
    -*) printf 'Unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
    *) SERVICES+=("$1") ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SERVICES_DIR="$REPO_DIR/services"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"

say() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }

if [ "${#SERVICES[@]}" -eq 0 ]; then
  for d in "$SERVICES_DIR"/*/; do
    name=$(basename "$d")
    [ -f "$d/$name.container" ] && SERVICES+=("$name")
  done
fi

for name in "${SERVICES[@]}"; do
  say "Stopping $name.service…"
  systemctl --user stop "$name.service" 2>/dev/null || true

  say "Removing quadlet: $QUADLET_DST_DIR/$name.container"
  rm -f "$QUADLET_DST_DIR/$name.container"
  podman rm -f "$name" 2>/dev/null || true

  if [ "$PURGE" -eq 1 ]; then
    SERVICE_DIR="$SERVICES_DIR/$name"
    # The same Volume= lines setup.sh creates, emptied rather than removed so a
    # later setup.sh finds the layout it expects.
    while IFS= read -r rel; do
      dir="$SERVICE_DIR/$rel"
      say "--purge: emptying $dir"
      rm -rf "${dir:?}"
      mkdir -p "$dir"
      touch "$dir/.gitkeep"
    done < <(sed -n 's/^Volume=__SERVICE_DIR__\/\([^:]*\):.*/\1/p' "$SERVICE_DIR/$name.container")
  fi
done

systemctl --user daemon-reload
say "Done."
