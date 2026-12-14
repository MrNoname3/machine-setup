#!/bin/sh
# Usage: system-updates-snapshot <count> — runs before Mint's automatic upgrade
# (ExecStartPre): takes a Timeshift snapshot when there is something to
# upgrade, and keeps the newest <count> of these snapshots. A failure stops
# the upgrade, as does an upgrade that would remove packages.
set -e
keep=$1
comment="Before automatic upgrade"

# Mint's upgrade script does nothing without this flag; on battery the unit
# does not start at all (ConditionACPower).
[ -e /var/lib/linuxmint/mintupdate-automatic-upgrades-enabled ] || exit 0

options=$(grep -v '^#' /etc/mintupdate-automatic-upgrades.conf 2>/dev/null || :)
# shellcheck disable=SC2086  # one option per word, as Mint's script reads them
updates=$(/usr/bin/mintupdate-cli list --refresh-cache ${options})
if [ -z "${updates}" ]; then
  echo "nothing to upgrade, no snapshot"
  exit 0
fi
echo "${updates}"

# The upgrade runs apt-get install --assume-yes, which removes whatever the new
# versions conflict with, such as a library whose other architecture stays
# behind; such an upgrade is not run.
# shellcheck disable=SC2086  # one option per word, as above
removals=$(/usr/bin/mintupdate-cli upgrade --dry-run ${options} | sed -n 's/^Remv \([^ ]*\).*/\1/p')
if [ -n "${removals}" ]; then
  echo "the upgrade would remove packages, so it is not run: $(echo "${removals}" | paste -sd' ')" >&2
  exit 1
fi

# Timeshift's hourly check may be taking the daily snapshot right now, and
# runs one at a time. A shutdown waits for the snapshot, as Mint's upgrade
# script makes it wait for the upgrade.
tries=3
until systemd-inhibit --what=shutdown --mode=block --who="Update Manager" \
  --why="Taking a system snapshot before the automatic upgrade" \
  timeshift --create --scripted --tags O --comments "${comment}"; do
  tries=$((tries - 1))
  [ "${tries}" -gt 0 ] || exit 1
  echo "snapshot failed, trying again in 5 minutes"
  sleep 300
done

# Timeshift never deletes an on-demand snapshot itself. Its list shows them
# oldest first, in either mode; the snapshots themselves may sit outside /.
# The new snapshot is taken, so a failed deletion does not hold the upgrade back.
timeshift --list --scripted \
  | awk -v c="${comment}" 'index($0, c) && $2 == ">" {print $3}' \
  | head -n "-${keep}" \
  | while read -r name; do
      timeshift --delete --scripted --snapshot "${name}" && continue
      rc=$?
      # Timeshift can crash (SIGSEGV) in its teardown after a finished
      # deletion, so the list tells whether the snapshot is gone.
      if timeshift --list --scripted | awk -v n="${name}" '$3 == n {f=1} END {exit !f}'; then
        echo "deleting snapshot ${name} failed (exit ${rc})" >&2
      else
        echo "deleted snapshot ${name} (timeshift exited ${rc} afterwards)"
      fi
    done
