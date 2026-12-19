#!/usr/bin/env bash
#
# install.sh --disk DEV --hostname NAME --user LOGIN --full-name NAME
#            --key PUBKEY [--iso PATH]
#
# Installs Linux Mint from its live ISO onto DEV, from the SystemRescue stick
# (tools/rescue-usb), the way the playbook expects a fresh machine:
#
#   - GPT: an EFI system partition (a BIOS boot partition on a legacy BIOS),
#     an unencrypted /boot and the rest as LUKS2
#   - btrfs inside the LUKS container, with subvolumes @ (/) and @home
#   - English system language, Hungarian keyboard (the boot-time passphrase
#     prompt included), time zone Europe/Budapest
#   - one administrator account, which PUBKEY may log in to over SSH, so the
#     bootstrap and the playbook can follow remotely
#
# **It erases DEV.** Run it as root on the rescue system, in a terminal: it
# asks for the LUKS passphrase and the account's password, which go nowhere
# else. The ISO defaults to the newest linuxmint-*-cinnamon-64bit.iso on the
# stick's Ventoy partition.
#
set -euo pipefail

die() { echo "install.sh: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

# In its own mount namespace, so the target's mounts do not spread into the
# namespaces of running services and keep the LUKS device open after cleanup.
[[ -n "${MINT_INSTALL_NS:-}" ]] || exec env MINT_INSTALL_NS=1 unshare -m --propagation private "$0" "$@"

disk='' host='' user='' full_name='' key='' iso=''
while [[ $# -gt 0 ]]; do
  case $1 in
    --disk) disk=$2; shift 2 ;;
    --hostname) host=$2; shift 2 ;;
    --user) user=$2; shift 2 ;;
    --full-name) full_name=$2; shift 2 ;;
    --key) key=$2; shift 2 ;;
    --iso) iso=$2; shift 2 ;;
    *) sed -n '3,/^set -/{/^set -/d;s/^# \{0,1\}//;p}' "$0" >&2; exit 2 ;;
  esac
done
[[ -n "${disk}" ]] && [[ -n "${host}" ]] && [[ -n "${user}" ]] && [[ -n "${full_name}" ]] && [[ -n "${key}" ]] ||
  die "--disk, --hostname, --user, --full-name and --key are required"
[[ "$(id -u)" = 0 ]] || die "run it as root"
[[ -b "${disk}" ]] || die "${disk} is not a block device"
[[ -s "${key}" ]] || die "no public key in ${key}"
[[ -t 0 ]] || die "run it in a terminal: it asks for a passphrase and a password"
grep -q . < <(lsblk -nro MOUNTPOINTS "${disk}") && die "${disk} has mounted partitions"

T=/mnt/target
MAP=root_crypt
if [[ -d /sys/firmware/efi ]]; then efi=1; else efi=; fi

cleanup() {
  set +e
  for m in /boot/efi /boot /home /run /sys /proc /dev ''; do
    mountpoint -q "${T}${m}" && umount -R "${T}${m}"
  done
  [[ -e /dev/mapper/"${MAP}" ]] && cryptsetup close "${MAP}"
  mountpoint -q /mnt/iso && umount /mnt/iso
  mountpoint -q /mnt/ventoy && umount /mnt/ventoy
}
trap cleanup EXIT

