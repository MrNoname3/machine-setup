#!/usr/bin/env bash
#
# Wait, for at most a minute, until a hostname (the one argument) resolves:
# the registry's before the runner's image is pulled, the forge's before every
# start of the runner.
#
# At boot a user service can start before the host's network is up; Podman 5
# waits for it, Podman 4 does not. The pull would then fail and keep the runner
# from starting; the runner itself would retry, but only every 30 seconds, and
# with a warning in the log at every boot.
#
set -euo pipefail

host="${1:-}"
TIMEOUT=60
[[ -n "${host}" ]] || exit 0

while ! getent hosts "${host}" >/dev/null; do
  if [[ "${SECONDS}" -ge "${TIMEOUT}" ]]; then
    printf '%s does not resolve after %ss; starting the runner anyway.\n' "${host}" "${TIMEOUT}" >&2
    exit 0
  fi
  sleep 1
done
