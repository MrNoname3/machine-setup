#!/bin/sh
# Ask the sudo password in a desktop dialog, for runs without a terminal:
#
#   ./scripts/apply.sh desktop-ryzen-5950x --become-password-file scripts/sudo-askpass.sh
#
# Ansible runs an executable password file and reads the password from its
# output, so the password never touches the disk. KDE's dialog, else the one
# Mint's ssh-askpass-gnome provides.
prompt="Sudo password for the machine-setup playbook${1:+ on $1}"
for p in "${SUDO_ASKPASS:-}" /usr/bin/ksshaskpass /usr/bin/ssh-askpass; do
  [ -n "${p}" ] && [ -x "${p}" ] && exec "${p}" "${prompt}"
done
echo "sudo-askpass.sh: no askpass program found" >&2
exit 1
