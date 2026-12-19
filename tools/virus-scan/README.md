# virus-scan — ClamAV on demand, in a throwaway container

[virus-scan.sh](virus-scan.sh) scans a downloaded file, a directory or a whole
machine with [ClamAV](https://www.clamav.net/) from the official
`docker.io/clamav/clamav:stable` image, and lists what it finds. Nothing is
installed and nothing keeps running: each run is a container that is removed
when it ends. It never deletes or moves a file; deciding what to do with a hit
is left to you.

ClamAV knows the common malware well (Windows executables, Office macros,
phishing attachments, archives), new or targeted malware much less; "nothing
found" means nothing known was found.

## Use

On this machine, from the repository:

```
tools/virus-scan/virus-scan.sh ~/Downloads/setup.exe
tools/virus-scan/virus-scan.sh ~/Downloads
tools/virus-scan/virus-scan.sh --root /          # the whole machine, as root
tools/virus-scan/virus-scan.sh --offline FILE    # no signature update first
```

On another one, as the user and without copying anything there:

```
ssh HOST 'sh -s -- ~/Downloads' < tools/virus-scan/virus-scan.sh
```

A `--root` scan asks for the sudo password, so it runs from a terminal:
`ssh -t HOST` and the script from that machine's checkout of this repository.
The exit status is clamscan's: 0 nothing found, 1 something found, 2 an error.
The machine needs only Podman, which the `containers` role sets up.

## How it works

- **Signatures** are kept in `~/.cache/virus-scan/db` (about 170 MB). The
  first run copies the ones the image ships, and each run updates them with
  `freshclam` first, which downloads only the newest daily signatures.
- **The scan** has no network and every capability dropped but
  `DAC_READ_SEARCH`, and nothing it is given can be written: each path and
  each mount below it (a data disk, a bind-mounted `~/Downloads`) is mounted
  read-only on its own, since Podman's read-only flag covers only the top one.
  SELinux labels are left alone (`label=disable`) rather than relabelling
  your files.
- **As a user** files only root can read are reported with a `Can't open`
  warning and exit status 2, so a whole-machine scan needs `--root`. Root's
  Podman is handed the user's copy of the image and drops it afterwards, so
  root's image store is left as it was.
- **A scan of `/`** skips `/proc`, `/sys`, `/dev`, `/run` (USB sticks too) and
  Bazzite's `/sysroot` (the system a second time), but crosses into mounted
  data disks: name the directories instead to leave them out.
- **Cost**: loading the signatures takes about 10 seconds and 1–1.5 GB of
  memory, too much for a 2 GB machine such as the Miix tablet: scan its files
  from another machine. Files over 2 GB are skipped, a limit of ClamAV.

## Removing it

```
rm -rf ~/.cache/virus-scan
podman image rm docker.io/clamav/clamav:stable
```
