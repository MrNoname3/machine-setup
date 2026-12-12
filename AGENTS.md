# AGENTS.md

The rules for working on this repository. Reply in the language the user
writes in; everything written into the repository is in English. Read only
what the task needs:

| For | Read |
|---|---|
| What the repository is, its layout, where to change what | [README.md](README.md) |
| Installing a machine | [docs/install.md](docs/install.md) |
| Running the playbook | [docs/apply.md](docs/apply.md) |
| A role, a tool | its `README.md`, else the header of `defaults/main.yml` |
| Open items and plans | `work/later.md` (untracked; search it, it is long) |

The long documents (`roles/graphics`, `roles/appimages`, `tools/mmiotrace-live`
and its subdirectories, `tools/gpu-tune`, `tools/mem-tune`) are reference
material: search them for the section the task needs, do not read them whole.

## Keep it publishable

The repository is public: the forge mirrors every push to GitHub, and history
is forever. No secret, address, MAC, serial number, domain, user name,
person's name or absolute home path goes into a commit, comment or document;
use placeholders (`gitea.example`, `aa:bb:cc:dd:ee:ff`, `~/…`). A new machine
gets no more detail than the existing ones. Identifiers live in the untracked
`host_vars/<host>/local.yml`, which is never printed, pasted or committed;
passwords and keys live in KeePassXC, never here or in `work/`.
`scripts/check.sh` fails on anything that looks like an identifier.

## Changes go through the playbook

Edit the role or host_vars, then `./scripts/apply.sh <host>`
([docs/apply.md](docs/apply.md)): a file changed by hand on a machine is
overwritten by the next run. On `desktop-bazzite` run `--check --diff` first
and bring any hand-made difference into the repository before a full run.
Run the playbook and root steps yourself, without a terminal
(`--become-password-file scripts/sudo-askpass.sh`, `pkexec`); leave the user
only what needs a secret typed or a person at the machine.

## Working on a remote machine

- **Keep it awake**: `scripts/awake-lock.sh HOST` before anything else, again
  after every reboot or resume, `off` when the work is done. The lock is shared
  with other sessions: one that was already on stays on.
- **Reuse the SSH master connection**: never `-o ControlMaster=no` or a
  ControlPath of your own; each new connection has KeePassXC ask the user.
- **Over SSH use `pkill -x NAME`**, never `-f`: the pattern matches the remote
  shell's own command line. Check the PID before a kill.
- **Call the user** with `scripts/notify.sh TITLE TEXT` on the machine they
  sit at before a step that waits for them (a password dialog, a LUKS
  passphrase after a reboot).
- **Before a reboot**, say in one line what the screen will show and what the
  user has to do. Ask the user to boot a live system on `laptop-old`.
- **Testing Brave** with another `--user-data-dir` needs its own
  `XDG_DATA_HOME` too, or it overwrites the user's web-app launchers.

## Long runs stay visible

Run what takes more than a minute or two (an apply, a build, a wait for a
machine) as a background task, its output neither redirected nor filtered, so
the user can follow it live and the session can still answer; read the output
when it ends. Run output is not saved to files. Check that the task really
started; a watcher reports silence and stalls as well as the end.

## A check shows the result, not that something ran

A test passes on the outcome it is for, compared with a known-good
reference: a decoded picture against the frame a reference decoder gives, a
file against its expected contents. That a decoder was picked, a picture
moved or a command exited 0 does not show it worked. What the user reports
from a test machine's screen is a result too: a "striped" or "no picture"
stops the run. Write "works" into the repository only from a check of the
outcome.

## Working files go in work/

Downloads, disk images and test harnesses go in `work/`: the
directory is committed, its contents are gitignored. Nothing that must last
(a key, state) goes in `/tmp` or an agent's own temp directory; say where
such a file is. Open items, plans and dated checks go in `work/later.md`, in
the language of the conversation; never a TODO file or a plans section in the
repository. Files the work keeps needing go into the repository, unless they
are secrets or may not be redistributed (vendor firmware).

## Commits

Subject `<area>: <summary>` in lower case, body saying why. Commit as the work
goes, straight to main unless several commits belong together; push only after
the user has looked at it, unless they say otherwise. Add
files by name and read `git diff --cached --stat` before committing, so no
generated file (`.pyc`) goes in. No upstream issue or PR reference in a
commit: the public mirror would leave a trace in that project. Run the full
`scripts/check.sh` before pushing; it is exactly what CI runs.

## Upstream

Nothing goes to another project (patch, issue, merge request, comment) from an
agent: draft it short and friendly, the user reviews and sends it; say where
and when. Check the project's AI policy first: Mesa's `AGENTS.md` forbids
AI-written code in nouveau.

## Comments and documents

A comment says what the code does and why the tricky part is so, in a line or
two. A fact has one home and the others link to it: a script's header
describes the script, a role's README or `defaults/main.yml` the role, a
host's `main.yml` header its hardware; [README.md](README.md) stays a map.

## Scripts carry their extension

A script is `NAME.sh` or `NAME.py`, a template of one `NAME.sh.j2`, so that
the checks find it by its name; the command it is installed as may drop the
extension through `dest:`. A file goes without one only where something
requires the bare name: an initramfs hook, a `run-parts` directory, a file in
an image's overlay tree.

## Files the template manages

`scripts/lib/gate.sh`, `scripts/ensure-venv.sh`, `.github/workflows/ci.yml`
and the other files that say "Managed by repo-template" are overwritten by its
next update: change them in repo-template. This repository's own checks go in
`scripts/check.sh`, its secret-scan exceptions in `.secret-allow`.
