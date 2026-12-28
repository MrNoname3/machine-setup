#!/bin/sh
# crypttab keyscript, run in the initramfs: print the key kept at the start of
# the partition labelled $1, or ask for the passphrase when the stick is not
# there within 10 s. The stick gets a second read before the prompt.
dev="/dev/disk/by-partlabel/$1"
tried="${CRYPTTAB_TRIED:-0}"

if [ "${tried}" -eq 0 ]; then
  n=0
  while [ ! -e "${dev}" ] && [ "${n}" -lt 10 ]; do
    sleep 1
    n=$((n + 1))
  done
fi
if [ "${tried}" -lt 2 ] && [ -e "${dev}" ]; then
  exec dd if="${dev}" bs=512 count=1 2>/dev/null
fi

# cryptroot-unlock (dropbear) answers this same prompt.
exec /lib/cryptsetup/askpass "Please unlock disk ${CRYPTTAB_NAME:-root}: "
