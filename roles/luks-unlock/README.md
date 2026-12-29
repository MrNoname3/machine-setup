# luks-unlock role — remote root unlock at boot (dropbear)

A Mint host's root disk is LUKS-encrypted, so after power-on it sits at the
passphrase prompt. This role puts a tiny SSH server (**dropbear**) into the
initramfs so the passphrase can be typed **remotely** — useful when the machine
runs headless.

The unlock takes the LUKS passphrase every time, except on a host with a key
stick ([below](#unlocking-with-a-usb-stick)). Only the **public** key lives in this repo: the host's
`ssh_authorized_key_file` under `files/`, the same key the `ssh-access` role
authorizes.

## What the role does

- Installs `dropbear-initramfs` and authorizes the unlock SSH key for it.
- Keeps `ip=` off the kernel command line: dropbear gets an address by DHCP
  without it, and with it the boot waits for a second one. The initramfs and
  grub are rebuilt via handlers. The NIC driver needs no special handling — the
  stock initramfs (`MODULES=most`) already carries it.
- Ends a DHCP client that is still running when the disk is already open, as
  with a key stick ([dropbear-stop.sh](files/dropbear-stop.sh)), and has
  NetworkManager identify itself as the initramfs does.
- Removes a force-load of USB-ethernet drivers from the initramfs, which an
  earlier setup added.

External dependency (values not in this repo): a **DHCP reservation on the
router** pins the machine's address, so the initramfs and the booted system get
the same, known IP.

## Unlocking remotely

1. Power the machine on and give it ~15 s to reach the initramfs + DHCP.
2. SSH in as **root** — dropbear listens on the **default port 22** in the
   initramfs (this is *not* the hardened port of the booted system's sshd; that
   one only exists after boot):

   ```sh
   ssh root@<machine-address>       # or the machine's own alias, see below
   ```

3. At the BusyBox prompt run:

   ```sh
   cryptroot-unlock
   ```

   type the LUKS passphrase, the initramfs continues booting, and the SSH
   session drops.

### One ssh name for both

The initramfs has its **own** dropbear host key, different from the booted
system's OpenSSH key — same address, two identities. A `Match` block can send
the machine's usual alias to dropbear whenever port 22 answers, which only
happens while the initramfs waits. The two keys stay apart on their own, since
`known_hosts` records a non-default port with the address:

```sshconfig
Match originalhost <alias> exec "timeout 0.5 bash -c '</dev/tcp/%h/22' 2>/dev/null"
    Port 22
    User root
    RequestTTY yes
    RemoteCommand cryptroot-unlock

Host <alias>
    HostName <machine-address>
    Port <hardened-port>
```

The `Match` block goes above the `Host` block, as ssh keeps the first value it
reads. `ssh <alias>` then asks for the passphrase at boot and logs in otherwise. To
run another command in the initramfs, override the unlock:
`ssh -o RemoteCommand=none <alias> '…'`.

## Unlocking with a USB stick

With `luks_unlock_usb_label` set, the initramfs reads the key from the stick's
partition of that label. Without the stick it asks for the passphrase after
10 s, at the machine and over dropbear alike. Once the system is up it powers
the stick off, which can then be pulled or stay in for the next boot. A stick
left in the machine goes with it when it is stolen, and so does the key.

The key is raw random data with no filesystem over it, so the desktop has
nothing to mount. Make the stick as root, **which erases it**, then apply the
role:

```sh
stick=/dev/disk/by-id/usb-<your-stick>
sgdisk --zap-all "$stick"
sgdisk --new=1:0:+1M --change-name=1:<label> "$stick"
dd if=/dev/urandom of="$stick-part1" bs=512 count=1 conv=fsync
cryptsetup luksAddKey --new-keyfile-size=512 /dev/<luks-partition> "$stick-part1"
cryptsetup config --priority prefer --key-slot <new slot> /dev/<luks-partition>
```

The last command has the stick's slot tried first: each other slot before it
costs a key derivation, about two seconds on an old CPU. `cryptsetup luksDump`
shows the new slot's number.

To revoke a lost stick: `cryptsetup --verbose open --test-passphrase
/dev/<luks-partition>` names the slot of each passphrase you still have. The
slot left over in `cryptsetup luksDump` is the stick's, for `luksKillSlot`.

## Scope notes

- Wired ethernet only — Wi-Fi in an initramfs is not practical.
- Data disks are **not** this role's job: they unlock *after* root is open,
  with a keyfile on the encrypted root ([storage](../storage/README.md)).
