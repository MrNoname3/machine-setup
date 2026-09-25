---
name: gitea
description: Query and manage a self-hosted Gitea instance with the `gitea-api` command — repositories, settings, branches, issues, pull requests, and CI (Actions) runs, job logs and re-runs. Authentication is automatic, so no token, API key or environment variable is needed or should be looked for. Use this for any Gitea question, including "why did CI fail".
---

# Gitea management

Use `gitea-api` for all Gitea API work. Call it by its full path,
`~/.claude/skills/gitea/gitea-api`, which always works. The bare name is
symlinked into `~/.local/bin`, but that needs the directory on PATH, and
opencode's sandboxing rule refuses a bare name outside this skill's own
repository. A `command not found` means the PATH, not a missing install.

**Authentication is automatic.** You do not need a token and must not go
looking for one: the wrapper reads the credential itself, passes it to curl
over stdin so it never shows up in `ps`, and scrubs it from everything it
prints. Never `cat ~/.git-credentials`, never run `git credential fill`, never
hand-build a curl call with an auth header — that would leak the token into
the transcript, which is exactly what this exists to prevent. Plain
`git push`/`pull`/`clone` need no wrapper either; they authenticate on their
own.

```bash
gitea-api whoami
gitea-api repo get <owner/repo>
gitea-api repo create <name> [DESCRIPTION]        # private
gitea-api repo describe <owner/repo> "<TEXT>"
gitea-api repo list [LIMIT] [--json]              # a table, 30 by default
gitea-api issue list <owner/repo>
gitea-api issue create <owner/repo> "<TITLE>" ["<BODY>"]
gitea-api pr list <owner/repo>

# anything else — raw API, PATH is what follows /api/v1:
gitea-api GET   /repos/<owner>/<repo>/branches
gitea-api PATCH /repos/<owner>/<repo> '{"website":"https://example.com"}'
```

`repo list --json` prints the raw array instead of the table. Without the
read:user scope it falls back to /repos/search, which returns the repositories
the token can see rather than only its owner's.

## CI / Actions

Start here — no ids, paths or URLs needed. Inside a checkout the repository is
taken from `origin`; for another repo (or outside a checkout) pass
`owner/repo` — it may appear in any argument position, before or after the
subcommand:

```bash
gitea-api ci                       # latest run: status, conclusion, branch, url
gitea-api ci log [full]            # the failing job's log; `full` for all of it
gitea-api ci rerun                 # re-run the failed jobs
gitea-api ci all                   # one line per repository you can see
gitea-api ci <owner/repo>          # specific repo, no subcommand needed
gitea-api ci log <owner/repo>      # another repo's failing log
gitea-api ci full <owner/repo> log # order does not matter
```

`ci all` is the one-command answer to "check my repos' CI": one line per
repository with its latest run's number, state and workflow, `no CI runs` where
there are none, and `error (HTTP …)` where the repository could not be asked.

**Read the log before guessing at a cause.** The failing command and its
output are in there; a guessed diagnosis is worse than none.

Re-running only helps a genuinely transient failure (a flaky network, a
runner that died). A real code fault will fail again — fix the code instead.

The underlying endpoints, if you need something the above does not cover:

```bash
gitea-api GET /repos/<o>/<r>/actions/runs?limit=5       # incl. queued runs
gitea-api GET /repos/<o>/<r>/actions/tasks?limit=5      # started/finished only
gitea-api GET /repos/<o>/<r>/actions/runs/<run>/jobs
gitea-api GET /repos/<o>/<r>/actions/jobs/<job>/logs
```

Note `tasks` omits runs that are still **queued**, so a just-pushed commit can
look like it produced no run at all — use `runs` when a build seems missing.

Re-running (only useful if the failure was transient; a genuine code fault
will just fail again, so fix the code instead):

```bash
gitea-api POST /repos/<o>/<r>/actions/runs/<run>/rerun
gitea-api POST /repos/<o>/<r>/actions/runs/<run>/rerun-failed-jobs
gitea-api POST /repos/<o>/<r>/actions/workflows/<file.yml>/dispatches '{"ref":"main"}'
```

## Notes

Output is raw JSON; pipe through `jq` when you need one field. Errors are
self-explanatory — act on what they say.

A `403` naming a scope (e.g. `required=[read:issue]`) means the stored token
lacks it, not that the wrapper is broken. Widen it in Gitea only if that
access is genuinely needed.

Host comes from `$GITEA_HOST`, else `~/.config/gitea-api/host`, else the
current repo's https `origin`.
