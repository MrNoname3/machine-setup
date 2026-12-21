#!/bin/sh
# Ask the sudo password in a desktop dialog and print it. Ansible runs it as an
# executable become password file, so the password never touches the disk:
#
#   ./scripts/apply.sh HOST --become-password-file scripts/sudo-askpass.sh
#
# apply.sh adds that by itself when sudo wants a password. The dialog names the
# host, from the argument or SUDO_ASKPASS_HOST: the hosts' passwords differ.
host="${1:-${SUDO_ASKPASS_HOST:-}}"
prompt="Sudo password on ${host:-this machine} (machine-setup)"
for p in "${SUDO_ASKPASS:-}" /usr/bin/ksshaskpass /usr/bin/ssh-askpass; do
  [ -n "${p}" ] && [ -x "${p}" ] && exec "${p}" "${prompt}"
done
echo "sudo-askpass.sh: no askpass program found" >&2
exit 1
