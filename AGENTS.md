# AGENTS.md

The rules for working on this repository. Reply in the language the user
writes in; everything written into the repository is in English. The shared
rules come first; this repository's own rules, and what to read for a task,
follow below the line that closes them. [README.md](README.md) is the map of
the repository.

## Keep it publishable

The repository is public: it may be
mirrored, and history is forever. No secret, address, MAC, serial number,
domain, user name, person's name or absolute home path goes into a commit,
comment or document; use placeholders (`<your-forge>`, `<lan-subnet>`,
`aa:bb:cc:dd:ee:ff`, `~/…`). The values live in untracked files, which are
never printed, pasted or committed. Passwords and keys live in KeePassXC,
never in the repository or in `work/`. `scripts/check.sh` fails on anything
that looks like one; private patterns go in the untracked
`.secret-patterns.local`.

## Changes go through the playbook

Edit the role, template or host settings, then apply them with the
playbook: a file changed by hand on a machine is overwritten by the next run.
Preview with `--check --diff` first. Fix an error's cause; never hide it with
a log filter or a stand-in answer. Apply from a committed tree.

## SSH and root

Reuse the SSH master connection: never `-o ControlMaster=no` or a ControlPath
of your own, as each new connection has KeePassXC ask the user. Over SSH use
`pkill -x NAME`, never `-f`: the pattern matches the remote shell's own
command line. Run root steps yourself, in one sudo call through the user's
password dialog, and before it say how many dialogs come and for which host;
leave the user only what needs a secret typed or a person at the machine.

## Long runs stay visible

Run what takes more than a minute or two as a background task, its output
neither redirected nor filtered, so the user can follow it live and the
session can still answer; read the output when it ends. Run output is not
saved to files. Check that the task really started; a watcher reports
silence and stalls as well as the end.

## A check shows the result, not that something ran

A change passes on the outcome it is for, compared with a known-good
reference: a file against its expected contents, a service against an
answer it gives. That a command exited 0 does not show it worked; what the
user reports from a screen is a result too. Write "works" or "done" into the
repository only from such a check.

## Working files go in work/

An agent's own temp directory may not be on the host's filesystem, so a path
reported from there is one the user cannot open. Downloads, images and test
harnesses go in `work/`: the directory is committed, its contents are
gitignored, and anything in it can be deleted at any time. Secrets stay out
of it. Nothing that must last (a key, state) goes in `/tmp`; say where such a
file is. Open items, plans and dated checks go in `work/later.md`, in the
language of the conversation; never a TODO file or a plans section in the
repository. Files the work keeps needing go into the repository.

## Commits

Subject `<area>: <summary>` in lower case, body saying why. Commit as the work
goes, straight to main unless several commits belong together; push only after
the user has looked at it, unless they say otherwise. Add files by name and
read `git diff --cached --stat` before committing, so no generated file goes
in. No upstream issue or PR reference in a commit: a mirror would leave a
trace in that project. Run `scripts/check.sh` before pushing: it is exactly
what CI runs.

## Comments and documents

A comment says what the code does and why the tricky part is so, in a line or
two. A fact has one home and the others link to it: a script's header
describes the script, a document links to it rather than repeating it, and
the README stays a map.

## Scripts carry their extension

A script is `NAME.sh` or `NAME.py`, a template of one `NAME.sh.j2`, so that
the checks find it by its name; the command it is installed as may drop the
extension. A file goes without one only where something requires the bare
name: an initramfs hook, a `run-parts` directory, a file in an image's
overlay tree.

## Files the template manages

Files that say "Managed by repo-template", and this file above the line that
closes the shared rules, are overwritten by the template's next update:
change them in repo-template. This repository's own checks go in `scripts/check.sh`,
its secret-scan exceptions in `.secret-allow`.

<!-- Managed by repo-template above this line; this repository's own rules follow. -->

## This repository
<<<<<<< before updating

Read only what the task needs:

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

## Publishing here

The forge mirrors every push to GitHub. A machine's identifiers live in the
untracked `host_vars/<host>/local.yml`; a new machine gets no more detail in
the repository than the existing ones.

## The playbook here

[docs/apply.md](docs/apply.md) gives the options per host. On
`desktop-bazzite` bring any hand-made difference the dry run shows into the
repository before a full run. The password dialog is
`--become-password-file scripts/sudo-askpass.sh`, or `pkexec` for a single
command.

## Upstream

Nothing goes to another project (patch, issue, merge request, comment) from an
agent: draft it short and friendly, the user reviews and sends it; say where
and when. Check the project's AI policy first: Mesa's `AGENTS.md` forbids
AI-written code in nouveau.

## Working on a remote machine

- **Keep it awake**: `scripts/awake-lock.sh HOST` before anything else, again
  after every reboot or resume, `off` when the work is done. The lock is shared
  with other sessions: one that was already on stays on.
- **Call the user** with `scripts/notify.sh TITLE TEXT` on the machine they
  sit at before a step that waits for them (a password dialog, a LUKS
  passphrase after a reboot).
- **Before a reboot**, say in one line what the screen will show and what the
  user has to do. Ask the user to boot a live system on `laptop-old`.
- **Testing Brave** with another `--user-data-dir` needs its own
  `XDG_DATA_HOME` too, or it overwrites the user's web-app launchers.
- **On a GPU test** a decoded picture is compared with the frame a reference
  decoder gives, and a "striped" or "no picture" from the user stops the run.
=======

Read only what the task needs:

| For | Read |
|---|---|
| What the repository is, its layout, the commands | [README.md](README.md) |
>>>>>>> after updating
