#!/bin/sh
# Runs after Mint's automatic upgrade (ExecStartPost). Mint's script reports
# success whatever apt did, so a package left half-installed (a failed DKMS
# build, say) or broken dependencies fail the unit here. apt-get goes first: it
# waits for another package manager (set in the unit's APT_CONFIG), whose
# packages dpkg would list as half-installed.
apt-get check -q || exit 1
audit=$(dpkg --audit)
if [ -n "${audit}" ]; then
  echo "${audit}"
  exit 1
fi
