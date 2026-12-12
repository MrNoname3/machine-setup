# etckeeper role — version-control /etc with git

Puts the whole `/etc` directory of a Debian-family host under **git**, so
every change is tracked and recoverable, including the ones the playbook does
not make (manual tweaks, package scripts, GUI-written config).

## What the role does

- Installs `etckeeper` + `git`.
- Sets `VCS="git"` and keeps daily autocommits on in
  `/etc/etckeeper/etckeeper.conf`.
- Runs `etckeeper init` once (creates `/etc/.git`).
- Commits the current state of `/etc` (only when there are uncommitted changes,
  so re-runs stay idempotent / `changed=0`).

Installing the package also wires up the **apt hooks** automatically
(`/etc/apt/apt.conf.d/05etckeeper`, `99etckeeper`): `/etc` is committed
**before and after every package operation**, plus a **daily autocommit**
(systemd `etckeeper.timer`). No manual commits needed for normal use.

## SECURITY — the repo is local and secret-bearing

`/etc/.git` is **root-only** (`0700`) and lives only on the machine. It
captures files that contain secrets:

- `/etc/shadow`, `/etc/gshadow`
- `/etc/cryptsetup-keys.d/` (the data disks' auto-unlock keyfiles)
- WireGuard private keys under `/etc/NetworkManager/system-connections/`

**It is never pushed.** `PUSH_REMOTE` is left empty on purpose: no remote,
local history and rollback only.

## Everyday use

`sudo etckeeper vcs <git command>` is git inside `/etc` as root:

```sh
sudo etckeeper vcs log -p -- resolv.conf               # what changed in one file
sudo etckeeper commit "before tweaking sshd_config"    # a manual snapshot
sudo etckeeper vcs checkout -- ssh/sshd_config          # undo one file
```

Ownership and permissions, which git does not track, are kept in
`/etc/.etckeeper`; volatile files are excluded by `/etc/.gitignore`, which
etckeeper manages.
