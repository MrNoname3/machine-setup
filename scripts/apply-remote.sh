#!/usr/bin/env bash
# Apply the playbook on another machine from this one. The sudo password is
# asked here, in a desktop dialog, and reaches the host's Ansible through a
# FIFO in its runtime directory, never a file. HOST is the inventory name and
# its SSH alias; the host runs its own checkout, so pull there first.
#
#   ./scripts/apply-remote.sh HOST [ansible-playbook args...]
set -euo pipefail

if [[ -e /.flatpak-info ]]; then
  exec flatpak-spawn --host --directory="$(dirname "$(realpath "$0")")/.." "$(realpath "$0")" "$@"
fi
cd "$(dirname "$0")/.."
[[ $# -ge 1 ]] || { echo "usage: $0 HOST [ansible-playbook args...]" >&2; exit 1; }
host=$1; shift

# The password is on the remote shell's stdin: fd 3 hands it to a writer into
# the FIFO, and everything else gets an empty stdin, as a run without a
# terminal expects.
remote=$(cat <<'SH'
exec 3<&0 </dev/null
fifo=$(mktemp -u "${XDG_RUNTIME_DIR:-/tmp}/become.XXXXXX")
mkfifo -m 600 "${fifo}"
cat <&3 >"${fifo}" &
writer=$!
trap 'kill "${writer}" 2>/dev/null; rm -f "${fifo}"' EXIT
cd ~/Projects/machine-setup
./scripts/apply.sh "$@" --become-password-file "${fifo}"
SH
)
# The command line is built here on purpose, quoted for the remote shell.
# shellcheck disable=SC2029
scripts/sudo-askpass.sh "${host}" | ssh "${host}" "bash -c $(printf '%q' "${remote}") apply-remote $(printf '%q ' "${host}" "$@")"
