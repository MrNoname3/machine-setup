# Encrypting an installed Bazzite system disk in place

A Bazzite installed without encryption can be encrypted where it lies, with no
reinstall. The result matches a disk the installer encrypted: the same LUKS2
header layout, crypttab, fstab and kernel arguments. It takes a rescue system
for the encryption itself and one evening; the disk is unusable while it runs.

1. **Back up** the btrfs subvolumes (`root`, `home`, `var`) to another disk and
   check the copy (file lists, a sample of contents). The encryption rewrites
   every block.
2. **Make room for the header** on the running system: `btrfs filesystem resize
   -64M /var` (`/sysroot` is read-only and refuses it). Check the slack with
   `btrfs filesystem usage -b /var`, "Device size".
3. **Prepare the configuration** before encrypting, with a UUID made up front
   (`uuidgen`), so that the next boot already looks for the encrypted volume:
   - `/etc/crypttab`: `luks-<uuid> UUID=<uuid> none discard`;
   - `/etc/fstab`: `x-systemd.device-timeout=0` on the btrfs lines, as the
     installer writes them;
   - then `rpm-ostree kargs --append-if-missing=rd.luks.uuid=luks-<uuid>`, and
     `vconsole.keymap=hu` if the passphrase prompt should type Hungarian;
   - stop automatic updates (`uupd.timer`) until the end, or an update may
     deploy over the prepared one.
4. **Encrypt offline**, from a rescue system (Secure Boot off for it):

   ```bash
   cryptsetup reencrypt --encrypt --type luks2 --reduce-device-size 32M \
     --uuid <uuid> /dev/disk/by-partuuid/<partuuid>
   ```

   Name the partition by its PARTUUID, not the btrfs UUID: that link disappears
   once the header is written, and the run stops half done (`--resume-only`
   with the PARTUUID finishes it). An NVMe drive without a DRAM cache drops to
   ~140 MB/s after its first minutes; count about 1 h 40 min for 200 GB. Run
   `btrfs check` before and after.
5. **Boot it** (Secure Boot back on), type the passphrase, then grow the file
   system back (`btrfs filesystem resize max /var`) and run a scrub.
6. **Add the keys**: a recovery passphrase (`cryptsetup luksAddKey`), then the
   TPM (`ujust setup-luks-tpm-unlock`); see the unlock step of the Bazzite
   section in [install.md](install.md). Back up the header, delete the backup
   snapshots, and turn `uupd.timer` back on.

Two things to check afterwards. A disk encrypted in place passes no TRIM until
its dm-crypt options carry `discard`; the
[system-disk](../roles/system-disk/defaults/main.yml) role sets them. And a
rescue boot can leave its own name as the machine's hostname, which the
`hostname` role pins.
