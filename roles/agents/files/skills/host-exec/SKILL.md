---
name: host-exec
description: Find out whether this shell is the real machine or a container/flatpak sandbox view of it, and run commands on the host when it is a sandbox. Use `host-exec --check` before concluding that a program is not installed, a service is not running, a port is closed or a file does not exist — inside a sandbox all four look true when they are false. Safe and accurate on a native machine too, where it reports "native" and runs commands unchanged.
---

# Am I sandboxed, and how do I reach the host?

```bash
host-exec --check              # where am I, and does a way out exist
host-exec <command> [args...]  # run it on the host — or directly, if native
```

Call it by its full path, `~/.claude/skills/host-exec/host-exec`, which always
works. The bare name is symlinked into `~/.local/bin`, but that needs the
directory on PATH, and opencode's sandboxing rule refuses a bare name outside
this skill's own repository.

Reaching the host is not permission to change it: never use this to install
packages on the host. That is what the `scratch` skill is for.

## When to run `--check`

Before you explain away any of these:

- a command "is not installed" — it may be installed on the host
- a service, container or unit "is not running" — you may be looking at a
  different systemd or podman
- a port "is closed", a device "is missing", a config file "does not exist"

A sandbox produces exactly these symptoms, and they are indistinguishable from
the real thing without asking. **Ask before you conclude.**

## What the answer means

`--check` reports one of three situations:

- **native** — this shell is the machine. Nothing to work around; run commands
  as usual. `host-exec <cmd>` still works and changes nothing, so a script may
  call it unconditionally.
- **a sandbox with a way out** — prefix host commands with `host-exec`. Watch
  the caveats it prints: the sandbox has its own `/tmp`, its own
  `$XDG_CONFIG_HOME` and a different `$PATH`, so a file you write here can be
  invisible there, and a program installed there looks missing here. `$HOME` is
  normally shared, so put files both sides need under it.
- **a sandbox with no way out** — the host is genuinely unreachable. Say that,
  rather than reporting whatever you were looking for as absent or broken.

Never claim to be sandboxed without running `--check`, and never assume the
reverse either: on a native machine inventing a sandbox wastes just as much
time as missing one.
