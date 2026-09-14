---
name: gitea
description: Manage a self-hosted Gitea instance (repositories, descriptions, pull requests, issues) through an authenticated API wrapper that never exposes the access token. Use whenever a task involves Gitea repo settings, creating repos, reading or filing issues/PRs, or any Gitea REST API call. Do NOT read the credential file or run `git credential` directly — use the wrapper.
---

# Gitea management

All Gitea API work goes through the `gitea-api` wrapper, which lives next to
this file and is also installed as `~/.local/bin/gitea-api` (on PATH).

## The one rule

**Never handle the token yourself.** Do not `cat ~/.git-credentials`, do not run
`git credential fill`, do not build your own `curl` call with an Authorization
header. The wrapper reads the credential, passes it to curl over stdin (so it
never appears in `ps`), and scrubs it from everything it prints. That is the
entire point: the token must never reach a transcript, a log, or an agent's
context.

Plain git operations (`git push`, `git pull`, `git clone`) already authenticate
through the credential helper on their own — they need no wrapper.

## Usage

```bash
gitea-api whoami                                   # authenticated user
gitea-api repo get <owner/repo>                    # repository details
gitea-api repo create <name> [DESCRIPTION]         # new private repo
gitea-api repo describe <owner/repo> "<TEXT>"      # set the description
gitea-api repo list [LIMIT]                        # your repositories
gitea-api issue list <owner/repo>
gitea-api issue create <owner/repo> "<TITLE>" ["<BODY>"]
gitea-api pr list <owner/repo>

# Anything not covered above — the raw API, PATH is whatever follows /api/v1:
gitea-api GET    /repos/<owner>/<repo>/branches
gitea-api POST   /repos/<owner>/<repo>/issues '{"title":"...","body":"..."}'
gitea-api PATCH  /repos/<owner>/<repo> '{"website":"https://example.com"}'
gitea-api DELETE /repos/<owner>/<repo>/issues/comments/123
```

Output is the raw JSON response. Pipe it through `python3 -m json.tool` or
`jq` when you need to read a single field.

## Which host it talks to

Resolved in this order:

1. `$GITEA_HOST`
2. `~/.config/gitea-api/host`
3. the host of the current repository's `origin` remote, if it is an https URL

So inside a checkout of a Gitea-hosted repo it just works; elsewhere, set
`GITEA_HOST`.

## Token scope matters

The wrapper can only do what the stored token is allowed to do. A narrow token
is good practice, but it means some commands return `HTTP 403` with a message
naming the missing scope, for example:

```
token does not have at least one of required scope(s), required=[read:issue]
```

That is not a bug in the wrapper — widen the token in Gitea
(*Settings → Applications → Access Tokens*) only if the extra access is
actually needed, then re-authenticate so the credential helper stores the new
token.

## Failure modes worth recognising

| Symptom | Meaning |
|---|---|
| `no stored credential for <host>` | The credential helper has nothing for that host. Do one `git push`/`clone` against it first. |
| `HTTP 403` naming a scope | The token lacks that scope (see above). |
| `HTTP 404` on a repo that exists | Usually a typo in `owner/repo`, or the token cannot see a private repo. |
| `no Gitea host` | Not in a Gitea checkout and `GITEA_HOST` is unset. |
