#!/usr/bin/env bash
# Apply the playbook with the repo-local toolchain — no system-wide ansible
# needed (or wanted): scripts/ensure-venv.sh bootstraps everything into the
# gitignored .venv/ + .ansible/ on first use.
#
#   ./scripts/apply.sh <inventory-host> [extra ansible-playbook args...]
#
# Examples:
#   ./scripts/apply.sh laptop-acer-aspire-5750g                        # day-to-day
#   ./scripts/apply.sh laptop-acer-aspire-5750g -K                     # sudo password on the terminal
#   ./scripts/apply.sh desktop-ryzen-5950x -e ansible_become=false
#   ./scripts/apply.sh laptop-acer-aspire-5750g --check --diff         # dry run
#   ./scripts/apply.sh laptop-acer-aspire-5750g --tags keyring         # just a tagged role
set -euo pipefail
cd "$(dirname "$0")/.."

[[ $# -ge 1 ]] || { echo "usage: $0 <inventory-host> [ansible-playbook args...]" >&2; exit 1; }
HOST="$1"; shift

./scripts/ensure-venv.sh
export ANSIBLE_COLLECTIONS_PATH="${PWD}/.ansible/collections"

# When sudo wants a password and the arguments do not say how to give it, ask
# in a desktop dialog (scripts/sudo-askpass.sh).
args=()
if [[ " $* " != *" -K "* && " $* " != *" --ask-become-pass "* && " $* " != *" --become-password-file"* \
      && " $* " != *"ansible_become=false"* ]] \
   && [[ -n "${WAYLAND_DISPLAY:-${DISPLAY:-}}" ]] && ! sudo -n true 2>/dev/null; then
  args+=(--become-password-file scripts/sudo-askpass.sh)
  export SUDO_ASKPASS_HOST="${HOST}"
fi

exec .venv/bin/ansible-playbook -c local -l "${HOST}" "${args[@]}" "$@" site.yml
