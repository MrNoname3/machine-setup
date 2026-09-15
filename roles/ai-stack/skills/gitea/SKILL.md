---
name: gitea
description: Query and manage a self-hosted Gitea instance with the `gitea-api` command — repositories, settings, branches, issues, pull requests, and CI (Actions) runs, job logs and re-runs. Authentication is automatic, so no token, API key or environment variable is needed or should be looked for. Use this for any Gitea question, including "why did CI fail".
---

# Gitea management

Use `gitea-api` (already on PATH) for all Gitea API work.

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
gitea-api repo list [LIMIT]
gitea-api issue list <owner/repo>
gitea-api issue create <owner/repo> "<TITLE>" ["<BODY>"]
gitea-api pr list <owner/repo>

# anything else — raw API, PATH is what follows /api/v1:
gitea-api GET   /repos/<owner>/<repo>/branches
gitea-api PATCH /repos/<owner>/<repo> '{"website":"https://example.com"}'
```

## CI / Actions

Investigating a failed build, newest run first:

```bash
gitea-api GET /repos/<o>/<r>/actions/runs?limit=5       # incl. queued runs
gitea-api GET /repos/<o>/<r>/actions/tasks?limit=5      # started/finished only
gitea-api GET /repos/<o>/<r>/actions/runs/<run>/jobs    # job ids + conclusion
gitea-api GET /repos/<o>/<r>/actions/jobs/<job>/logs    # the actual error
```

`tasks` gives the friendlier summary (`status`, `run_number`, `head_branch`,
`display_title` in one place) but omits runs that are still **queued** — so a
just-pushed commit looks like it produced no run at all. Use `runs` when a
build seems missing. Read the job log before guessing at a cause; the failing
command and its output are in there.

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
