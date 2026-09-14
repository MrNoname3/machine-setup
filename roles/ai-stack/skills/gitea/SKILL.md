---
name: gitea
description: Manage a self-hosted Gitea instance (repositories, descriptions, issues, pull requests, any REST endpoint) through a wrapper that keeps the access token out of the transcript. Use for any Gitea API task; never read the credential yourself.
---

# Gitea management

Use `gitea-api` (on PATH) for all Gitea API work.

**The one rule: never handle the token yourself.** No `cat ~/.git-credentials`,
no `git credential fill`, no hand-built curl with an auth header. The wrapper
reads the credential, passes it to curl over stdin so it never shows up in
`ps`, and scrubs it from everything it prints — that is the whole point.
Plain `git push`/`pull`/`clone` need no wrapper; the credential helper already
handles them.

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

Output is raw JSON. Errors are self-explanatory; act on what they say.

**Token scope:** the wrapper can only do what the stored token allows. A
`403` naming a required scope (e.g. `required=[read:issue]`) means the token
lacks it — not a bug. Widen it in Gitea (*Settings → Applications → Access
Tokens*) only if that access is genuinely needed, then re-authenticate.

Host comes from `$GITEA_HOST`, else `~/.config/gitea-api/host`, else the
current repo's https `origin`.
