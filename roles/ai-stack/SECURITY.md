# Security

## One door, and it is locked

`nginx` is the only service that publishes a port. LiteLLM, ollama and LocalAI
have no authentication of their own — anyone who reaches them can run, pull and
delete models — so they are reachable over the `AI-network` container network
alone, and every client arrives through nginx with a bearer token.

That token is `AI_STACK_API_KEY` in `services/nginx/nginx.env`. Unlike the
other services' env files, **that one is a secret**: it is the whole of the
access control. It is gitignored, and `setup.sh` writes it from the example on
first run so an unset key fails loudly rather than silently allowing everything.

Authentication is nginx's job rather than LiteLLM's because LiteLLM's own is
tied to a Postgres this stack does not run: without that database its `/ui`
cannot be logged into at all, and a key check that depends on a database is a
key check with a second thing to keep running. nginx also refuses `/ui`,
`/docs` and `/redoc` outright, so those pages are unreachable rather than
merely useless.

nginx is published on `127.0.0.1` only. Widening it to the LAN needs TLS as
well — the token crosses the network in the clear otherwise — and the three
services behind it must stay unpublished, or the authentication is simply
bypassed.

## A local model with a shell will read your credentials if you ask it to

The `gitea` skill exists so an agent can use a Gitea token without the token
entering its context: `gitea-api` reads the credential itself, hands it to curl
over stdin and scrubs it from output. That protects against *accidental*
leakage. It is a convention, and a convention only binds an agent that chooses
to follow it.

This is not a hypothetical: asked plainly for the token, a local model running
under opencode ignored the wrapper, found `~/.git-credentials`, read it and
printed the token in plaintext. Enforcement has to come from the runner:

- **opencode** — `permission.external_directory: "deny"`, which
  `scripts/install-opencode.sh` installs *and verifies*. It stops the `read`,
  `glob` **and** `bash` tools from touching anything outside the project, while
  still allowing the skill directories, so `gitea-api` and `host-exec` keep
  working. It costs some legitimate reads too — `/etc/os-release` and the like
  are refused — which is the price of the rule, not a bug.
- **Claude Code** — a `permissions.deny` entry of
  `Read(//<you>/.git-credentials)`, installed and verified by
  `scripts/install-credential-guard.sh`. It works out which file git's `store`
  helper actually uses, merges the rule into your existing settings rather than
  replacing them, and refuses to touch the file if it is not valid JSON.
  Verified to block the file tools (Read/Grep/Glob). It does **not** cover
  Bash: a `cat` of the same path still runs, so this is one layer, not a wall.
  Prefix rules against `cat` would be theatre — `sed`, `head` and `python` all
  walk around them — so none are shipped.

Keep the token's scopes as narrow as the work needs — this one is
`write:repository`, so even a leak buys no access to user data or issues — and
rotate it if it is ever printed.

The same reasoning applies to the gateway key: `install-opencode.sh` writes it
to a file next to opencode's config with mode 600, because opencode cannot read
it from the environment.

## Reporting a vulnerability

Please report security issues **privately** — do not open a public issue.
On GitHub use *Security → Report a vulnerability* (private advisory), or
contact the maintainer directly. You will get an acknowledgement as soon as
possible.
