#!/usr/bin/env bash
#
# find.sh [a.b.c]
#
# Prints the address of the machine booted from the rescue stick, found by the
# SSH host key build.sh baked in (scripts/find-by-host-key.sh).
#
#   ssh -o HostName="$(./find.sh)" rescue
#
set -euo pipefail
exec "$(dirname "$(readlink -f "$0")")/../../scripts/find-by-host-key.sh" \
  "${RU_STATE:-${HOME}/.local/state/rescue-usb}/known_hosts" "$@"
