#!/usr/bin/env bash
# Moves a Mint system installed by the graphical installer (LUKS, LVM, ext4)
# onto the layout install.sh makes: btrfs in the same LUKS mapping, @ for / and
# @home for /home, no LVM and no swap volume. Runs on the rescue stick with the
# LUKS mapping open:
#   to-btrfs.sh backup  <root-lv> <backup-dir>
#   to-btrfs.sh restore <luks-mapping> <backup-dir> <boot-dev> [<efi-dev>]
# backup copies the root volume and compares the copy by checksum; restore
# wipes the mapping, so it runs only after that comparison came out empty.
set -euo pipefail

OLD=/mnt/old
NEW=/mnt/new
# The rescue system's PATH lacks /usr/sbin, where Mint keeps its tools.
CHROOT_PATH=/usr/sbin:/usr/bin:/sbin:/bin
# Timeshift's rsync snapshots stay out: on btrfs the system-updates role
# switches Timeshift to btrfs mode and deletes them.
RSYNC=(rsync -aHAXS --numeric-ids --exclude=/timeshift)

die() { echo "$*" >&2; exit 1; }

backup() {
  local lv=$1 dest=$2
  [[ -b ${lv} ]] || vgchange -ay
  [[ -b ${lv} ]] || die "no block device ${lv}"
  mkdir -p "${OLD}" "${dest}"
  mountpoint -q "${OLD}" || mount -o ro "${lv}" "${OLD}"
  "${RSYNC[@]}" --info=progress2 "${OLD}"/ "${dest}"/
  echo "Differences by checksum (none expected):"
  "${RSYNC[@]}" -nc --itemize-changes --delete "${OLD}"/ "${dest}"/
  echo "end of differences"
}

restore() {
  local map=$1 src=$2 boot=$3 efi=${4:-} uuid vg d
  [[ -f ${src}/etc/fstab ]] || die "no backup at ${src}"
  [[ -b ${map} ]] || die "no LUKS mapping ${map}"
  mountpoint -q "${OLD}" && umount "${OLD}"
  # The volume groups living on the mapping are deactivated before the wipe.
  for vg in $(pvs --noheadings -o vg_name "${map}" 2>/dev/null); do
    vgchange -an "${vg}"
  done
  wipefs -a "${map}"
  mkfs.btrfs -f -L system "${map}"
  uuid=$(blkid -s UUID -o value "${map}")

  mkdir -p "${NEW}"
  mount "${map}" "${NEW}"
  btrfs subvolume create "${NEW}"/@
  btrfs subvolume create "${NEW}"/@home
  umount "${NEW}"
  mount -o subvol=@ "${map}" "${NEW}"
  mkdir -p "${NEW}"/home
  mount -o subvol=@home "${map}" "${NEW}"/home
  "${RSYNC[@]}" --info=progress2 "${src}"/ "${NEW}"/
  echo "Differences by checksum (none expected):"
  "${RSYNC[@]}" -nc --itemize-changes --delete "${src}"/ "${NEW}"/
  echo "end of differences"

  # fstab: / on @, /home on @home, swap volumes gone; the other lines stay.
  awk -v u="${uuid}" '
    $2 == "/" && $1 !~ /^#/ {
      print "UUID=" u " / btrfs defaults,subvol=@ 0 0"
      print "UUID=" u " /home btrfs defaults,subvol=@home 0 0"
      next
    }
    $3 == "swap" && $1 ~ /^\/dev\/mapper\// { next }
    { print }' "${src}"/etc/fstab >"${NEW}"/etc/fstab
  if [[ -f ${NEW}/etc/timeshift/timeshift.json ]]; then
    sed -i "s|\"backup_device_uuid\": *\"[^\"]*\"|\"backup_device_uuid\": \"${uuid}\"|" \
      "${NEW}"/etc/timeshift/timeshift.json
  fi

  mount "${boot}" "${NEW}"/boot
  [[ -z ${efi} ]] || mount "${efi}" "${NEW}"/boot/efi
  for d in dev dev/pts proc sys run; do mount --bind /"${d}" "${NEW}"/"${d}"; done
  chroot "${NEW}" env PATH="${CHROOT_PATH}" update-initramfs -u -k all
  chroot "${NEW}" env PATH="${CHROOT_PATH}" update-grub
  umount -R "${NEW}"
  echo "restored onto btrfs ${uuid}"
}

case ${1:-} in
  backup) [[ $# -eq 3 ]] || die "usage: $0 backup <root-lv> <backup-dir>"; backup "$2" "$3" ;;
  restore) [[ $# -ge 4 && $# -le 5 ]] || die "usage: $0 restore <luks-mapping> <backup-dir> <boot-dev> [<efi-dev>]"
    restore "${@:2}" ;;
  *) die "usage: $0 backup|restore …" ;;
esac
