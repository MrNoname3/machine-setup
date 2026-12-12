# gitea-act-runner — notes for coding agents

<<<<<<< before updating
The README covers installing and operating the runner. What follows is what an
agent working on this repository needs and cannot read off the files.
=======
The rules for working on this repository. Reply in the language the user
writes in; everything written into the repository is in English. The shared
rules come first; this repository's own rules, and what to read for a task,
follow below the line that closes them. [README.md](README.md) is the map of
the repository.
>>>>>>> after updating

## Generated files: edit the source, then run setup.sh

<<<<<<< before updating
`config.yaml` and the installed quadlets
(`~/.config/containers/systemd/gitea-runner.container` and `.network`) are
written by `scripts/setup.sh` from `config.yaml.template`,
`gitea-runner.container`, `gitea-runner.network` and `runner.env`. Edit those,
never the output.

Running `setup.sh` restarts the runner, and a restart cancels every job in
progress on it. Check that nothing is running first. A job's container is
not enough to go by: after it is gone the runner still reports the result,
then removes the job's two `GITEA-ACTIONS-TASK-*` volumes. A job is over when
the Actions API shows it `completed`, or `podman volume ls` no longer lists its
volumes.

The checkout's absolute path is baked into the installed quadlet. After moving
the checkout, run `setup.sh` from the new location; until then the service
still points at the old one.

## Secrets, and a public mirror

`runner.env` holds the registration token and `data/.runner` the runner's
identity. Never print, paste or commit either. To read one setting, read that
key alone, as `setup.sh`'s `read_env` does, not the whole file.

The repository is mirrored to a public GitHub repository. No private hostname,
IP address, username or absolute home path goes into a commit, a comment or a
document; examples use placeholders such as `gitea.example.com`.

## A failed job is often the runner, not the workflow

Build results are not in the working tree; ask the forge's Actions API (with
the `gitea` skill installed: `gitea-api ci`, `gitea-api ci log`).

The runner host is part of every build. When a job fails at "Set up job", or at
its first `uses:` step before any of the workflow's own commands ran, look at
the host first: whether `gitea-runner.service` is active, which Podman and
Buildah versions are installed, what `scripts/logs.sh` shows. The README's
Troubleshooting section lists the known failure signatures.

Several runners can serve the same label, and the server hands each job to
whichever is free, so a job may have run on another machine; the job's
`runner_name` in the Actions API says which.

Podman and systemctl act on the host's user session. From a sandboxed shell (a
Flatpak editor's terminal, a toolbox) they can be missing or reach a different
instance, so get to the host before concluding the runner is down.

## Resource limits: measure before changing them

`CI_JOB_MEMORY`, `CI_JOB_CPUS` and `CI_RUNNER_CAPACITY` are set from observed
usage, not estimates. To size them, start a representative heavy workflow with
`workflow_dispatch`, sample `podman stats --no-stream` for the
`GITEA-ACTIONS-TASK-*` containers every ten seconds or so until it finishes,
and watch the host's load average alongside. Compare each job's peak with the
caps, and the run's duration with the jobs' `timeout-minutes`.

To measure one machine while other runners share its label, stop the others
for the duration, or the jobs may land on them instead.
=======
The repository is public: it may be
mirrored, and history is forever. No secret, address, MAC, serial number,
domain, user name, person's name or absolute home path goes into a commit,
comment or document; use placeholders (`<your-forge>`, `<lan-subnet>`,
`aa:bb:cc:dd:ee:ff`, `~/…`). The values live in untracked files, which are
never printed, pasted or committed. Passwords and keys live in KeePassXC,
never in the repository or in `work/`. `scripts/check.sh` fails on anything
that looks like one; private patterns go in the untracked
`.secret-patterns.local`.
>>>>>>> after updating

## Long runs stay visible

<<<<<<< before updating
An agent's own temp directory may not be on the host's filesystem, so a path
reported from there is one the user cannot open. Test harnesses, measurement
results and captured logs go in `work/`: the directory is committed, its
contents are gitignored, and everything in it can be deleted at any time.
Secrets stay out of it: it is plain, unencrypted, inside a published repository.

## Commits

Subject `<area>: <summary>` in lower case (`runner:`, `ci:`, `docs:`,
`renovate:`, `editor:`), with the body saying why. No `[skip ci]`: the secret
scan in `scripts/check.sh` reads every tracked file, so any change can fail it.
Before pushing, run `scripts/check.sh`: it is exactly what
`.github/workflows/ci.yml` runs.
=======
Run what takes more than a minute or two as a background task, its output
neither redirected nor filtered, so the user can follow it live and the
session can still answer; read the output when it ends. Run output is not
saved to files. Check that the task really started; a watcher reports
silence and stalls as well as the end.
>>>>>>> after updating

## English

<<<<<<< before updating
Everything here is written in English, comments included, whatever language
the conversation is held in.

## Files the template manages

`scripts/lib/gate.sh`, `scripts/ensure-venv.sh`, `.github/workflows/ci.yml`
and the other files that say "Managed by repo-template" are overwritten by the
template's next update. Change them in repo-template; this repository's own
checks go into `scripts/check.sh`, its own secret-scan exceptions into
`.secret-allow`.
=======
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

Read only what the task needs:

| For | Read |
|---|---|
| What the repository is, its layout, the commands | [README.md](README.md) |
>>>>>>> after updating
