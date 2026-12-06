# winpe-remote — a Windows PE that can be driven over SSH and VNC

[Hiren's BootCD PE](https://www.hirensbootcd.org/) (a Windows 11 based PE)
with OpenSSH and a TightVNC server added, so that a machine booted from it can
be used from another machine. It is for Windows-only tools that have to talk
to the hardware directly, such as an SSD vendor's factory tool, on a machine
nobody sits in front of.

The ISO goes onto a [Ventoy](https://www.ventoy.net/) stick as it is, next to
[rescue-usb](../rescue-usb/).

## What the image does differently

| | |
|---|---|
| **SSH** | `sshd` as a service on port 22, login only with the public keys given to `build.sh`; the shell is `cmd.exe` |
| **Host key** | fixed, created on the first build and reused, so the client can verify it is talking to this image |
| **VNC** | TightVNC on `127.0.0.1:5900` only, without a password, reached through an SSH tunnel |
| **Firewall** | off (`wpeutil DisableFirewall`), since the only listener reachable from the network is `sshd` |
| **nForce NICs** | adapters on Windows' inbox nForce driver (`netnvm64`) get a random locally administered `NetworkAddress` and a restart, because without one the driver fails with Code 10 on some boards |
| **Keyboard** | Hungarian by default; `-k` takes another layout ID as `wpeutil SetKeyboardLayout` does, e.g. `0409:00000409` for US |
| **Status** | a console window shows the address, the state of `sshd` and of the VNC listener |
| **Extras** | `-d` adds drivers loaded with `drvload`, `-x` any other files, under `Remote\` on the boot medium and copied to `X:\Remote\extra` |

Everything is hooked into Hiren's own startup script, `HBCD_PE.ini`, so
`boot.wim` stays untouched. All the changes live in [files/](files/).

## Building

The build downloads Hiren's BootCD PE, Win32-OpenSSH and TightVNC into
`~/.cache/winpe-remote`, checks them against the hashes pinned in `build.sh`,
and writes `~/.local/state/winpe-remote/winpe-remote.iso`.

It needs `curl xorriso unzip msitools openssh-client`. None of that has to be
on the host: a throwaway Ubuntu container is enough.

```
./build.sh [-k layout] [-d drivers-dir] [-x extra-dir] ~/path/to/key.pub [more.pub ...]
```

Tools that may not be redistributed, such as vendor factory tools, go into the
`-x` directory at build time and never into this repository.

The host key (`~/.local/state/winpe-remote/ssh_host_ed25519_key`) is what
makes the image recognisable, so keep a copy of it. If it is lost, the next
build creates a new one and the old image no longer matches `known_hosts`.

To move to newer releases, change the version and its pinned hash in
`build.sh` and rebuild.

## Using it

1. Copy `winpe-remote.iso` onto the Ventoy stick, plug in wired network, and
   boot the machine from the stick, picking `winpe-remote.iso` in the Ventoy
   menu. The desktop is up in a minute or two.
2. From the other machine, [winpe.sh](winpe.sh) does the rest. It finds the
   machine on the local /24 by the image's host key (with [find.sh](find.sh)),
   and keeps one SSH connection open for everything that follows:

   ```
   ./winpe.sh ssh                         # cmd.exe on the PE
   ./winpe.sh push ~/tools/MPTool X:/     # copy a directory over
   ./winpe.sh run 'X:\MPTool\MPTool.exe'  # start a program through Win+R
   ./winpe.sh shot screen.png             # look at the screen
   ./winpe.sh click 1036 194              # and click on it
   ./winpe.sh viewer                      # VNC on localhost:5900 for a viewer
   ```

   The screen commands run vncdotool from a container built from the
   [Containerfile](Containerfile) on first use, so nothing is installed on
   the host. Inside a Flatpak sandbox, set
   `PODMAN="flatpak-spawn --host podman"`.

The same with plain `ssh`, through an `~/.ssh/config` entry:

```
Host winpe
    User Administrator
    HostKeyAlias winpe-remote
    UserKnownHostsFile ~/.local/state/winpe-remote/known_hosts
    IdentityFile ~/path/to/key.pub
    IdentitiesOnly yes
```

```
ssh -o HostName="$(./find.sh)" winpe
ssh -N -L 5900:127.0.0.1:5900 -o HostName=… winpe   # VNC
```

## Trying a build without a machine

[test-vm.sh](test-vm.sh) boots the ISO in a KVM virtual machine inside a
container, with an empty disk attached:

```
./test-vm.sh start
./test-vm.sh wait
WINPE_HOST=127.0.0.1 WINPE_PORT=2222 ./winpe.sh ssh ver
./test-vm.sh stop
```

`./test-vm.sh shot FILE.png` shows the VM's screen while it is still booting.

## Factory tools

[smi-mptool.md](smi-mptool.md) is the way a Silicon Motion SATA SSD was
re-flashed with its vendor's mass-production tool from this image.

## Limits

- Windows PE has no `tasklist`, `taskkill` or `whoami`; PowerShell's
  `Get-Process` and `Stop-Process` stand in for the first two. `sc`,
  `netstat`, `reg`, `wmic` and `diskpart` are there.
- Everything runs as SYSTEM, and changes are lost at reboot: the X: drive
  is a RAM disk.
- The network needs a driver in Hiren's image or one passed with `-d`.
- The boot medium can disappear while the PE runs (Hiren's `Y:` drive), so the
  `-x` files are also copied to `X:\Remote\extra` at startup. They take RAM
  there.
- A disk with a broken controller can make `wmic` and PowerShell disk queries
  hang for minutes.
- `winpe.sh type` goes through the PE's keyboard layout. On the Hungarian one
  `<` and `}` do not arrive, and a program with Ctrl+Alt shortcuts takes the
  AltGr characters (`#`, `&`, `*` ...) as shortcuts. Paths come through.
