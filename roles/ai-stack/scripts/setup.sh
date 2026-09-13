#!/usr/bin/env bash
#
# Install and start the Ollama server. Idempotent: safe to re-run.
#
# What it does:
#   - preflight checks (rootless podman + user systemd + the AI-network)
#   - enables user lingering (so the service runs without an active login and
#     starts on boot) and the podman user socket
#   - renders the quadlet with this repo's absolute path and installs it into
#     ~/.config/containers/systemd/
#   - daemon-reload + (re)start, then reports status
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/setup.sh [--dry-run] [-h|--help]

Install and start Ollama as a rootless podman container managed by a systemd
user quadlet. Reads ollama.env (copied from ollama.env.example on first run
if missing) for per-machine tuning.

Options:
  --dry-run   Show what would be done, without changing anything.
  -h, --help  Show this help and exit.
EOF
}

DRY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY=1 ;;
    *) printf 'Unknown argument: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# Repo root = this script's parent directory (resolve symlinks with -P).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"

UNIT_NAME="ollama.container"
SERVICE="ollama.service"
QUADLET_SRC="$REPO_DIR/$UNIT_NAME"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
QUADLET_DST="$QUADLET_DST_DIR/$UNIT_NAME"
ENV_FILE="$REPO_DIR/ollama.env"
ENV_EXAMPLE="$REPO_DIR/ollama.env.example"
DATA_DIR="$REPO_DIR/data"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" -eq 1 ]; then printf '\033[1;36m[dry-run]\033[0m %s\n' "$*"; else "$@"; fi; }

if [ "$DRY" -eq 1 ]; then say "Dry run — no changes will be made."; fi

# 1) Preflight ---------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || die "Do not run as root — this is a rootless, user-scope setup."
command -v podman    >/dev/null 2>&1 || die "'podman' not found in PATH."
command -v systemctl >/dev/null 2>&1 || die "'systemctl' not found (user systemd is required)."
[ -f "$QUADLET_SRC" ] || die "Quadlet template missing: $QUADLET_SRC"
podman network exists AI-network \
  || die "Podman network 'AI-network' does not exist. Create it first: podman network create AI-network"

# 2) ollama.env (per-machine tuning, not secret) ------------------------------
if [ ! -f "$ENV_FILE" ]; then
  warn "ollama.env is missing — copying defaults from ollama.env.example."
  run cp "$ENV_EXAMPLE" "$ENV_FILE"
fi

# 3) Data dir (holds pulled models + ollama's runtime state) ------------------
run mkdir -p "$DATA_DIR"

# 4) Lingering (run without an active login; start on boot) ------------------
if [ "$(loginctl show-user "$USER" --property=Linger --value 2>/dev/null || echo no)" != "yes" ]; then
  say "Enabling lingering for '$USER'…"
  run loginctl enable-linger "$USER" \
    || warn "Could not enable lingering. Run manually: sudo loginctl enable-linger $USER"
fi

# 5) Podman user socket -------------------------------------------------------
run systemctl --user enable --now podman.socket \
  || warn "Could not enable podman.socket — check: systemctl --user status podman.socket"

# 6) Render + install the quadlet --------------------------------------------
say "Installing quadlet -> $QUADLET_DST"
if [ "$DRY" -eq 1 ]; then
  printf '\033[1;36m[dry-run]\033[0m render %s (__OLLAMA_DIR__=%s) -> %s\n' "$QUADLET_SRC" "$REPO_DIR" "$QUADLET_DST"
else
  mkdir -p "$QUADLET_DST_DIR"
  sed "s#__OLLAMA_DIR__#${REPO_DIR}#g" "$QUADLET_SRC" > "$QUADLET_DST"
fi

# 7) Reload systemd + (re)start ----------------------------------------------
run systemctl --user daemon-reload
say "Starting $SERVICE"
run systemctl --user restart "$SERVICE"

# 8) Verify --------------------------------------------------------------------
if [ "$DRY" -eq 1 ]; then
  say "Dry run complete. Re-run without --dry-run to apply."
  exit 0
fi

sleep 5
if systemctl --user is-active --quiet "$SERVICE"; then
  say "$SERVICE is active."
else
  warn "$SERVICE is not active. Status:"
  systemctl --user --no-pager status "$SERVICE" || true
  die "Server failed to start. Check the logs above."
fi

echo
say "Recent server log:"
podman logs --tail 12 ollama 2>&1 || true
echo
say "Done. Verify with: curl -s http://127.0.0.1:11434/api/version"
