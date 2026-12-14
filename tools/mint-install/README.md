# mint-install — Linux Mint installed from the rescue stick

[install.sh](install.sh) installs Linux Mint onto a machine booted from the
[rescue stick](../rescue-usb/), over SSH, without the live system's graphical
installer. That installer encrypts only with ext4 on LVM; this one puts btrfs
in the LUKS container, which is what the
[disk-health](../../roles/disk-health/) role's scrub and flash rewrite work on.

The result is what the playbook expects of a fresh machine:

| | |
|---|---|
| **Partitions** | GPT: EFI system partition (BIOS boot partition on a legacy BIOS), 1 GiB `/boot` (ext4), the rest LUKS2 with the label `system-crypt` |
| **File system** | btrfs, subvolumes `@` for `/` and `@home` for `/home` |
| **Locale** | English, Hungarian keyboard (the boot-time passphrase prompt too), Europe/Budapest |
| **Account** | one administrator; the given public key may log in over SSH, so the bootstrap and the playbook can follow remotely |

## Running it

The stick carries the Mint ISO next to the rescue image; the newest
`linuxmint-*-cinnamon-64bit.iso` on its Ventoy partition is used unless
`--iso` names another.

```sh
scp tools/mint-install/install.sh roles/ssh-access/files/<key>.pub root@<rescue>:/root/
ssh -t root@<rescue> /root/install.sh --disk /dev/sda \
    --hostname <inventory-host> --user <login> --full-name '<Full Name>' \
    --key /root/<key>.pub
```

It shows the disk and waits for `YES`, then asks for the LUKS passphrase and
the account's password in the terminal; neither goes anywhere else. Naming the
machine after its inventory host lets the bootstrap suggest that host.

After the reboot the passphrase prompt comes first, then the login screen.
SSH answers on port 22 with the given key until the playbook's `ssh-access`
role moves it, so the bootstrap can run remotely (`-t`: it asks for the sudo
password):

```sh
ssh -t <login>@<machine> 'bash -c "$(curl -fsSL https://raw.githubusercontent.com/MrNoname3/machine-setup/main/bootstrap.sh)" -- <inventory-host>'
```

## Moving an existing install onto this layout

A machine installed by the graphical installer (LUKS, LVM, ext4) gets the same
layout without a reinstall from [to-btrfs.sh](to-btrfs.sh), run on the rescue
stick with the LUKS mapping open and a disk with room for the root's copy
mounted. Its header gives the two steps; restore wipes the mapping, so it runs
only after backup's checksum comparison came out empty. After the first boot
the playbook's `zram` and `system-updates` roles add the swap file and switch
Timeshift to btrfs mode.
