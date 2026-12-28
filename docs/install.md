# Installing a machine

The base install is interactive and destructive, so it stays written down
here; everything after first boot is the bootstrap and the playbook.

## Bootstrap

On the freshly installed machine, as the normal user, run the one-liner in
the header of [bootstrap.sh](../bootstrap.sh). It installs git and the Python
venv module where the OS lacks them, clones the repository to
`~/Projects/machine-setup`, offers the inventory hosts and runs the playbook
for the chosen one. The header also gives the forms that pick the host up
front or clone a branch; a branch must already be on GitHub, where the forge
mirrors every push. At home, `REPO_URL=<forge-clone-url>` clones from the
forge instead.

The first run asks once for the machine-local values the enabled roles need
([docs/apply.md](apply.md#machine-local-values)).

## laptop-acer-aspire-5750g (Linux Mint)

1. **Live USB** — boot the Mint (Cinnamon) live USB and check Wi-Fi, audio and
   both GPUs (`inxi -G`).
2. **Install with full-disk encryption on the SSD only**: *Erase disk and
   install*, tick *Encrypt the new installation* (LUKS). The passphrase is the
   primary unlock and is **never stored anywhere**.
3. **Leave the HDD untouched**: it is the encrypted data disk
   ([roles/storage](../roles/storage/README.md)).
4. **First boot** — run the bootstrap.
5. **Follow-ups that need secrets in hand**: the data disk's keyfile
   ([storage](../roles/storage/README.md)), the WireGuard configs
   ([wireguard](../roles/wireguard/README.md)), KeePassXC serving the SSH keys
   ([keyring](../roles/keyring/README.md)).

The BIOS boots from the internal disk; booting a live system needs someone at
the machine.

## desktop-phenom-9850 (Linux Mint Cinnamon)

1. **Live USB** — the board boots legacy BIOS only, so boot the live USB in
   BIOS mode. Check the network, audio and the NVIDIA card (`inxi -G`).
2. **Install with full-disk encryption**: language **English**, keyboard
   **Hungarian** (the boot-time passphrase prompt uses it too), time zone
   Europe/Budapest; *Erase disk and install*, *Encrypt the new installation*.
   The passphrase is the primary unlock, **never stored anywhere**; add a
   generated fallback to a second key slot and keep it in KeePassXC.
3. **First boot** — run the bootstrap (it suggests `desktop-phenom-9850` on a
   Phenom 9850), then `./scripts/apply.sh desktop-phenom-9850 -K`. **Reboot**: the
   GPU driver and the dropbear initramfs take effect only then.
4. **Follow-ups**: the WireGuard configs, KeePassXC
   ([keyring](../roles/keyring/README.md)); remote unlock:
   [luks-unlock](../roles/luks-unlock/README.md).
5. **Wayland** — the login screen then offers *Cinnamon on Wayland* by default
   (`base_session`).

## laptop-lenovo-z50-70 (Linux Mint Cinnamon)

1. **Rescue stick** — boot [rescue-usb](../tools/rescue-usb/) with the Mint
   Cinnamon ISO on it, wired to the network.
2. **Install** with [mint-install](../tools/mint-install/): host `laptop-lenovo-z50-70`
   and the daily user's account. Passphrase as for desktop-phenom-9850.
3. **First boot** — type the passphrase at the machine, run the bootstrap for
   `laptop-lenovo-z50-70` over SSH, then `./scripts/apply.sh laptop-lenovo-z50-70 -K`. **Reboot**:
   the dropbear initramfs takes effect only then.
4. **Follow-ups**: the WireGuard configs; sign in to Synology Drive and Steam.

## desktop-phenom-9500 (Linux Mint Cinnamon)

1. **BIOS** — SATA mode **RAID**, with no array: the board's AHCI option ROM
   does not see every SSD, its RAID ROM does and boots the disk, and Linux
   drives the controller with `ahci` either way.
2. **Rescue stick** — boot [rescue-usb](../tools/rescue-usb/) in BIOS mode with
   the Mint Cinnamon ISO on it, wired to the network.
3. **Install** with [mint-install](../tools/mint-install/): host `desktop-phenom-9500`
   and the daily user's account. Passphrase as for desktop-phenom-9850.
4. **First boot** — type the passphrase at the machine, run the bootstrap (it
   suggests `desktop-phenom-9500` on a Phenom 9500), then
   `./scripts/apply.sh desktop-phenom-9500 -K`. **Reboot**: the patched
   nouveau, the video firmware and the dropbear initramfs take effect only then.
5. **Follow-ups**: the Jellyfin web app in `local.yml` (`brave_web_apps`,
   `brave_autostart_app`); the USB stick that unlocks the disk
   ([luks-unlock](../roles/luks-unlock/README.md#unlocking-with-a-usb-stick));
   pair Steam Link with the desktop's Steam.

## tablet-lenovo-miix-2-8 (Debian + Phosh)

Install the image [tablet-image](../tools/tablet-image/) builds; it gives the
user passwordless sudo, so the first run is already `./scripts/apply.sh
tablet-lenovo-miix-2-8`.

## desktop-ryzen-5950x (Bazzite)

1. **Install Bazzite (KDE)** on the NVMe system disk with the installer's
   encryption option (unlock: step 9); an installed system without it can be
   [encrypted in place](encrypt-in-place.md). Leave the HDDs and the Windows
   SSD untouched.
2. **First boot** — run the bootstrap, then `./scripts/apply.sh
   desktop-ryzen-5950x -K`. The playbook stops at its manual gates (Synology Drive
   sign-in and initial sync, Brave sync, Steam sign-in). **Reboot** — the Brave
   layer and the amdgpu kernel argument take effect only then — and run it once
   more.
3. **Data disks** — each disk's keyfile from KeePassXC to
   `/etc/cryptsetup-keys.d/<name>.key`, then `--tags storage -K`
   ([storage](../roles/storage/README.md)). The launchers find the games again
   by hand: add `/var/mnt/data/Games/SteamLibrary` in Steam (Settings →
   Storage), *Import Game* in Heroic for each game under
   `/mnt/data/Games/Heroic`.
4. **AppImages** — `--tags appimages -e ansible_become=false -e
   appimages_install_missing=true`.
5. **KeePassXC** — unlock the database so it serves the SSH keys.
6. **Services** — `--tags ci-runner,ai-stack,agents -e ansible_become=false`:
   the CI runner, which asks for a registration token
   ([ci-runner](../roles/ci-runner/README.md)), the AI stack
   ([ai-stack](../roles/ai-stack/README.md)), and the agents' skills and rules
   ([agents](../roles/agents/README.md)).
7. **Manual by choice**:
   - virtualization: `ujust setup-virtualization`; virt-manager then connects
     to *QEMU/KVM User session* (`qemu:///session`)
   - Waydroid: `sudo waydroid init -c https://ota.waydro.id/system -v https://ota.waydro.id/vendor -s VANILLA`
   - Steam: default compatibility tool *Proton-GE Latest*, local network game
     transfers (Settings → Downloads)
   - Lutris game entries, KDE panels and widgets, the power profile
   - Radmin VPN joins as a new device; Bluetooth devices pair again
8. **Secure Boot** (the TPM unlock needs it) — `ujust enroll-secure-boot-key`,
   confirm in the MOK screen at the next boot, then switch Secure Boot on in
   the firmware (`ujust bios`).
9. **System disk unlock** — from the TPM without a prompt; two passphrase
   slots stay as the fallback: a memorised one, stored nowhere, and a
   generated recovery one in KeePassXC.
   - The boot prompt types Hungarian through `rpm-ostree kargs
     --append-if-missing=vconsole.keymap=hu`.
   - `ujust setup-luks-tpm-unlock` enrolls the TPM (no PIN; run again, it
     replaces the slot, and *yes* to the PIN question adds one);
     `ujust remove-luks-tpm-unlock` takes it off.
   - The key is bound to PCRs 7 and 14 (Secure Boot state and keys, MOK list).
     A Secure Boot or MOK change, a firmware update (it can clear AMD's
     firmware TPM) or a new shim makes the next boot ask for a passphrase once;
     then run `ujust setup-luks-tpm-unlock` again. Kernel and image updates do
     not.
   - Back up the header after any key change
     ([storage](../roles/storage/README.md#header-backups)).
