#!/usr/bin/env bash
#
# Stop and remove the Ollama server.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/uninstall.sh [--purge] [-h|--help]

Stop and remove the Ollama server (service + quadlet + container).

Options:
  --purge     Also delete data/ — every pulled model is lost (several GB
              each; re-downloaded on next pull) along with ollama's state.
  -h, --help  Show this help and exit.
EOF
}

PURGE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --purge)   PURGE=1 ;;
    *) printf 'Unknown argument: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SERVICE="ollama.service"
QUADLET_DST="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd/ollama.container"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }

say "Stopping $SERVICE…"
systemctl --user stop "$SERVICE" 2>/dev/null || true

say "Removing quadlet: $QUADLET_DST"
rm -f "$QUADLET_DST"
systemctl --user daemon-reload
podman rm -f ollama 2>/dev/null || true

if [ "$PURGE" -eq 1 ]; then
  say "--purge: deleting data/ (every pulled model is lost)."
  rm -rf "${REPO_DIR:?}/data"
  mkdir -p "$REPO_DIR/data"
fi

say "Done."
