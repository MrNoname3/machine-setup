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

## A service is one file

`services/<name>/<name>.container` is the service definition. `setup.sh`,
`uninstall.sh` and `status.sh` take service names, none given meaning all of
them, and read what they need out of the quadlet — including which state
directories to create, which come from its `Volume=` lines. (`logs.sh` follows
one service at a time.) Adding a service means adding that one file; there are
no per-service scripts to write.

Quadlets carry a `__SERVICE_DIR__` placeholder that `setup.sh` substitutes, so
one is never copied into `~/.config/containers/systemd/` by hand.

## Working files go in scratch/

An agent's own temp directory is not on the host's filesystem, so a path
reported from there is one the user cannot open. Generated audio, a one-off
script, a captured log belong in `scratch/`: the directory is committed, its
contents are gitignored. This is unrelated to the `scratch` *skill*, which
runs throwaway containers.

## English

Everything here is written in English, comments included, whatever language
the conversation is held in.
