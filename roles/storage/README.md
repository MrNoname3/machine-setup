# storage role — encrypted data disks

Auto-unlock + automount for secondary data disks: LUKS2, unlocked at boot with
a root-only keyfile, with a passphrase slot as the manual fallback.

A host lists its disks in `storage_disks` in its host_vars (schema in
`defaults/main.yml`): a disk `<name>` is found by its partition label,
`<name>-crypt` by convention, and unlocked with
`/etc/cryptsetup-keys.d/<name>.key` unless it names another keyfile. A GPT
partition label identifies a disk without a machine identifier, so it can live
in host_vars, and a reinstalled system finds the disk with no question asked.
`/etc/cryptsetup-keys.d/<name>.key` is where systemd-cryptsetup looks for a key
first; it is on the root filesystem, so it is protected once the root is
encrypted too.

The Ansible role is **non-destructive**: it only ensures the keyfile
permissions, the `crypttab` auto-unlock entry, the mountpoint, the `fstab`
line, and, where SELinux is enabled, the type of the disk's files
(`storage_selinux_type`). It never partitions or formats a disk. It needs
root, so on `desktop-ryzen-5950x` (no passwordless sudo) it runs only when asked:

```sh
./scripts/apply.sh desktop-ryzen-5950x --tags storage -K
```

## One-time manual bootstrap (DESTRUCTIVE — erases the target disk)

Do this once on a fresh disk, then add it to the host. Replace `/dev/sdX` with
the **data** disk (verify the model/serial with `lsblk -o NAME,SIZE,MODEL`
first — never a system disk!). Back up any existing data off the disk FIRST and
verify the copy.

`NAME` is the mapper name (`data`), the partition is labelled `NAME-crypt`.
For ext4 instead of btrfs, step 3 uses `sudo mkfs.ext4 -L "$NAME" /dev/mapper/$NAME`.

```sh
NAME=data
# 1. New GPT + one labelled partition spanning the disk
sudo wipefs -a /dev/sdX
sudo parted -s -a optimal /dev/sdX mklabel gpt mkpart "$NAME-crypt" 1MiB 100%
sudo udevadm settle

# 2. Root-only keyfile (machine secret, never committed)
sudo install -d -m 700 /etc/cryptsetup-keys.d
sudo dd if=/dev/urandom of=/etc/cryptsetup-keys.d/$NAME.key bs=4096 count=1
sudo chmod 400 /etc/cryptsetup-keys.d/$NAME.key

# 3. LUKS2 (keyfile = slot 0) + btrfs, root of the filesystem owned by the user
sudo cryptsetup luksFormat --type luks2 --label "$NAME" --batch-mode \
  /dev/disk/by-partlabel/$NAME-crypt /etc/cryptsetup-keys.d/$NAME.key
sudo cryptsetup open /dev/disk/by-partlabel/$NAME-crypt $NAME \
  --key-file /etc/cryptsetup-keys.d/$NAME.key
sudo mkfs.btrfs -L "$NAME" /dev/mapper/$NAME
T=$(mktemp -d) && sudo mount /dev/mapper/$NAME "$T" && sudo chown "$USER:" "$T" \
  && sudo umount "$T" && rmdir "$T"

# 4. FALLBACK PASSPHRASE — type it yourself, keep it in KeePassXC (entries below)
sudo cryptsetup luksAddKey /dev/disk/by-partlabel/$NAME-crypt \
  --key-file /etc/cryptsetup-keys.d/$NAME.key
```

Then add the disk to `storage_disks` in the host's host_vars, enable the role
and run it with root — it wires up crypttab + fstab so the disk unlocks and
mounts at every boot — and take a header backup (below).

## Header backups

A damaged LUKS header loses the disk whatever the keys, so every encrypted
partition of a machine, the system disk's included, gets a header backup:

```sh
./scripts/luks-header-backup.sh -n <short host name> <dir>
```

It writes `luks-header-<name>-<disk>.img` per partition and a
`SHA256SUMS-<name>`, each backup checked against its partition. Keep them off
the disks they belong to, somewhere encrypted. A backup keeps the key slots it
was taken with — the passphrase a backup holds still opens the disk once the
header is restored — so after adding or removing a key take a new one (`-f`)
and delete the old copies.

## KeePassXC entries

Each encrypted disk, the system disks included, has one entry in the main
database and one in a separate database for the header backups, whose 16 MB
files would slow the main one down. Both have the same title and user name:

| Field | Main database | Header backups |
|---|---|---|
| Title | `<inventory name> – <disk>`: `system`, or the disk's `NAME` | the same |
| User name | the LUKS UUID | the same |
| Password | the fallback passphrase | empty |
| Notes | `Disk: <model>, <size>, serial <serial>` | `Backup taken: <date>` |
| Attachment | the keyfile, `NAME.key` | the header backup |

Mount points, key slots and commands stay out of the entries: they change, and
they are in this repository.

## Recovery

- **Lost keyfile** (e.g. system disk reinstalled): unlock manually with the
  fallback passphrase — `sudo cryptsetup open <partition> <name>` — then
  generate a new keyfile at the path the host expects, `luksAddKey` it with the
  passphrase, and re-run the role.
- **Damaged LUKS header:** `sudo cryptsetup luksHeaderRestore <partition>
  --header-backup-file <file>` with the header backup.
- **Disk missing at boot:** `nofail` lets the system boot normally without it.
