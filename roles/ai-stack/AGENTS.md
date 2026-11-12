# ai-stack — notes for coding agents

Machine-wide rules — commit discipline, no host installs — live in `rules/` and
are installed globally by `scripts/install-agent-rules.sh`. What follows is
specific to this repository.

## CI runs on a self-hosted Gitea, not GitHub

Nothing about a build is visible in the working tree, so never try to answer
"did CI pass" by reading files — query the server with the `gitea` skill's
`gitea-api` command, which authenticates itself and needs no token:

```bash
gitea-api ci        # latest run: status and conclusion
gitea-api ci log    # the failing job's log
gitea-api ci rerun  # re-run failed jobs (only helps a transient failure)
```

The same command covers repositories, branches, issues and pull requests — see
the skill for the full list. Where the bare name is not on PATH, call it at
`~/.claude/skills/gitea/gitea-api`.

## Checks run from scripts/check.sh

`./scripts/check.sh` is the gate CI runs: shellcheck over every tracked shell
script (the skills' executables included), yamllint over the workflows and a
secret scan, in a repo-local toolchain it builds on first use. Its shared
steps come from repo-template; files that say "Managed by repo-template" are
overwritten by its next update, so change them there.

## A service is one file

`services/<name>/<name>.container` is the service definition. `setup.sh`,
`uninstall.sh` and `status.sh` take service names, none given meaning all of
them, and read what they need out of the quadlet — including which state
directories to create, which come from its `Volume=` lines. (`logs.sh` follows
one service at a time.) Adding a service means adding that one file; there are
no per-service scripts to write.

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
