#!/usr/bin/env bash
#
# Install and start the services in services/. Idempotent: safe to re-run.
#
# What it does, per service:
#   - preflight checks (rootless podman + user systemd), and creates the
#     AI-network if it does not exist
#   - enables user lingering (so services run without an active login and start
#     on boot) and the podman user socket
#   - creates the host directories the quadlet's Volume= lines point at
#   - renders the quadlet with this repo's absolute path and installs it into
#     ~/.config/containers/systemd/
#   - daemon-reload + (re)start, then reports status
#
# Adding a service means adding services/<name>/<name>.container. This script
# reads the rest out of that file and needs no edit.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/setup.sh [--dry-run] [service...] [-h|--help]

Install and start services as rootless podman containers managed by systemd
user quadlets. With no service named, does every service in services/.

Each service reads services/<name>/<name>.env for per-machine tuning, copied
from <name>.env.example on first run if missing.

Options:
  --dry-run   Show what would be done, without changing anything.
  -h, --help  Show this help and exit.

Examples:
  scripts/setup.sh                 # all services
  scripts/setup.sh ollama          # just one
  scripts/setup.sh --dry-run       # preview everything
EOF
}

DRY=0
SERVICES=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY=1 ;;
    -*) printf 'Unknown option: %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
    *) SERVICES+=("$1") ;;
  esac
  shift
done

# Repo root = this script's parent directory (resolve symlinks with -P).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SERVICES_DIR="$REPO_DIR/services"
QUADLET_DST_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY" -eq 1 ]; then printf '\033[1;36m[dry-run]\033[0m %s\n' "$*"; else "$@"; fi; }

if [ "$DRY" -eq 1 ]; then say "Dry run — no changes will be made."; fi

# 1) Preflight ---------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || die "Do not run as root — this is a rootless, user-scope setup."
command -v podman    >/dev/null 2>&1 || die "'podman' not found in PATH."
command -v systemctl >/dev/null 2>&1 || die "'systemctl' not found (user systemd is required)."
[ -d "$SERVICES_DIR" ] || die "No services directory: $SERVICES_DIR"

# A private range, clear of podman's default 10.88.0.0/16; override it where
# another network on the host already uses it.
AI_NETWORK_SUBNET="${AI_NETWORK_SUBNET:-10.89.21.0/24}"
if ! podman network exists AI-network; then
  say "Creating podman network AI-network ($AI_NETWORK_SUBNET)"
  run podman network create --subnet "$AI_NETWORK_SUBNET" AI-network
else
  subnets=$(podman network inspect AI-network --format '{{range .Subnets}}{{.Subnet}} {{end}}')
  case " $subnets " in
    *" $AI_NETWORK_SUBNET "*) ;;
    *) warn "AI-network uses ${subnets% }, not $AI_NETWORK_SUBNET — see README \"Prerequisites\"." ;;
  esac
fi

# No service named -> every directory under services/ that has a quadlet.
if [ "${#SERVICES[@]}" -eq 0 ]; then
  for d in "$SERVICES_DIR"/*/; do
    name=$(basename "$d")
    [ -f "$d/$name.container" ] && SERVICES+=("$name")
  done
  [ "${#SERVICES[@]}" -gt 0 ] || die "No services found in $SERVICES_DIR"
fi

# 2) Host-wide prerequisites, once ------------------------------------------
if [ "$(loginctl show-user "$USER" --property=Linger --value 2>/dev/null || echo no)" != "yes" ]; then
  say "Enabling lingering for '$USER'…"
  run loginctl enable-linger "$USER" \
    || warn "Could not enable lingering. Run manually: sudo loginctl enable-linger $USER"
fi

run systemctl --user enable --now podman.socket \
  || warn "Could not enable podman.socket — check: systemctl --user status podman.socket"

# 3) Per service --------------------------------------------------------------
for name in "${SERVICES[@]}"; do
  SERVICE_DIR="$SERVICES_DIR/$name"
  QUADLET_SRC="$SERVICE_DIR/$name.container"
  QUADLET_DST="$QUADLET_DST_DIR/$name.container"
  ENV_FILE="$SERVICE_DIR/$name.env"
  ENV_EXAMPLE="$ENV_FILE.example"

  [ -f "$QUADLET_SRC" ] || die "Quadlet template missing: $QUADLET_SRC"
  echo
  say "── $name ──"

  # Per-machine tuning (not secret, gitignored because it is VRAM/RAM-dependent).
  if [ -f "$ENV_EXAMPLE" ] && [ ! -f "$ENV_FILE" ]; then
    warn "$name.env is missing — copying defaults from $name.env.example."
    run cp "$ENV_EXAMPLE" "$ENV_FILE"
  fi

  # The host side of every Volume= line, so a new service's directories appear
  # without this script knowing what they are called.
  while IFS= read -r vol; do
    run mkdir -p "$vol"
  done < <(sed -n 's/^Volume=__SERVICE_DIR__\/\([^:]*\):.*/\1/p' "$QUADLET_SRC" \
             | while read -r rel; do printf '%s/%s\n' "$SERVICE_DIR" "$rel"; done)

  say "Installing quadlet -> $QUADLET_DST"
  if [ "$DRY" -eq 1 ]; then
    printf '\033[1;36m[dry-run]\033[0m render %s (__SERVICE_DIR__=%s) -> %s\n' \
      "$QUADLET_SRC" "$SERVICE_DIR" "$QUADLET_DST"
  else
    mkdir -p "$QUADLET_DST_DIR"
    sed "s#__SERVICE_DIR__#${SERVICE_DIR}#g" "$QUADLET_SRC" > "$QUADLET_DST"
  fi
done

# 4) Reload systemd + (re)start ----------------------------------------------
run systemctl --user daemon-reload

for name in "${SERVICES[@]}"; do
  say "Starting $name.service"
  run systemctl --user restart "$name.service"
done

if [ "$DRY" -eq 1 ]; then
  echo
  say "Dry run complete. Re-run without --dry-run to apply."
  exit 0
fi

# 5) Verify --------------------------------------------------------------------
sleep 5
failed=0
for name in "${SERVICES[@]}"; do
  if systemctl --user is-active --quiet "$name.service"; then
    say "$name.service is active."
  else
    warn "$name.service is not active. Status:"
    systemctl --user --no-pager status "$name.service" || true
    failed=1
  fi
done
[ "$failed" -eq 0 ] || die "One or more services failed to start. Check the status above."

echo
say "Done. Check what is listening with: scripts/status.sh"
