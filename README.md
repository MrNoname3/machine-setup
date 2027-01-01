# machine-setup

Ansible setup of my Linux machines from one playbook, run locally on each
machine. Everything after the base install is in the playbook; the manual
steps around it are written down in [docs/install.md](docs/install.md).

## Where to find what

| Question | File |
|---|---|
| Rules for editing, committing, working on a machine | [AGENTS.md](AGENTS.md) |
| Installing a machine, bootstrap, first run, manual follow-ups | [docs/install.md](docs/install.md) |
| Running the playbook: per OS, root, dry run, tags, machine-local values | [docs/apply.md](docs/apply.md) |
| Encrypting an installed Bazzite system disk in place | [docs/encrypt-in-place.md](docs/encrypt-in-place.md) |
| A host's hardware, roles and settings | `host_vars/<host>/main.yml` (its header) |
| What a role does and its variables | the role's `README.md` if it has one, else the header of its `defaults/main.yml`, else of its `tasks/main.yml` |
| Open items and plans | `work/later.md` (untracked) |
| A tool outside the playbook | `tools/<tool>/README.md` |

## Hosts

| Host | Machine | OS |
|---|---|---|
| `desktop-ryzen-5950x` | main desktop: Ryzen 9 5950X, ASUS ROG Strix B550-F, Radeon RX 9070 XT | Bazzite (KDE, rpm-ostree) |
| `desktop-phenom-9850` | Phenom X4 9850 desktop, ASUS M3N78-CM, legacy BIOS, NVIDIA card | Linux Mint Cinnamon |
| `desktop-phenom-9500` | media PC: Phenom X4 9500, ASUS M3N78 PRO, legacy BIOS, GeForce 9800 GT | Linux Mint Cinnamon |
| `laptop-acer-aspire-5750g` | Acer Aspire 5750G, GT 520M Optimus | Linux Mint Cinnamon |
| `laptop-lenovo-z50-70` | Lenovo Z50-70, 840M Optimus | Linux Mint Cinnamon |
| `tablet-lenovo-miix-2-8` | Lenovo Miix 2 8 | Debian 13 + Phosh, from [tools/tablet-image](tools/tablet-image/) |

An NVIDIA card's driver follows the host's group in `inventory.ini`
(`nvidia_580`, `nouveau_tesla`; settings in `group_vars/`).

## Layout

| Path | What it is |
|---|---|
| `site.yml` | the playbook: the prompts for machine-local values, then every role, each run when it is in the host's `roles_enabled` |
| `inventory.ini` | the hosts (all local connections) and the driver and encryption groups |
| `host_vars/<host>/main.yml` | a host's settings; `local.yml` beside it holds its identifiers (untracked) |
| `group_vars/` | `all.yml` shared settings, the rest per inventory group |
| `roles/` | one role per concern, see below |
| `scripts/` | `apply.sh`, `check.sh` and their helpers; `awake-lock.sh`, `notify.sh`, `outside-net.sh`, `luks-header-backup.sh`, `find-by-host-key.sh`; each says what it does in its header |
| `bootstrap.sh` | the one-liner that prepares a fresh machine (header) |
| `tools/` | standalone tooling, not part of the playbook, see below |
| `containers/` | the services' state (a runner's registration, the AI models), untracked; a local repository of its own ([containers-dir](roles/containers-dir/README.md)) |
| `work/` | scratch space, contents untracked |

**Roles**, by concern:

- desktop and apps: `base` (packages, Mint desktop defaults), `brave`, `flatpaks`, `appimages`, `brew`, `steam`, `lutris`, `heroic`, `vscode`, `git`, `synology-drive`, `printers`, `ir-remote` (an infrared remote as a keyboard), `ambient-light` (an LED strip behind the TV that follows the picture), `kde`, `phosh`
- access and secrets: `ssh-access`, `firewall`, `keyring` (KeePassXC as the SSH agent), `luks-unlock` (dropbear in the initramfs), `wireguard`
- disks and memory: `storage` (data disks), `system-disk`, `disk-health`, `zram`, `journal`
- drivers and firmware: `graphics`, `patched-debs`, `iwlwifi-akm-patch`
- system upkeep: `system-updates`, `system-services`, `connectivity-check`, `hostname`, `containers`, `applied` (records the applied commit), `etckeeper` (last)
- services: `ci-runner` (a Gitea Actions runner), `ai-stack` (local AI models behind a gateway), `containers-dir` (their state directory)
- coding agents: `agents` (skills, global rules, credential guard)

**Tools**:

| Tool | What it is |
|---|---|
| [rescue-usb](tools/rescue-usb/) | SystemRescue stick driven over SSH |
| [mint-install](tools/mint-install/) | Linux Mint on LUKS and btrfs, installed from the rescue stick |
| [winpe-remote](tools/winpe-remote/) | Windows PE stick driven over SSH and VNC |
| [tablet-image](tools/tablet-image/) | Debian + Phosh disk image for Bay Trail tablets |
| [patched-deb](tools/patched-deb/) | Debian and Ubuntu packages rebuilt with our patches, and the PPA |
| [iwlwifi-akm-patch](tools/iwlwifi-akm-patch/) | Intel 3160 firmware that lists networks with five or more AKM suites |
| [mmiotrace-live](tools/mmiotrace-live/) | live ISO for tracing the NVIDIA driver; nouveau research and patches |
| [gpu-tune](tools/gpu-tune/) | measuring an AMD GPU undervolt |
| [mem-tune](tools/mem-tune/) | measuring memory latency, bandwidth, capacity |
| [io-latency](tools/io-latency/) | how much a burst of writes stalls the desktop |
| [browser-test](tools/browser-test/) | video decoding and freezes in Brave |
| [resource-top](tools/resource-top/) | memory and CPU use per program |
| [gtasa-intro](tools/gtasa-intro/) | GTA San Andreas's intro videos under Proton |
| [ci-job-image](tools/ci-job-image/) | the image the CI runners' `ubuntu-latest` jobs run |
| [virus-scan](tools/virus-scan/) | ClamAV on demand in a throwaway container: a file, a directory or a whole machine |

## Where to change what

| To change | Edit |
|---|---|
| which roles a host runs | `roles_enabled` in `host_vars/<host>/main.yml` |
| a host's packages, apps, settings | `host_vars/<host>/main.yml` (the role's `defaults/main.yml` lists the variables) |
| a machine identifier (SSH port, gateway MAC, forge URL) | `host_vars/<host>/local.yml`, never a tracked file |
| a new host | `inventory.ini`, `host_vars/<host>/main.yml`, a section in [docs/install.md](docs/install.md) |
| a dependency version | Renovate's pull request; pins in `requirements*.txt`, `requirements.yml`, `.python-version`, a role's Quadlet `.image` |

## Usage

The toolchain installs itself into the checkout on first use; nothing is
installed system-wide.

```bash
./scripts/apply.sh <host> --check --diff   # preview
./scripts/apply.sh <host>                  # apply (per-OS options: docs/apply.md)
./scripts/check.sh                         # the release gate CI runs
```
