---
name: scratch
description: Never install anything on the host machine — no apt/dnf/pacman/brew, no `pip install` outside a venv, no `npm -g`, no `curl | sh`. When a tool you need is missing, or you want to try something that would leave files behind, use the `scratch` command to do it in a throwaway container (`scratch install`, `scratch run`) or a Python venv (`scratch venv`), then delete it. Reach for this the moment you are about to install a package, a runtime or a CLI, and before writing a "you'll need to install X first" instruction. Works the same natively and inside a flatpak sandbox.
---

# Don't install on the host

The machine is not yours to change. Anything you install stays after you are
gone, and whoever owns it did not agree to it.

Call it by its full path — that form works everywhere:

```bash
S=~/.claude/skills/scratch/scratch
$S install ripgrep jq     # packages, in a throwaway box
$S run 'rg --version'     # run something there
$S venv                   # a Python venv, when only pip is needed
$S list                   # what exists, so it can be cleaned up
$S rm                     # delete this directory's box
```

The bare name `scratch` is also symlinked into `~/.local/bin`, but that only
helps when the directory is on PATH, and under opencode's sandboxing rule a
bare name is refused outside this skill's own repository. The full path has
neither problem.

## Which one

**A container** (`install` / `run`) for anything that is a system package, a
compiler, a CLI, a service, or a distro-specific experiment. It mounts the
current directory at `/work` and starts there, so your project files are
present and writable, and files you create come out owned by you. It is
per-directory: separate projects get separate boxes.

**A venv** (`venv`) when the need is only Python packages. Cheaper than a
container, and no daemon involved. Use it without activating anything — call
`<venv>/bin/pip` and `<venv>/bin/python` directly, so nothing leaks between
commands.

`scratch run` with a single argument treats it as a shell line
(`scratch run 'a && b | c'`); with several it runs them as an argv, so quoting
survives (`scratch run python3 -c 'print(1)'`).

## When you are done

Run `scratch rm`. If you are unsure what is lying around, `scratch list` shows
every box and venv this created, with the directory each belongs to.

## If it cannot work

The command says so plainly — no podman reachable, no way out of a sealed
container. Report that instead of falling back to installing on the host. If
the user explicitly tells you to install on the host, that is their call to
make; the rule is that you do not make it for them.
