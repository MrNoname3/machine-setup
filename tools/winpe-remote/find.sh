#!/usr/bin/env bash
#
# find.sh [a.b.c]
#
# Prints the address of the machine booted from the winpe-remote ISO, found by
# the SSH host key build.sh baked in (scripts/find-by-host-key.sh).
#
#   ssh -o HostName="$(./find.sh)" winpe
#
set -euo pipefail
exec "$(dirname "$(readlink -f "$0")")/../../scripts/find-by-host-key.sh" \
  "${WR_STATE:-${HOME}/.local/state/winpe-remote}/known_hosts" "$@"
