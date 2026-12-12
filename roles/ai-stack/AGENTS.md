# ai-stack — notes for coding agents

<<<<<<< before updating
Machine-wide rules — commit discipline, no host installs — live in `rules/` and
are installed globally by `scripts/install-agent-rules.sh`. What follows is
specific to this repository.
=======
The rules for working on this repository. Reply in the language the user
writes in; everything written into the repository is in English. The shared
rules come first; this repository's own rules, and what to read for a task,
follow below the line that closes them. [README.md](README.md) is the map of
the repository.
>>>>>>> after updating

## CI results live on the forge

<<<<<<< before updating
Nothing about a build is visible in the working tree, so never try to answer
"did CI pass" by reading files — ask the forge the repository is pushed to.
On Gitea, the `gitea` skill's `gitea-api` command authenticates itself and
needs no token:

```bash
gitea-api ci        # latest run: status and conclusion
gitea-api ci log    # the failing job's log
gitea-api ci rerun  # re-run failed jobs (only helps a transient failure)
```

Where the bare name is not on PATH, call it at
`~/.claude/skills/gitea/gitea-api`. On a GitHub mirror, `gh run list` and
`gh run view --log-failed` answer the same questions.

## Checks run from scripts/check.sh

`./scripts/check.sh` is the gate CI runs: shellcheck over every tracked shell
script (the skills' executables included), yamllint over the workflows and a
secret scan, in a repo-local toolchain it builds on first use. Its shared
steps come from repo-template; files that say "Managed by repo-template" are
overwritten by its next update, so change them there.

## A service is one file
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

## Long runs stay visible

Run what takes more than a minute or two as a background task, its output
neither redirected nor filtered, so the user can follow it live and the
session can still answer; read the output when it ends. Run output is not
saved to files. Check that the task really started; a watcher reports
silence and stalls as well as the end.
>>>>>>> after updating

`services/<name>/<name>.container` is the service definition. `setup.sh`,
`uninstall.sh` and `status.sh` take service names, none given meaning all of
them, and read what they need out of the quadlet — including which state
directories to create, which come from its `Volume=` lines. (`logs.sh` follows
one service at a time.) Adding a service means adding that one file; there are
no per-service scripts to write.

<<<<<<< before updating
Quadlets carry a `__SERVICE_DIR__` placeholder that `setup.sh` substitutes, so
one is never copied into `~/.config/containers/systemd/` by hand.

## Working files go in work/

An agent's own temp directory is not on the host's filesystem, so a path
reported from there is one the user cannot open. Generated audio, a one-off
script, a captured log belong in `work/`: the directory is committed, its
contents are gitignored.

## English

Everything here is written in English, comments included, whatever language
the conversation is held in.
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