if [[ -z "${iso}" ]]; then
  mkdir -p /mnt/ventoy
  part=$(blkid -L Ventoy) || die "no Ventoy partition to take the ISO from; give --iso"
  # Booted from the stick, Ventoy holds the partition and maps it whole under its own name.
  [[ -b "/dev/mapper/${part##*/}" ]] && part=/dev/mapper/${part##*/}
  mount -o ro "${part}" /mnt/ventoy || die "cannot mount the Ventoy partition ${part}; give --iso"
  iso=$(find /mnt/ventoy -maxdepth 1 -name 'linuxmint-*-cinnamon-64bit.iso' | sort -V | tail -n 1)
  [[ -n "${iso}" ]] || die "no linuxmint-*-cinnamon-64bit.iso on the Ventoy partition"
fi
mkdir -p /mnt/iso
mount -o ro,loop "${iso}" /mnt/iso
[[ -f /mnt/iso/casper/filesystem.squashfs ]] || die "${iso} has no casper/filesystem.squashfs"

echo "Installing $(basename "${iso}") onto ${disk}: $(lsblk -dno MODEL,SIZE "${disk}")"
if [[ -n "${efi}" ]]; then mode=UEFI; else mode="legacy BIOS"; fi
echo "${mode} boot, host ${host}, account ${user}"
read -r -p "Everything on ${disk} is erased. Type YES to go on: " answer
[[ "${answer}" = YES ]] || die "stopped"

step "Partitioning"
blkdiscard -f "${disk}" || true
sgdisk --zap-all "${disk}" >/dev/null
if [[ -n "${efi}" ]]; then
  sgdisk -n 1:0:+512M -t 1:EF00 -c 1:EFI "${disk}" >/dev/null
else
  sgdisk -n 1:0:+1M -t 1:EF02 -c 1:bios "${disk}" >/dev/null
fi
sgdisk -n 2:0:+1G -t 2:8300 -c 2:boot -n 3:0:0 -t 3:8309 -c 3:system-crypt "${disk}" >/dev/null
udevadm settle
part() { lsblk -nrpo NAME,PARTN "${disk}" | awk -v n="$1" '$2 == n { print $1 }'; }
p1=$(part 1) p2=$(part 2) p3=$(part 3)
[[ -n "${efi}" ]] && mkfs.vfat -F 32 -n EFI "${p1}" >/dev/null
mkfs.ext4 -q -F -L boot "${p2}"

step "Encrypting (choose the boot passphrase; the Hungarian layout applies at boot)"
cryptsetup luksFormat --type luks2 --batch-mode --verify-passphrase "${p3}"
cryptsetup open --allow-discards "${p3}" "${MAP}"
mkfs.btrfs -q -f -L system /dev/mapper/"${MAP}"
mkdir -p "${T}"
mount /dev/mapper/"${MAP}" "${T}"
btrfs -q subvolume create "${T}"/@
btrfs -q subvolume create "${T}"/@home
umount "${T}"
mount -o subvol=@ /dev/mapper/"${MAP}" "${T}"
mkdir -p "${T}"/home "${T}"/boot
mount -o subvol=@home /dev/mapper/"${MAP}" "${T}"/home
mount "${p2}" "${T}"/boot
if [[ -n "${efi}" ]]; then mkdir -p "${T}"/boot/efi; mount "${p1}" "${T}"/boot/efi; fi

step "Copying the system"
unsquashfs -f -q -d "${T}" /mnt/iso/casper/filesystem.squashfs
cp /mnt/iso/casper/filesystem.manifest-remove "${T}"/root/manifest-remove 2>/dev/null || : >"${T}"/root/manifest-remove

uuid() { blkid -s UUID -o value "$1"; }
cat >"${T}"/etc/fstab <<EOF
# <file system> <mount point> <type> <options> <dump> <pass>
UUID=$(uuid /dev/mapper/"${MAP}") / btrfs defaults,subvol=@ 0 0
UUID=$(uuid /dev/mapper/"${MAP}") /home btrfs defaults,subvol=@home 0 0
UUID=$(uuid "${p2}") /boot ext4 defaults 0 2
${efi:+UUID=$(uuid "${p1}") /boot/efi vfat umask=0077 0 1}
EOF
echo "${MAP} UUID=$(uuid "${p3}") none luks,discard" >"${T}"/etc/crypttab
echo "${host}" >"${T}"/etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n::1\tlocalhost ip6-localhost ip6-loopback\n' "${host}" >"${T}"/etc/hosts
install -D -m 0644 "${key}" "${T}"/root/authorized_keys

for m in /dev /proc /sys /run; do mount --rbind "${m}" "${T}""${m}"; mount --make-rslave "${T}""${m}"; done
rm -f "${T}"/etc/resolv.conf
cp -L /etc/resolv.conf "${T}"/etc/resolv.conf

step "Configuring it"
# The rescue system's PATH has no sbin directories, which Ubuntu still uses.
chroot "${T}" /usr/bin/env PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  efi="${efi}" disk="${disk}" user="${user}" full_name="${full_name}" \
  DEBIAN_FRONTEND=noninteractive /bin/bash -euo pipefail <<'EOF'
# The packages only the live system needs, which its installer removes too;
# shim and signed GRUB stay, as shim-signed is protected from removal.
mapfile -t listed </root/manifest-remove
live=()
[ ${#listed[@]} -eq 0 ] || mapfile -t live < <(dpkg-query -W -f '${db:Status-Status} ${binary:Package}\n' "${listed[@]}" 2>/dev/null | awk '$1 == "installed" && $2 !~ /^(shim-signed|grub-efi-amd64-(signed|bin))$/ { print $2 }')
[ ${#live[@]} -eq 0 ] || apt-get purge -y -q "${live[@]}" >/dev/null
rm /root/manifest-remove
apt-get update -q >/dev/null
if [ -n "$efi" ]; then
  apt-get install -y -q grub-efi-amd64 grub-efi-amd64-signed shim-signed >/dev/null
else
  apt-get install -y -q grub-pc >/dev/null
fi
apt-get install -y -q cryptsetup-initramfs btrfs-progs openssh-server >/dev/null
apt-get autoremove -y -q --purge >/dev/null

ln -sf /usr/share/zoneinfo/Europe/Budapest /etc/localtime
echo Europe/Budapest >/etc/timezone
sed -i 's/^# *\(en_US.UTF-8\|hu_HU.UTF-8\)/\1/' /etc/locale.gen
locale-gen >/dev/null
echo LANG=en_US.UTF-8 >/etc/default/locale
cat >/etc/default/keyboard <<'KBD'
XKBMODEL="pc105"
XKBLAYOUT="hu"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
KBD
# The passphrase prompt in the initramfs types with this layout too.
sed -i 's/^KEYMAP=.*/KEYMAP=y/' /etc/initramfs-tools/initramfs.conf

# The groups the live installer gives its first account, those that exist here.
groups=$(for g in adm cdrom sudo dip plugdev lpadmin sambashare; do getent group "$g" >/dev/null && printf "%s," "$g" || :; done)
useradd -m -s /bin/bash -c "$full_name" -G "${groups%,}" "$user"
install -d -m 0700 -o "$user" -g "$user" "/home/$user/.ssh"
install -m 0600 -o "$user" -g "$user" /root/authorized_keys "/home/$user/.ssh/authorized_keys"
rm /root/authorized_keys
# This shell reads its script from stdin, so the password comes from the terminal.
echo "Password of $user:"
until passwd "$user" </dev/tty; do :; done

# A fresh identity for this machine instead of the image's.
: >/etc/machine-id
rm -f /var/lib/dbus/machine-id /etc/ssh/ssh_host_*
ssh-keygen -A >/dev/null

update-initramfs -c -k all >/dev/null 2>&1 || update-initramfs -u -k all
if [ -n "$efi" ]; then
  grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ubuntu --recheck
else
  grub-install --target=i386-pc "$disk"
fi
update-grub 2>/dev/null
EOF
rm -f "${T}"/etc/resolv.conf
ln -s ../run/systemd/resolve/stub-resolv.conf "${T}"/etc/resolv.conf

step "Done: remove the stick and reboot; the passphrase prompt comes first"
